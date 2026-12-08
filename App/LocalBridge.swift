import Darwin
import Foundation

/// One newline-delimited request per connection, scoped to a 0600 user socket.
/// This is an internal app protocol; the stdio adapter owns MCP negotiation.
final class LocalBridge {
    private var descriptor: Int32 = -1
    private let path: String
    private let handler: @MainActor ([String: Any]) -> [String: Any]
    private let queue = DispatchQueue(label: "dev.trafficlab.bridge")

    init(path: String, handler: @escaping @MainActor ([String: Any]) -> [String: Any]) throws {
        self.path = path
        self.handler = handler
        guard path.utf8.count < 104 else { throw NSError(domain: "TrafficLab", code: 1, userInfo: [NSLocalizedDescriptionKey: L10n.text("The MCP socket path is too long.")]) }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        withUnsafeMutableBytes(of: &address.sun_path) { buffer in
            buffer.initializeMemory(as: UInt8.self, repeating: 0)
            for (i, byte) in path.utf8.enumerated() { buffer[i] = byte }
        }
        if FileManager.default.fileExists(atPath: path) {
            let attrs = try FileManager.default.attributesOfItem(atPath: path)
            guard attrs[.type] as? FileAttributeType == .typeSocket,
                  (attrs[.ownerAccountID] as? NSNumber)?.uint32Value == getuid() else {
                throw NSError(domain: "TrafficLab", code: 2, userInfo: [NSLocalizedDescriptionKey: L10n.text("The existing MCP path has an unexpected owner or file type.")])
            }
            let test = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
            let active = withUnsafePointer(to: &address) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(test, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) == 0 }
            }
            Darwin.close(test)
            if active { throw NSError(domain: "TrafficLab", code: 3, userInfo: [NSLocalizedDescriptionKey: L10n.text("Another TrafficLab instance is using the MCP socket.")]) }
            try FileManager.default.removeItem(atPath: path)
        }
        descriptor = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else { throw POSIXError(.EIO) }
        let result = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard result == 0, Darwin.chmod(path, 0o600) == 0, Darwin.listen(descriptor, 16) == 0 else {
            Darwin.close(descriptor); descriptor = -1
            throw POSIXError(.EADDRINUSE)
        }
        queue.async { [weak self] in
            guard let self else { return }
            while self.descriptor >= 0 {
                let client = Darwin.accept(self.descriptor, nil, nil)
                if client < 0 { break }
                DispatchQueue.global().async { [weak self] in self?.serve(client) }
            }
        }
    }

    private func serve(_ client: Int32) {
        defer { Darwin.close(client) }
        var timeout = timeval(tv_sec: 5, tv_usec: 0)
        setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(client, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        var noPipe: Int32 = 1
        setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &noPipe, socklen_t(MemoryLayout<Int32>.size))
        var data = Data()
        var bytes = [UInt8](repeating: 0, count: 4096)
        while data.count <= 65536 {
            let count = Darwin.read(client, &bytes, bytes.count)
            if count <= 0 { return }
            data.append(contentsOf: bytes.prefix(count))
            if data.contains(10) { break }
        }
        guard data.count <= 65536, let newline = data.firstIndex(of: 10),
              let request = (try? JSONSerialization.jsonObject(with: data[..<newline])) as? [String: Any] else { return }
        final class ReplyBox { var value: [String: Any] = [:] }
        let box = ReplyBox()
        let ready = DispatchSemaphore(value: 0)
        DispatchQueue.main.async {
            box.value = self.handler(request)
            ready.signal()
        }
        guard ready.wait(timeout: .now() + 5) == .success,
              var reply = try? JSONSerialization.data(withJSONObject: box.value), reply.count <= 4 * 1024 * 1024 else { return }
        reply.append(10)
        reply.withUnsafeBytes { buffer in
            var sent = 0
            while sent < buffer.count {
                let count = Darwin.write(client, buffer.baseAddress!.advanced(by: sent), buffer.count - sent)
                if count <= 0 { return }
                sent += count
            }
        }
    }

    func stop() {
        let fd = descriptor; descriptor = -1
        if fd >= 0 { Darwin.shutdown(fd, SHUT_RDWR); Darwin.close(fd) }
        try? FileManager.default.removeItem(atPath: path)
    }
}
