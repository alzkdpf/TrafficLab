import Foundation
import Network
import SystemConfiguration
import os

@MainActor
final class SimulatorProxy {
    struct Settings: Codable {
        let service: String
        let url: String
        let previousURL: String?
    }

    private static let recoveryKey = "simulatorProxyRecovery"
    private let listener: NWListener
    private var settings: Settings
    private let response: OSAllocatedUnfairLock<Data>
    private let proxyPort: Int
    private(set) var hosts: Set<String>
    var networkService: String { settings.service }
    var isApplied: Bool {
        guard (try? Self.activeService()) == settings.service,
              let effective = SCDynamicStoreCopyProxies(nil) as? [String: Any] else { return false }
        return effective[kSCPropNetProxiesProxyAutoConfigEnable as String] as? Int == 1
            && effective[kSCPropNetProxiesProxyAutoConfigURLString as String] as? String == settings.url
    }

    private init(listener: NWListener, settings: Settings, hosts: Set<String>,
                 response: OSAllocatedUnfairLock<Data>, proxyPort: Int) {
        self.listener = listener
        self.settings = settings
        self.hosts = hosts
        self.response = response
        self.proxyPort = proxyPort
    }

    func updateHosts(_ hosts: Set<String>) throws {
        guard self.hosts != hosts else { return }
        let current = try Self.status(settings.service)
        guard current.enabled, current.url == settings.url else {
            throw Self.failure(L10n.text("Simulator proxy settings changed. Turn the switch off and back on."))
        }
        let body = try Self.pacResponse(hosts: hosts, proxyPort: proxyPort)
        let baseURL = settings.url.split(separator: "?", maxSplits: 1)[0]
        let nextURL = "\(baseURL)?revision=\(UUID().uuidString)"
        let next = Settings(service: settings.service, url: nextURL, previousURL: settings.previousURL)
        let saved = try JSONEncoder().encode(next)
        let previous = response.withLock { value in
            let previous = value
            value = body
            return previous
        }
        do {
            try Self.apply([.url(nextURL)], service: settings.service)
            let applied = try Self.status(settings.service)
            guard applied.enabled, applied.url == nextURL else {
                throw Self.failure(L10n.text("macOS did not apply the new Simulator domain filter."))
            }
        } catch {
            response.withLock { $0 = previous }
            if (try? Self.status(settings.service).url) == nextURL {
                try? Self.apply([.url(settings.url)], service: settings.service)
            }
            throw error
        }
        self.hosts = hosts
        settings = next
        UserDefaults.standard.set(saved, forKey: Self.recoveryKey)
    }

    static func enable(hosts: Set<String>, proxyPort: Int) async throws -> SimulatorProxy {
        try restoreInterruptedSession()
        let service = try activeService()
        let effective = SCDynamicStoreCopyProxies(nil) as? [String: Any] ?? [:]
        let proxyKeys = [kSCPropNetProxiesHTTPEnable, kSCPropNetProxiesHTTPSEnable,
                         kSCPropNetProxiesSOCKSEnable, kSCPropNetProxiesProxyAutoConfigEnable,
                         kSCPropNetProxiesProxyAutoDiscoveryEnable]
        guard !proxyKeys.contains(where: { effective[$0 as String] as? Int == 1 }) else {
            throw failure(L10n.text("The active connection ({0}) already uses a proxy. Turn it off and try again.", service))
        }
        let previous = try status(service)
        guard !previous.enabled else { throw failure(L10n.text("An automatic proxy is already in use on the active connection.")) }
        let response = OSAllocatedUnfairLock(initialState: try pacResponse(hosts: hosts, proxyPort: proxyPort))
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let listener = try NWListener(using: parameters)
        let queue = DispatchQueue(label: "dev.trafficlab.simulator-pac")
        listener.newConnectionHandler = { connection in
            connection.start(queue: queue)
            connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { _, _, _, error in
                guard error == nil else { connection.cancel(); return }
                connection.send(content: response.withLock { $0 }, contentContext: .finalMessage, isComplete: true,
                                completion: .contentProcessed { _ in connection.cancel() })
            }
        }
        listener.start(queue: queue)
        do {
            for _ in 0..<30 {
                if case .ready = listener.state { break }
                try await Task.sleep(for: .milliseconds(100))
            }
            guard case .ready = listener.state, let port = listener.port else {
                throw failure(L10n.text("Could not start the automatic proxy for test domains."))
            }
            let url = "http://127.0.0.1:\(port.rawValue)/trafficlab-simulator-\(UUID().uuidString).pac"
            let settings = Settings(service: service, url: url, previousURL: previous.url)
            guard try activeService() == service else { throw failure(L10n.text("The network connection changed. Try again.")) }
            UserDefaults.standard.set(try JSONEncoder().encode(settings), forKey: recoveryKey)
            do {
                try apply([.url(url), .enabled(true)], service: service)
                let configured = try status(service)
                guard configured.enabled, configured.url == url else {
                    throw failure(L10n.text("macOS did not apply the automatic proxy."))
                }
            } catch {
                try? restoreInterruptedSession()
                throw error
            }
            return SimulatorProxy(listener: listener, settings: settings, hosts: hosts, response: response, proxyPort: proxyPort)
        } catch {
            listener.cancel()
            throw error
        }
    }

    private static func pacResponse(hosts: Set<String>, proxyPort: Int) throws -> Data {
        let encodedHosts = String(decoding: try JSONEncoder().encode(hosts.sorted()), as: UTF8.self)
        let script = """
        function FindProxyForURL(url, host) {
          var targets = \(encodedHosts);
          host = host.toLowerCase();
          for (var i = 0; i < targets.length; i++) {
            var target = targets[i];
            if (host === target || (target.indexOf("*.") === 0 && host.slice(1 - target.length) === target.slice(1))) {
              return "PROXY 127.0.0.1:\(proxyPort)";
            }
          }
          return "DIRECT";
        }
        """
        let payload = Data(script.utf8)
        return Data("HTTP/1.1 200 OK\r\nContent-Type: application/x-ns-proxy-autoconfig\r\nCache-Control: no-store\r\nContent-Length: \(payload.count)\r\nConnection: close\r\n\r\n".utf8) + payload
    }

    func disable() throws {
        try Self.restoreInterruptedSession()
        listener.cancel()
    }

    static func restoreInterruptedSession() throws {
        guard let data = UserDefaults.standard.data(forKey: recoveryKey) else { return }
        let saved = try JSONDecoder().decode(Settings.self, from: data)
        let current = try status(saved.service).url
        func base(_ url: String) -> Substring? { url.split(separator: "?", maxSplits: 1).first }
        if let current, base(current) == base(saved.url) {
            var changes: [ProxyChange] = [.enabled(false)]
            if let previous = saved.previousURL {
                changes += [.url(previous), .enabled(false)]
            }
            try apply(changes, service: saved.service)
        }
        UserDefaults.standard.removeObject(forKey: recoveryKey)
    }

    private static func activeService() throws -> String {
        guard let store = SCDynamicStoreCreate(nil, "TrafficLab" as CFString, nil, nil),
              let prefs = SCPreferencesCreate(nil, "TrafficLab" as CFString, nil) else {
            throw failure(L10n.text("Could not determine the active macOS network."))
        }
        for family in ["IPv4", "IPv6"] {
            let key = "State:/Network/Global/\(family)" as CFString
            if let state = SCDynamicStoreCopyValue(store, key) as? [String: Any],
               let id = state["PrimaryService"] as? String,
               let service = SCNetworkServiceCopy(prefs, id as CFString),
               let name = SCNetworkServiceGetName(service) { return name as String }
        }
        throw failure(L10n.text("Could not find an active network connection."))
    }

    private static func status(_ service: String) throws -> (url: String?, enabled: Bool) {
        let output = try command("-getautoproxyurl", service)
        let rows = output.split(whereSeparator: \.isNewline)
        guard let urlLine = rows.first(where: { $0.hasPrefix("URL: ") }),
              let enabledLine = rows.first(where: { $0.hasPrefix("Enabled: ") }) else {
            throw failure(L10n.text("Could not read the macOS automatic proxy settings."))
        }
        let url = String(urlLine.dropFirst(5))
        return (url == "(null)" ? nil : url, enabledLine == "Enabled: Yes")
    }

    private enum ProxyChange {
        case url(String)
        case enabled(Bool)

        func arguments(service: String) -> [String] {
            switch self {
            case .url(let url): return ["-setautoproxyurl", service, url]
            case .enabled(let enabled): return ["-setautoproxystate", service, enabled ? "on" : "off"]
            }
        }
    }

    private static func apply(_ changes: [ProxyChange], service: String) throws {
        let operations = changes.map { $0.arguments(service: service) }
        for (index, args) in operations.enumerated() {
            let result = try run("/usr/sbin/networksetup", arguments: args)
            guard !result.succeeded else { continue }
            let message = result.output.lowercased()
            let permissionDenied = ["requires admin privileges", "administrator privileges",
                                    "permission denied", "not authorized", "operation not permitted"]
                .contains { message.contains($0) }
            guard permissionDenied else { throw failure(result.output) }
            let pending = operations[index...].flatMap { $0 }
            let authorized = try run("/usr/bin/osascript",
                                     arguments: ["-e", authorizationScript, "--"] + pending)
            if authorized.output.contains("(-128)") {
                throw failure(L10n.text("Administrator authentication was cancelled."))
            }
            guard authorized.succeeded else { throw failure(authorized.output) }
            return
        }
    }

    // Each value is shell-quoted by AppleScript. Only fixed proxy operations can reach this path.
    private static let authorizationScript = """
    on run argv
      set commands to ""
      repeat with i from 1 to (count argv) by 3
        set actionName to item i of argv
        if actionName is not "-setautoproxyurl" and actionName is not "-setautoproxystate" then error "Unsupported proxy operation"
        if i > 1 then set commands to commands & " && "
        set commands to commands & "/usr/sbin/networksetup " & quoted form of actionName & " " & quoted form of (item (i + 1) of argv) & " " & quoted form of (item (i + 2) of argv)
      end repeat
      do shell script commands with administrator privileges
    end run
    """

    private static func command(_ arguments: String...) throws -> String {
        let result = try run("/usr/sbin/networksetup", arguments: arguments)
        guard result.succeeded else { throw failure(result.output) }
        return result.output
    }

    private static func run(_ executable: String, arguments: [String]) throws -> (succeeded: Bool, output: String) {
        let task = Process()
        let pipe = Pipe()
        task.executableURL = URL(fileURLWithPath: executable)
        task.arguments = arguments
        task.standardOutput = pipe
        task.standardError = pipe
        try task.run()
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        task.waitUntilExit()
        return (task.terminationStatus == 0 && !output.contains("** Error:"),
                output.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private static func failure(_ message: String) -> NSError {
        NSError(domain: "TrafficLab.SimulatorProxy", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }
}
