import AppKit
import Foundation

extension CapturedFlow {
    static func displayBody(_ body: String, pretty: Bool) -> String {
        guard pretty, let data = body.data(using: .utf8),
              let value = try? JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed),
              let formatted = try? JSONSerialization.data(withJSONObject: value, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes, .fragmentsAllowed])
        else { return body }
        return String(decoding: formatted, as: UTF8.self)
    }

    var curlArguments: [String]? {
        guard !requestBodyTruncated, !requestBodyUnavailable,
              !requestBody.hasPrefix("[Binary content:") else { return nil }
        return Self.requestArguments(url: url, method: method, headers: requestHeaders, body: requestBody)
    }

    var curlCommand: String? {
        curlArguments.map { args in
            "curl " + args.map { "'" + $0.replacingOccurrences(of: "'", with: "'\\''") + "'" }.joined(separator: " ")
        }
    }

    static func requestArguments(url: String, method: String, headers: [[String]], body: String) -> [String]? {
        let token = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789!#$%&'*+-.^_`|~")
        guard let target = URLComponents(string: url), ["http", "https"].contains(target.scheme?.lowercased()),
              let host = target.host, !host.isEmpty, target.user == nil, target.password == nil,
              !url.contains(where: { $0.isWhitespace || $0 == "\0" }),
              !method.isEmpty, method.unicodeScalars.allSatisfy(token.contains), !body.contains("\0")
        else { return nil }
        let omitted = Set(["host", "content-length", "transfer-encoding", "connection", "proxy-connection",
                           "content-encoding", "accept-encoding", "expect", "upgrade", "trailer", "te", "keep-alive"])
        // Let curl advertise only the encodings it can decode on this machine.
        var args = ["-q", "--max-time", "30", "--globoff", "--compressed"]
        if method == "HEAD", body.isEmpty { args.append("--head") }
        else { args += ["--request", method] }
        args += ["--url", url]
        for header in headers where header.count == 2 {
            guard header[1] != "[redacted]", !header[0].isEmpty,
                  header[0].unicodeScalars.allSatisfy(token.contains),
                  !omitted.contains(header[0].lowercased()),
                  !header.joined().contains(where: { $0.isNewline || $0 == "\0" }) else { continue }
            args += ["--header", header[0] + ": " + header[1]]
        }
        if !body.isEmpty { args += ["--data-raw", body] }
        return args
    }
}

extension AppModel {
    func copyCurl(_ flow: CapturedFlow) {
        guard let command = flow.curlCommand else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(command, forType: .string)
        status = L10n.text("Copied the cURL command.")
    }

    func retry(_ flow: CapturedFlow) {
        guard let args = flow.curlArguments else { return }
        sendRequest(args)
    }

    func sendRequest(_ args: [String]) {
        guard replayAvailable, let ca = activeCA else { return }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
        process.arguments = args + ["--proxy", "http://127.0.0.1:\(port)", "--noproxy", "",
                                    "--cacert", ca.path, "--silent", "--output", "/dev/null"]
        process.terminationHandler = { [weak self] finished in
            DispatchQueue.main.async {
                self?.status = finished.terminationStatus == 0
                    ? L10n.text("Request resent · Check the new request’s HTTP status.")
                    : L10n.text("Resend failed · cURL exit code {0}", finished.terminationStatus)
            }
        }
        do { try process.run(); status = L10n.text("Resending request…") }
        catch { alert = error.localizedDescription }
    }
}
