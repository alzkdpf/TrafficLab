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
            throw Self.failure("시뮬레이터 프록시 설정이 바뀌었습니다. 스위치를 껐다가 다시 켜세요.")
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
            try Self.command("-setautoproxyurl", settings.service, nextURL)
            let applied = try Self.status(settings.service)
            guard applied.enabled, applied.url == nextURL else {
                throw Self.failure("macOS가 새 시뮬레이터 도메인 필터를 적용하지 않았습니다.")
            }
        } catch {
            response.withLock { $0 = previous }
            if (try? Self.status(settings.service).url) == nextURL {
                try? Self.command("-setautoproxyurl", settings.service, settings.url)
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
            throw failure("현재 활성 연결(\(service))에 프록시가 켜져 있습니다. 기존 프록시를 끈 뒤 다시 시도하세요.")
        }
        let previous = try status(service)
        guard !previous.enabled else { throw failure("활성 연결의 자동 프록시가 이미 사용 중입니다.") }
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
                throw failure("테스트 도메인용 자동 프록시를 시작할 수 없습니다.")
            }
            let url = "http://127.0.0.1:\(port.rawValue)/trafficlab-simulator-\(UUID().uuidString).pac"
            let settings = Settings(service: service, url: url, previousURL: previous.url)
            guard try activeService() == service else { throw failure("네트워크 연결이 바뀌었습니다. 다시 시도하세요.") }
            UserDefaults.standard.set(try JSONEncoder().encode(settings), forKey: recoveryKey)
            do {
                try command("-setautoproxyurl", service, url)
                try command("-setautoproxystate", service, "on")
                let configured = try status(service)
                guard configured.enabled, configured.url == url else {
                    throw failure("macOS가 자동 프록시를 적용하지 않았습니다.")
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
            try command("-setautoproxystate", saved.service, "off")
            if let previous = saved.previousURL {
                try command("-setautoproxyurl", saved.service, previous)
                try command("-setautoproxystate", saved.service, "off")
            }
        }
        UserDefaults.standard.removeObject(forKey: recoveryKey)
    }

    private static func activeService() throws -> String {
        guard let store = SCDynamicStoreCreate(nil, "TrafficLab" as CFString, nil, nil),
              let prefs = SCPreferencesCreate(nil, "TrafficLab" as CFString, nil) else {
            throw failure("macOS의 활성 네트워크를 확인할 수 없습니다.")
        }
        for family in ["IPv4", "IPv6"] {
            let key = "State:/Network/Global/\(family)" as CFString
            if let state = SCDynamicStoreCopyValue(store, key) as? [String: Any],
               let id = state["PrimaryService"] as? String,
               let service = SCNetworkServiceCopy(prefs, id as CFString),
               let name = SCNetworkServiceGetName(service) { return name as String }
        }
        throw failure("활성 네트워크 연결을 찾지 못했습니다.")
    }

    private static func status(_ service: String) throws -> (url: String?, enabled: Bool) {
        let output = try command("-getautoproxyurl", service)
        let rows = output.split(whereSeparator: \.isNewline)
        guard let urlLine = rows.first(where: { $0.hasPrefix("URL: ") }),
              let enabledLine = rows.first(where: { $0.hasPrefix("Enabled: ") }) else {
            throw failure("macOS 자동 프록시 상태를 읽을 수 없습니다.")
        }
        let url = String(urlLine.dropFirst(5))
        return (url == "(null)" ? nil : url, enabledLine == "Enabled: Yes")
    }

    @discardableResult
    private static func command(_ arguments: String...) throws -> String {
        let task = Process()
        let pipe = Pipe()
        task.executableURL = URL(fileURLWithPath: "/usr/sbin/networksetup")
        task.arguments = arguments
        task.standardOutput = pipe
        task.standardError = pipe
        try task.run()
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        task.waitUntilExit()
        guard task.terminationStatus == 0, !output.contains("** Error:") else {
            throw failure("macOS 프록시 설정을 변경하지 못했습니다. \(output.trimmingCharacters(in: .whitespacesAndNewlines))")
        }
        return output
    }

    private static func failure(_ message: String) -> NSError {
        NSError(domain: "TrafficLab.SimulatorProxy", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }
}
