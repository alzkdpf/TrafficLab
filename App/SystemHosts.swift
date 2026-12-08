import CryptoKit
import Darwin
import Foundation

enum SystemHosts {
    static let file = URL(fileURLWithPath: "/etc/hosts")
    private static let begin = "# BEGIN TRAFFICLAB HOSTS"
    private static let end = "# END TRAFFICLAB HOSTS"
    private static let maximumBytes = 64 * 1024

    static func hasManagedBlock() -> Bool {
        (try? String(contentsOf: file, encoding: .utf8).components(separatedBy: "\n").contains(begin)) ?? false
    }

    static func unmanagedContents(_ contents: String) throws -> String {
        var output: [String] = []
        var inside = false
        var found = false
        for line in contents.components(separatedBy: "\n") {
            switch line.trimmingCharacters(in: .whitespacesAndNewlines) {
            case begin:
                guard !inside && !found else { throw failure(L10n.text("The TrafficLab hosts section is malformed.")) }
                inside = true
                found = true
            case end:
                guard inside else { throw failure(L10n.text("The TrafficLab hosts section is malformed.")) }
                inside = false
            default:
                if !inside { output.append(line) }
            }
        }
        guard !inside else { throw failure(L10n.text("Could not find the end of the TrafficLab hosts section.")) }
        return output.joined(separator: "\n")
    }

    static func replacingManagedBlock(in current: String, with profile: String?) throws -> String {
        let unmanaged = try unmanagedContents(current)
        guard let profile else { return unmanaged }
        guard profile.utf8.count <= maximumBytes else { throw failure(L10n.text("Hosts profiles can be up to 64 KiB.")) }

        var systemAddresses: [String: Set<String>] = [:]
        for line in unmanaged.components(separatedBy: "\n") {
            let fields = fields(in: line)
            guard let first = fields.first, let ip = ipAddress(String(first)) else { continue }
            for name in fields.dropFirst() { systemAddresses[normalize(name), default: []].insert(ip) }
        }

        var applied: [String] = []
        var seen = Set<String>()
        for (index, line) in profile.components(separatedBy: "\n").enumerated() {
            let fields = fields(in: line)
            guard let first = fields.first else { continue }
            guard fields.count > 1,
                  let ip = ipAddress(String(first)) ?? HostsRoute(address: String(first)).flatMap({ ipAddress($0.host) }) else {
                throw failure(L10n.text("Hosts profile line {0}: use an IP address followed by one or more hostnames. First value: {1}", index + 1, diagnosticValue(first)))
            }
            for field in fields.dropFirst() {
                let name = normalize(field)
                guard AppModel.parseCaptureDomains(name) == [name], !name.contains("*") else {
                    throw failure(L10n.text("Hosts profile line {0}: {1} is not a valid hostname. Correct it or comment out the line with #.", index + 1, diagnosticValue(field)))
                }
                if let addresses = systemAddresses[name] {
                    guard addresses.contains(ip) else {
                        throw failure(L10n.text("{0} conflicts with an existing /etc/hosts entry. Review that entry.", name))
                    }
                    continue
                }
                let entry = "\(ip)\t\(name)"
                if seen.insert(entry).inserted { applied.append(entry) }
            }
        }

        guard !applied.isEmpty else { return unmanaged }
        let separator = unmanaged.isEmpty || unmanaged.hasSuffix("\n") ? "" : "\n"
        return unmanaged + separator + ([begin] + applied + [end, ""]).joined(separator: "\n")
    }

    enum ApplyResult {
        case updated
        case alreadyApplied
    }

    static func profileIsApplied(_ profile: String, in current: String) -> Bool {
        guard let expected = try? replacingManagedBlock(in: current, with: profile) else { return false }
        return expected.utf8.elementsEqual(current.utf8)
    }

    @discardableResult
    static func apply(profile: String?) async throws -> ApplyResult {
        try await apply(profile: profile, to: file) { original, updated in
            let wroteDirectly = try await Task.detached(priority: .userInitiated) {
                try writeIfAccessible(to: file, original: original, updated: updated)
            }.value
            if wroteDirectly {
                let flush = Process()
                flush.executableURL = URL(fileURLWithPath: "/usr/bin/dscacheutil")
                flush.arguments = ["-flushcache"]
                flush.standardOutput = FileHandle.nullDevice
                flush.standardError = FileHandle.nullDevice
                try? flush.run()
            } else {
                try await writeWithAuthorization(original: original, updated: updated)
            }
        }
    }

    // Only an access failure at open may trigger elevation. Once a handle is
    // open, preserve the original error instead of retrying a partial write.
    static func writeIfAccessible(to target: URL, original: Data, updated: Data) throws -> Bool {
        let handle: FileHandle
        do {
            handle = try FileHandle(forUpdating: target)
        } catch let error as NSError where
            (error.domain == NSCocoaErrorDomain && [NSFileReadNoPermissionError, NSFileWriteNoPermissionError].contains(error.code))
            || (error.domain == NSPOSIXErrorDomain && [Int(EACCES), Int(EPERM)].contains(error.code)) {
            return false
        }
        defer { try? handle.close() }
        guard (try handle.read(upToCount: maximumBytes + 1) ?? Data()) == original else {
            throw failure(L10n.text("Another app changed /etc/hosts. Save again."))
        }
        try handle.seek(toOffset: 0)
        try handle.write(contentsOf: updated)
        try handle.truncate(atOffset: UInt64(updated.count))
        try handle.synchronize()
        return true
    }

    static func apply(profile: String?, to target: URL,
                      write: (Data, Data) async throws -> Void) async throws -> ApplyResult {
        let original = try Data(contentsOf: target)
        guard let current = String(data: original, encoding: .utf8) else {
            throw failure(L10n.text("The /etc/hosts file is not UTF-8 text."))
        }
        let updated = try replacingManagedBlock(in: current, with: profile)
        let data = Data(updated.utf8)
        guard original != data else { return .alreadyApplied }
        guard data.count <= maximumBytes else { throw failure(L10n.text("The updated /etc/hosts file exceeds 64 KiB.")) }

        try await write(original, data)
        let observed = try Data(contentsOf: target)
        if observed != data {
            let message = observed == original
                ? L10n.text("The administrator command completed, but /etc/hosts still contains the original entries. Check for a tool or device policy that restores the file.")
                : L10n.text("/etc/hosts contains different content after the update. Reopen the Hosts profile and check for concurrent changes.")
            throw failure(message)
        }
        return .updated
    }

    private static func writeWithAuthorization(original: Data, updated: Data) async throws {
        let fingerprint = digest(original)
        let expected = digest(updated)
        let encoded = updated.base64EncodedString()

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            DispatchQueue.global(qos: .userInitiated).async {
                let task = Process()
                let messages = Pipe()
                task.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
                task.arguments = ["-e", authorizationScript, "--", writerScript, fingerprint, expected, encoded]
                task.standardOutput = messages
                task.standardError = messages
                do {
                    try task.run()
                    let details = String(decoding: messages.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                    task.waitUntilExit()
                    guard task.terminationStatus == 0 else {
                        if details.contains("(-128)") { throw failure(L10n.text("Administrator authentication was cancelled.")) }
                        if details.contains("HOSTS_CHANGED") {
                            throw failure(L10n.text("Another app changed /etc/hosts. Save again."))
                        }
                        if details.contains("HOSTS_WRITE_MISMATCH") {
                            throw failure(L10n.text("The administrator command could not verify its write to /etc/hosts. Check the file permissions or device policy."))
                        }
                        throw failure(L10n.text("Could not update /etc/hosts. {0}", details.trimmingCharacters(in: .whitespacesAndNewlines)))
                    }
                    guard details.trimmingCharacters(in: .whitespacesAndNewlines) == "HOSTS_WRITE_VERIFIED" else {
                        throw failure(L10n.text("The administrator command did not confirm the /etc/hosts update."))
                    }
                    continuation.resume()
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private static let authorizationScript = #"""
    on run argv
      do shell script "/bin/sh -c " & quoted form of (item 1 of argv) & " trafficlab-hosts " & quoted form of (item 2 of argv) & " " & quoted form of (item 3 of argv) & " " & quoted form of (item 4 of argv) with administrator privileges
    end run
    """#

    // Update the existing hosts file in place so open file descriptors,
    // ownership and ACLs stay attached to the same file. Validate the staged
    // bytes and the original fingerprint before opening the target for writing.
    private static let writerScript = #"""
    set -eu
    target=/etc/hosts
    tmp=$(/usr/bin/mktemp /etc/.trafficlab-hosts.XXXXXXXX)
    trap '/bin/rm -f "$tmp"' EXIT
    printf '%s' "$3" | /usr/bin/base64 -D > "$tmp"
    staged=$(/usr/bin/shasum -a 256 "$tmp")
    if [ "${staged%% *}" != "$2" ]; then
        echo HOSTS_WRITE_MISMATCH >&2
        exit 74
    fi
    actual=$(/usr/bin/shasum -a 256 "$target")
    if [ "${actual%% *}" != "$1" ]; then
        echo HOSTS_CHANGED >&2
        exit 75
    fi
    /bin/cat "$tmp" > "$target"
    written=$(/usr/bin/shasum -a 256 "$target")
    if [ "${written%% *}" != "$2" ]; then
        echo HOSTS_WRITE_MISMATCH >&2
        exit 74
    fi
    /usr/bin/dscacheutil -flushcache >/dev/null 2>&1 || true
    /usr/bin/killall -HUP mDNSResponder >/dev/null 2>&1 || true
    printf '%s\n' HOSTS_WRITE_VERIFIED
    """#

    private static func fields(in line: String) -> [Substring] {
        line.prefix { $0 != "#" }.split(whereSeparator: \.isWhitespace)
    }

    static func normalize(_ host: Substring) -> String {
        (host.hasSuffix(".") ? host.dropLast() : host).lowercased()
    }

    private static func diagnosticValue(_ field: Substring) -> String {
        let preview = String(field.prefix(160))
        return String(reflecting: preview + (field.count > 160 ? "…" : ""))
    }

    private static func ipAddress(_ value: String) -> String? {
        var ipv4 = in_addr()
        if inet_pton(AF_INET, value, &ipv4) == 1 {
            var buffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
            return inet_ntop(AF_INET, &ipv4, &buffer, socklen_t(buffer.count)).map { String(cString: $0) }
        }
        var ipv6 = in6_addr()
        if inet_pton(AF_INET6, value, &ipv6) == 1 {
            var buffer = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
            return inet_ntop(AF_INET6, &ipv6, &buffer, socklen_t(buffer.count)).map { String(cString: $0) }
        }
        return nil
    }

    private static func failure(_ message: String) -> NSError {
        NSError(domain: "TrafficLab.SystemHosts", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }
}
