import AppKit
import Foundation
import SwiftUI
import UniformTypeIdentifiers

struct CapturedFlow: Codable, Identifiable, Hashable {
    let id: String
    let url: String
    let method: String
    let status: Int
    let timestamp: Double
    var completedTimestamp: Double? = nil
    let durationMs: Double
    let httpVersion: String
    let requestHeaders: [[String]]
    let responseHeaders: [[String]]
    let requestBody: String
    let responseBody: String
    let requestBodyTruncated: Bool
    let responseBodyTruncated: Bool
    let requestBodyUnavailable: Bool
    let responseBodyUnavailable: Bool
    let size: Int
    let error: String
    var completionSortValue: Double { completedTimestamp ?? -.infinity }
    func matchesSearch(_ query: String) -> Bool {
        query.isEmpty || "\(method) \(url) \(status)".localizedCaseInsensitiveContains(query)
            || responseBody.localizedCaseInsensitiveContains(query)
    }
    var host: String { URL(string: url)?.host ?? url }
    var path: String {
        guard let u = URL(string: url) else { return url }
        return u.path + (u.query.map { "?" + $0 } ?? "")
    }
}

struct RegisteredProject: Codable, Identifiable, Hashable {
    var id = UUID().uuidString.lowercased()
    var name: String
    var directory: String
    var script: String
    var runtime: String
    var executable: String
}

@MainActor
final class AppModel: ObservableObject {
    @Published var flows: [CapturedFlow] = []
    @Published var projects: [RegisteredProject] = []
    @Published var projectID: String?
    @Published var selection: String?
    @Published var query = ""
    @Published var selectedDomain = ""
    @Published var selectsDomainGroup = false

    var domainGroups: [(domain: String, hosts: [(host: String, count: Int)], count: Int)] {
        let groups = Dictionary(grouping: domainCounts) { DomainGrouping.group(for: $0.host) }
        return groups.keys.sorted().compactMap { domain in
            guard let hosts = groups[domain] else { return nil }
            return (domain, hosts, hosts.reduce(0) { $0 + $1.count })
        }
    }

    private func matchesDomain(_ flow: CapturedFlow) -> Bool {
        if selectedDomain.isEmpty { return true }
        return (selectsDomainGroup ? DomainGrouping.group(for: flow.host) : flow.host.lowercased()) == selectedDomain
    }

    var scopedFlows: [CapturedFlow] {
        guard project == nil, let patterns = Self.parseCaptureDomains(captureDomains),
              !patterns.isEmpty else { return flows }
        let routedHosts = usesLocalCapture ? [] : Set(activeHostsProfile?.routes.keys.map { $0 } ?? [])
        return flows.filter { flow in
            let host = flow.host.lowercased()
            return routedHosts.contains(host) || patterns.contains { pattern in
                pattern.hasPrefix("*.") ? host.hasSuffix(pattern.dropFirst()) : host == pattern
            }
        }
    }

    var domainCounts: [(host: String, count: Int)] {
        var counts: [String: Int] = [:]
        for flow in scopedFlows { counts[flow.host.lowercased(), default: 0] += 1 }
        return counts.keys.sorted().map { ($0, counts[$0] ?? 0) }
    }

    func selectDomain(_ host: String, includeSubdomains: Bool = false) {
        selectedDomain = host
        selectsDomainGroup = includeSubdomains
        selection = nil
        query = ""
        selectedMethods.removeAll()
        selectedTypes.removeAll()
        statusFilter = "All"
    }
    @Published var selectedTypes: Set<String> = []
    var availableTypes: [String] {
        let types = scopedFlows.lazy.filter { flow in
            self.matchesDomain(flow)
        }.map(\.resourceType)
        return Set(types).union(selectedTypes).sorted()
    }

    @Published var selectedMethods: Set<String> = []
    var methodFilter: String {
        get { selectedMethods.isEmpty ? "All" : selectedMethods.sorted().joined(separator: ",") }
        set { selectedMethods = newValue == "All" ? [] : [newValue] }
    }
    @Published var statusFilter = "All"
    static let statusGroups = ["All", "Errors", "1xx", "2xx", "3xx", "4xx", "5xx"]

    var observedStatusCodes: [Int] {
        var codes = Set(scopedFlows.lazy.filter {
            self.matchesDomain($0)
        }.map(\.status))
        if let selected = Int(statusFilter) { codes.insert(selected) }
        return codes.sorted()
    }

    static func validStatusFilter(_ value: String) -> Bool {
        if statusGroups.contains(value) || value == "0" { return true }
        return value.count == 3 && value.utf8.allSatisfy { (48...57).contains($0) }
            && Int(value).map { $0 >= 100 } == true
    }

    static func statusMatches(_ status: Int, filter: String) -> Bool {
        switch filter {
        case "All": return true
        case "Errors": return status == 0 || status >= 400
        case "1xx", "2xx", "3xx", "4xx", "5xx":
            return Int(filter.prefix(1)) == status / 100
        default: return String(status) == filter
        }
    }
    @Published var capturing = false
    @Published var localCapture = false
    @Published var captureProcesses = ""
    var usesLocalCapture: Bool { project == nil && localCapture }
    var replayAvailable: Bool { engineReady && !usesLocalCapture }

    static func localCaptureMode(_ input: String) -> String? {
        guard !input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return "local" }
        let names = input.split(separator: ",", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard names.count <= 32, names.allSatisfy({
            $0.utf8.count <= 128 && $0.range(of: #"^[A-Za-z0-9_.][A-Za-z0-9_. -]*$"#, options: .regularExpression) != nil
        }) else { return nil }
        return "local:" + names.joined(separator: ",")
    }

    @Published var captureDomains = "" {
        didSet {
            if persistsCaptureDomains { UserDefaults.standard.set(captureDomains, forKey: "captureDomains") }
            guard project == nil, let patterns = Self.parseCaptureDomains(captureDomains),
                  patterns != Self.parseCaptureDomains(oldValue) else { return }
            selectDomain("")
            refreshSimulatorProxyDomains()
            restartCaptureForSettings()
        }
    }

    @Published private(set) var simulatorProxy: SimulatorProxy?

    var configuredSimulatorDomains: Set<String> {
        var domains = Set(Self.parseCaptureDomains(captureDomains) ?? [])
        domains.formUnion(activeHostsProfile?.routes.keys.map { $0 } ?? [])
        return domains
    }

    private func refreshSimulatorProxyDomains() {
        guard let proxy = simulatorProxy else { return }
        let domains = configuredSimulatorDomains
        guard !domains.isEmpty else { disableSimulatorProxy(); return }
        do {
            try proxy.updateHosts(domains)
            simulatorProxy = proxy
        } catch {
            disableSimulatorProxy()
            alert = error.localizedDescription
        }
    }

    func enableSimulatorProxy(for hosts: Set<String>) async throws {
        if simulatorProxy?.hosts == hosts && simulatorProxy?.isApplied == true { return }
        if let simulatorProxy { try simulatorProxy.disable(); self.simulatorProxy = nil }
        let proxy = try await SimulatorProxy.enable(hosts: hosts, proxyPort: port)
        simulatorProxy = proxy
        guard replayAvailable else {
            disableSimulatorProxy()
            return
        }
        status = "시뮬레이터 프록시 켜짐 · \(proxy.networkService)"
    }

    func disableSimulatorProxy() {
        guard let simulatorProxy else { return }
        do {
            try simulatorProxy.disable()
            self.simulatorProxy = nil
            status = "시뮬레이터 프록시 꺼짐"
        } catch {
            alert = error.localizedDescription
        }
    }

    func includeSimulatorHost(_ host: String) -> Bool {
        let host = host.lowercased()
        guard project == nil, let patterns = Self.parseCaptureDomains(captureDomains),
              !patterns.isEmpty else { return true }
        if activeHostsProfile?.routes[host] != nil || patterns.contains(where: { pattern in
            pattern.hasPrefix("*.") ? host.hasSuffix(pattern.dropFirst()) : host == pattern
        }) { return true }
        guard Self.parseCaptureDomains(host) == [host], patterns.count < 100 else {
            alert = "검사 도메인에서 \(host)을(를) 추가하거나 검사 목록을 비운 뒤 다시 시도하세요."
            return false
        }
        captureDomains = (patterns + [host]).joined(separator: ", ")
        return true
    }

    func waitForSimulatorFlow(host: String, since timestamp: Double) async -> CapturedFlow? {
        var failedTLS: CapturedFlow?
        for _ in 0..<60 {
            let matching = flows.reversed().filter {
                $0.host.caseInsensitiveCompare(host) == .orderedSame
                    && ($0.completedTimestamp ?? $0.timestamp) >= timestamp
            }
            if let http = matching.first(where: { $0.method != "TLS" }) { return http }
            failedTLS = matching.first ?? failedTLS
            guard capturing else { break }
            do { try await Task.sleep(for: .milliseconds(250)) }
            catch { break }
        }
        return failedTLS
    }

    private let persistsCaptureDomains: Bool
    private var restartForSettings = false

    @Published private(set) var activeHostsProfile: HostsProfile?
    var hostsProfilesURL: URL { dataDirectory.appendingPathComponent("hosts-profiles.json") }

    func applyHostsProfile(_ profile: HostsProfile?) {
        activeHostsProfile = profile
        if persistsCaptureDomains {
            UserDefaults.standard.set(profile?.id.uuidString, forKey: "activeHostsProfile")
        }
        selectDomain("")
        refreshSimulatorProxyDomains()
        if !usesLocalCapture { restartCaptureForSettings() }
    }

    private func restartCaptureForSettings() {
        guard capturing, let engine, !restartForSettings else { return }
        restartForSettings = true
        engineReady = false
        status = "캡처 설정 적용 중"
        engine.terminate()
    }

    func prepareProxyCapture() async -> Bool {
        guard !usesLocalCapture else {
            alert = "브라우저를 프록시로 캡처하려면 캡처를 중지하고 HTTP 프록시 모드를 선택하세요."
            return false
        }
        if !capturing { startCapture() }
        for _ in 0..<100 {
            if replayAvailable { return true }
            guard capturing else { return false }
            do { try await Task.sleep(for: .milliseconds(100)) }
            catch { return false }
        }
        alert = "프록시가 준비되지 않았습니다. 실행 로그를 확인하세요."
        return false
    }

    nonisolated static func parseCaptureDomains(_ input: String) -> [String]? {
        let entries = input.lowercased().split { $0.isWhitespace || $0 == "," }.map(String.init)
        let pattern = #"^(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)*[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$"#
        guard entries.count <= 100, entries.allSatisfy({
            let hostname = $0.hasPrefix("*.") ? String($0.dropFirst(2)) : $0
            return hostname.utf8.count <= 253 && hostname.range(of: pattern, options: .regularExpression) != nil
        }) else { return nil }
        return Array(Set(entries)).sorted()
    }
    @Published var localRule = LocalRule() {
        didSet {
            if let data = try? JSONEncoder().encode(localRule) {
                UserDefaults.standard.set(data, forKey: "localRule")
            }
        }
    }
    @Published var engineReady = false
    @Published var mcpStatus = "시작 전"
    @Published var mcpEnabled = true {
        didSet {
            UserDefaults.standard.set(mcpEnabled, forKey: "mcpEnabled")
            if mcpEnabled { startMCP() } else { stopMCP() }
        }
    }
    @Published var commandRunning = false
    @Published var status = "캡처를 시작하면 실제 호출이 표시됩니다."
    @Published var logs = ""
    @Published var alert: String?
    @Published var enginePath: String {
        didSet { UserDefaults.standard.set(enginePath, forKey: "enginePath") }
    }
    @Published var upstreamCAPath: String? {
        didSet { UserDefaults.standard.set(upstreamCAPath, forKey: "upstreamCAPath") }
    }
    @Published var pythonPath: String {
        didSet { UserDefaults.standard.set(pythonPath, forKey: "pythonPath") }
    }
    @Published var port = 8899
    private var engine: Process?
    private var command: Process?
    private var engineBuffer = Data()
    private var pipes: [Pipe] = []
    private var bridge: LocalBridge?
    private(set) var activeCA: URL?
    let dataDirectory: URL
    static let maxFlows = 10000

    init(storageDirectory: URL? = nil) {
        persistsCaptureDomains = storageDirectory == nil
        dataDirectory = storageDirectory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("TrafficLab", isDirectory: true)
        let resources = Bundle.main.resourceURL
        let engineCandidates: [String?] = [
            UserDefaults.standard.string(forKey: "enginePath"),
            ProcessInfo.processInfo.environment["TRAFFICLAB_MITMDUMP"],
            resources?.appendingPathComponent("mitmdump").path,
            Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent(".runtime/bin/mitmdump").path,
            "/opt/homebrew/bin/mitmdump", "/usr/local/bin/mitmdump"
        ]
        enginePath = engineCandidates.compactMap { $0 }.first {
            FileManager.default.isExecutableFile(atPath: $0)
        } ?? ""
        let pythonCandidates: [String?] = [
            UserDefaults.standard.string(forKey: "pythonPath"),
            resources?.appendingPathComponent("python/bin/python3.14").path
        ]
        upstreamCAPath = UserDefaults.standard.string(forKey: "upstreamCAPath")
        pythonPath = pythonCandidates.compactMap { $0 }.first {
            FileManager.default.isExecutableFile(atPath: $0)
        } ?? "/usr/bin/python3"
        do {
            try FileManager.default.createDirectory(at: dataDirectory, withIntermediateDirectories: true,
                                                   attributes: [.posixPermissions: 0o700])
            let url = dataDirectory.appendingPathComponent("projects.json")
            if FileManager.default.fileExists(atPath: url.path) {
                projects = try JSONDecoder().decode([RegisteredProject].self, from: Data(contentsOf: url))
            }
        } catch { alert = "프로젝트 저장소를 읽을 수 없습니다: \(error.localizedDescription)" }
        if UserDefaults.standard.object(forKey: "mcpEnabled") != nil {
            mcpEnabled = UserDefaults.standard.bool(forKey: "mcpEnabled")
        }
        if storageDirectory == nil, let data = UserDefaults.standard.data(forKey: "localRule"),
           let saved = try? JSONDecoder().decode(LocalRule.self, from: data) {
            localRule = saved
        }
        if storageDirectory == nil {
            captureDomains = UserDefaults.standard.string(forKey: "captureDomains") ?? ""
        }
        if storageDirectory == nil,
           let id = UserDefaults.standard.string(forKey: "activeHostsProfile"),
           let data = try? Data(contentsOf: hostsProfilesURL),
           let profiles = try? JSONDecoder().decode([HostsProfile].self, from: data) {
            activeHostsProfile = profiles.first { $0.id.uuidString == id }
        }
        if storageDirectory == nil {
            do { try SimulatorProxy.restoreInterruptedSession() }
            catch { alert = error.localizedDescription }
            if mcpEnabled { startMCP() }
        }
    }

    var project: RegisteredProject? { projects.first { $0.id == projectID } }
    var selectedFlow: CapturedFlow? { filtered.first { $0.id == selection } }
    var filtered: [CapturedFlow] {
        scopedFlows.filter { flow in
            let searchMatches = flow.matchesSearch(query)
            let methodMatches = selectedMethods.isEmpty || selectedMethods.contains(flow.method)
            return searchMatches && methodMatches && Self.statusMatches(flow.status, filter: statusFilter)
                && (selectedTypes.isEmpty || selectedTypes.contains(flow.resourceType))
                && matchesDomain(flow)
        }
    }

    func log(_ text: String) {
        logs += text
        if logs.count > 160000 { logs = String(logs.suffix(120000)) }
    }

    func save(_ item: RegisteredProject) throws {
        var copy = projects
        if let index = copy.firstIndex(where: { $0.id == item.id }) { copy[index] = item }
        else { copy.append(item) }
        let data = try JSONEncoder().encode(copy)
        let url = dataDirectory.appendingPathComponent("projects.json")
        try data.write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        projects = copy
        projectID = item.id
    }

    var resources: URL {
        if let path = Bundle.main.resourceURL?.appendingPathComponent("TrafficLab_TrafficLab.bundle"),
           let bundled = Bundle(url: path), let url = bundled.resourceURL { return url }
        #if TRAFFICLAB_PACKAGED
        return Bundle.main.resourceURL!.appendingPathComponent("TrafficLab_TrafficLab.bundle")
        #else
        return Bundle.module.resourceURL!
        #endif
    }

    func resource(_ name: String) -> URL {
        resources.appendingPathComponent(name)
    }

    var socketPath: String { dataDirectory.appendingPathComponent("mcp.sock").path }

    func startMCP() {
        guard bridge == nil else { return }
        do {
            bridge = try LocalBridge(path: socketPath) { [weak self] request in
                self?.handleBridge(request) ?? ["error": ["code": "APP_CLOSED", "message": "App is closing"]]
            }
            mcpStatus = "연결 가능 · 로컬 사용자 전용"
        } catch { mcpStatus = "연결 실패 · \(error.localizedDescription)" }
    }

    func stopMCP() {
        bridge?.stop(); bridge = nil
        mcpStatus = "연결 중지"
    }

    func handleBridge(_ request: [String: Any]) -> [String: Any] {
        func failure(_ code: String, _ message: String) -> [String: Any] { ["error": ["code": code, "message": message]] }
        guard request["version"] as? Int == 1, let method = request["method"] as? String,
              let args = request["arguments"] as? [String: Any] else { return failure("INVALID_REQUEST", "Expected bridge version 1") }
        let q = args["query"] as? String ?? ""
        let m = args["method"] as? String ?? "All"
        let s = args["status"] as? String ?? "All"
        guard q.count <= 2000, ["All", "GET", "POST", "PUT", "PATCH", "DELETE", "OPTIONS", "HEAD"].contains(m),
              Self.validStatusFilter(s) else { return failure("INVALID_ARGUMENT", "Unsupported filter") }
        let matched = flows.filter { f in
            f.matchesSearch(q) &&
            (m == "All" || f.method == m) &&
            Self.statusMatches(f.status, filter: s)
        }
        let limit = min(200, max(1, args["limit"] as? Int ?? 50))
        let offset = min(matched.count, max(0, args["offset"] as? Int ?? 0))
        switch method {
        case "app_status":
            return ["result": ["version": "0.1.5", "capturing": capturing, "engineReady": engineReady,
                "flowCount": flows.count, "visibleCount": filtered.count, "mcp": mcpStatus]]
        case "projects_list":
            return ["result": projects.map { ["id": $0.id, "name": $0.name] }]
        case "traffic_search":
            let rows: [[String: Any]] = matched.dropFirst(offset).prefix(limit).map {
                ["id": $0.id, "url": $0.url, "method": $0.method, "status": $0.status,
                 "durationMs": $0.durationMs, "size": $0.size, "timestamp": $0.timestamp]
            }
            return ["result": ["total": matched.count, "offset": offset, "items": rows]]
        case "traffic_inspect":
            guard let id = args["id"] as? String, let flow = flows.first(where: { $0.id == id }),
                  let encoded = try? JSONEncoder().encode(flow),
                  let value = try? JSONSerialization.jsonObject(with: encoded) else { return failure("FLOW_NOT_FOUND", "Request is no longer in the capture buffer") }
            return ["result": value]
        case "traffic_export":
            let format = args["format"] as? String ?? "json"
            guard ["json", "har", "csv"].contains(format),
                  let data = try? FlowExporter.data(Array(matched.prefix(limit)), format: format), data.count < 3 * 1024 * 1024 else {
                return failure("EXPORT_LIMIT", "Use a narrower query or a lower limit")
            }
            return ["result": ["format": format, "count": min(matched.count, limit), "text": String(decoding: data, as: UTF8.self)]]
        case "traffic_set_filter":
            query = q; methodFilter = m; statusFilter = s
            return ["result": ["visibleCount": filtered.count, "query": query, "method": methodFilter, "status": statusFilter]]
        default: return failure("METHOD_NOT_FOUND", "Unsupported desktop operation")
        }
    }

    struct PendingRequest: Decodable, Identifiable {
        let id: UUID
        let method: String
        let url: String
        let phase: String
        let editableBody: String?
    }

    @Published var pendingRequests: [PendingRequest] = []
    private var decisionDirectory: URL?

    func decide(_ request: PendingRequest, forward: Bool, body: String? = nil) {
        guard let directory = decisionDirectory else { return }
        do {
            let file = directory.appendingPathComponent(request.id.uuidString.lowercased())
            if let body, body.utf8.count > 65_536 {
                alert = "본문은 64KiB까지 수정할 수 있습니다."
                return
            }
            let command = forward ? (body.map { "edit\n" + $0 } ?? "continue") : "cancel"
            try Data(command.utf8).write(to: file, options: .atomic)
            pendingRequests.removeAll { $0.id == request.id }
        } catch { alert = error.localizedDescription }
    }

    func receive(_ data: Data) {
        engineBuffer.append(data)
        while let end = engineBuffer.firstIndex(of: 10) {
            let line = engineBuffer[..<end]
            engineBuffer.removeSubrange(...end)
            let text = String(decoding: line, as: UTF8.self)
            if text == "TLREADY" {
                engineReady = true
                status = usesLocalCapture ? "수집 중 · Mac 발신 트래픽" : "수집 중 · 127.0.0.1:\(port)"
            } else if text.hasPrefix("TLUPSTREAMCAERROR ") {
                alert = "업스트림 CA를 적용하지 못했습니다. " + String(text.dropFirst("TLUPSTREAMCAERROR ".count))
            } else if text.hasPrefix("TLPENDING "),
                      let item = try? JSONDecoder().decode(PendingRequest.self, from: Data(text.dropFirst(10).utf8)) {
                pendingRequests.append(item)
                DispatchQueue.main.asyncAfter(deadline: .now() + 30) { [weak self] in
                    self?.pendingRequests.removeAll { $0.id == item.id }
                }
            } else if text.hasPrefix("TLFLOW "),
               let bytes = String(text.dropFirst(7)).data(using: .utf8),
               let flow = try? JSONDecoder().decode(CapturedFlow.self, from: bytes) {
                if let i = flows.firstIndex(where: { $0.id == flow.id }) { flows[i] = flow }
                else { flows.append(flow) }
                if flows.count > Self.maxFlows {
                    flows.removeFirst(flows.count - Self.maxFlows)
                    status = "메모리 한도: 최근 10,000건만 유지합니다. 필요하면 내보내세요."
                }
            } else { log(text + "\n") }
        }
    }

    func startCapture() {
        guard !capturing else { return }
        guard FileManager.default.isExecutableFile(atPath: enginePath) else {
            alert = "설정에서 mitmdump 실행 파일을 선택하세요. mitmproxy 엔진이 필요합니다."
            return
        }
        do {
            let conf = dataDirectory.appendingPathComponent("engine/\(projectID ?? "general")", isDirectory: true)
            try FileManager.default.createDirectory(at: conf, withIntermediateDirectories: true,
                                                   attributes: [.posixPermissions: 0o700])
            activeCA = conf.appendingPathComponent("mitmproxy-ca-cert.pem")
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: enginePath)
            var arguments = ["--listen-host", "127.0.0.1", "--listen-port", String(port),
                              "--set", "confdir=\(conf.path)", "--set", "connection_strategy=lazy",
                              "--set", "upstream_cert=false", "--set", "stream_large_bodies=8m",
                              "-s", resource("desktop_addon.py").path]
            if usesLocalCapture {
                guard let mode = Self.localCaptureMode(captureProcesses) else {
                    alert = "쉼표로 구분한 프로세스 이름이나 PID를 입력하세요."
                    return
                }
                arguments += ["--mode", mode]
            }
            let routes = usesLocalCapture ? [:] : activeHostsProfile?.routes ?? [:]
            guard !routes.values.contains(where: { $0.port == port }) else {
                alert = "로컬 서버의 포트를 TrafficLab 프록시 포트와 다르게 설정하세요."
                return
            }
            var domains: [String] = []
            if project == nil {
                guard let parsed = Self.parseCaptureDomains(captureDomains) else {
                    alert = "도메인 이름만 입력하세요. URL·포트 대신 도메인 또는 *.example.com 형식을 사용하세요."
                    return
                }
                domains = parsed.isEmpty ? [] : Set(parsed).union(routes.keys).sorted()
                for domain in domains {
                    let wildcard = domain.hasPrefix("*.")
                    let host = wildcard ? String(domain.dropFirst(2)) : domain
                    let prefix = wildcard ? "(?:[^.:]+\\.)+" : ""
                    let pattern = "^" + prefix + NSRegularExpression.escapedPattern(for: host) + ":[0-9]+$"
                    arguments += ["--allow-hosts", pattern]
                }
            }
            let upstreamBundle = conf.appendingPathComponent("trafficlab-upstream-ca.pem")
            if let upstreamCAPath {
                try UpstreamCA.validate(URL(fileURLWithPath: upstreamCAPath))
                if FileManager.default.fileExists(atPath: upstreamBundle.path) {
                    try FileManager.default.removeItem(at: upstreamBundle)
                }
                arguments += ["--set", "ssl_verify_upstream_trusted_ca=\(upstreamBundle.path)", "--set", "ssl_insecure=false"]
            }
            proc.arguments = arguments
            var env = ProcessInfo.processInfo.environment
            env.removeValue(forKey: "TRAFFICLAB_UPSTREAM_CA")
            if let upstreamCAPath { env["TRAFFICLAB_UPSTREAM_CA"] = upstreamCAPath }
            env["TRAFFICLAB_CAPTURE_DOMAINS"] = domains.joined(separator: ",")
            env["TRAFFICLAB_HOST_ROUTES"] = String(decoding: try JSONEncoder().encode(routes), as: UTF8.self)
            env["PYTHONUNBUFFERED"] = "1"
            env["PYTHONDONTWRITEBYTECODE"] = "1"
            env.removeValue(forKey: "TRAFFICLAB_LOCAL_RULE")
            if localRule.enabled {
                guard localRule.valid else {
                    alert = "로컬 응답 규칙의 입력을 확인하세요."
                    return
                }
                env["TRAFFICLAB_LOCAL_RULE"] = String(decoding: try JSONEncoder().encode(localRule), as: UTF8.self)
            }
            env.removeValue(forKey: "TRAFFICLAB_DECISIONS")
            if localRule.enabled && ["breakpoint", "response-breakpoint"].contains(localRule.action) {
                let directory = conf.appendingPathComponent(UUID().uuidString)
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                        attributes: [.posixPermissions: 0o700])
                decisionDirectory = directory
                env["TRAFFICLAB_DECISIONS"] = directory.path
            }
            proc.environment = env
            let output = Pipe()
            proc.standardOutput = output
            proc.standardError = output
            pipes.append(output)
            engineBuffer.removeAll()
            engineReady = false
            output.fileHandleForReading.readabilityHandler = { [weak self] handle in
                let bytes = handle.availableData
                guard !bytes.isEmpty else { handle.readabilityHandler = nil; return }
                DispatchQueue.main.async { [weak proc] in
                    guard let self, let proc, self.engine === proc else { return }
                    self.receive(bytes)
                }
            }
            proc.terminationHandler = { [weak self] p in
                DispatchQueue.main.async {
                    guard let self, self.engine === p else { return }
                    self.capturing = false
                    self.engineReady = false
                    self.status = "캡처 종료 · exit \(p.terminationStatus)"
                    self.stopCommand()
                    self.engine = nil
                    self.clearPendingRequests()
                    if !self.restartForSettings { self.disableSimulatorProxy() }
                    if self.restartForSettings {
                        self.restartForSettings = false
                        self.startCapture()
                    }
                }
            }
            try proc.run()
            engine = proc
            capturing = true
            status = usesLocalCapture ? "로컬 캡처 시작 중 · macOS 확장 승인 안내를 확인하세요." : "엔진 시작 · 127.0.0.1:\(port) · 준비 상태는 로그에서 확인하세요."
            DispatchQueue.main.asyncAfter(deadline: .now() + 15) { [weak self, weak proc] in
                guard let self, let proc, self.engine === proc, self.capturing, !self.engineReady else { return }
                self.status = "엔진 준비 지연 · macOS 폴더 접근 요청이나 실행 로그를 확인하세요."
            }
        } catch { clearPendingRequests(); alert = error.localizedDescription }
    }

    private func clearPendingRequests() {
        pendingRequests.removeAll()
        if let directory = decisionDirectory { try? FileManager.default.removeItem(at: directory) }
        decisionDirectory = nil
    }

    func stopCapture() {
        disableSimulatorProxy()
        let alreadyStopping = restartForSettings
        restartForSettings = false
        stopCommand()
        guard !alreadyStopping else { return }
        engine?.terminate()
    }

    func runProject() {
        guard let item = project, engineReady, !commandRunning, let ca = activeCA else { return }
        guard FileManager.default.fileExists(atPath: ca.path) else {
            alert = "엔진이 아직 CA를 준비하지 않았습니다. 로그를 확인하고 다시 실행하세요."
            return
        }
        do {
            let config: [String: Any] = [
                "schemaVersion": 1, "id": "project-\(item.id)", "name": item.name,
                "projectRoot": item.directory,
                "commands": [["id": "run", "name": item.name, "mode": "shell", "shell": "/bin/zsh",
                              "script": item.script,
                              "runtime": ["kind": item.runtime, "executable": item.executable],
                              "certificatePolicy": "strict", "timeoutSeconds": NSNull()]]
            ]
            let configURL = dataDirectory.appendingPathComponent("launch-\(item.id).json")
            try JSONSerialization.data(withJSONObject: config, options: [.prettyPrinted]).write(to: configURL, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: configURL.path)
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: pythonPath)
            proc.arguments = ["-m", "trafficlab", "run", configURL.path, "--ca", ca.path,
                              "--proxy", "http://127.0.0.1:\(port)"]
            proc.currentDirectoryURL = resources
            var env = ProcessInfo.processInfo.environment
            env["PYTHONUNBUFFERED"] = "1"
            env["PYTHONDONTWRITEBYTECODE"] = "1"
            // Allow GUI-launched shells to find common package managers; no login shell needed.
            env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:" + (env["PATH"] ?? "/usr/bin:/bin")
            proc.environment = env
            let output = Pipe()
            proc.standardOutput = output
            proc.standardError = output
            pipes.append(output)
            output.fileHandleForReading.readabilityHandler = { [weak self] handle in
                let data = handle.availableData
                guard !data.isEmpty else { handle.readabilityHandler = nil; return }
                DispatchQueue.main.async { self?.log(String(decoding: data, as: UTF8.self)) }
            }
            proc.terminationHandler = { [weak self] p in
                DispatchQueue.main.async {
                    guard let self, self.command === p else { return }
                    self.commandRunning = false
                    self.log("\n프로젝트 명령 종료: \(p.terminationStatus)\n")
                    self.command = nil
                }
            }
            try proc.run()
            command = proc
            commandRunning = true
            log("\n프로젝트 실행 준비: \(item.name) · 인증서 검사 후 명령을 시작합니다.\n")
        } catch { alert = error.localizedDescription }
    }

    func stopCommand() {
        // Python's SIGTERM handler converts termination into managed group cleanup.
        command?.terminate()
    }

    func exportData(_ format: String) throws -> Data {
        try FlowExporter.data(filtered, format: format)
    }

    func export(_ format: String) {
        let list = filtered
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "trafficlab-\(Int(Date().timeIntervalSince1970)).\(format)"
        panel.allowedContentTypes = format == "csv" ? [.commaSeparatedText] : format == "har" ? [UTType(filenameExtension: "har") ?? .data] : [.json]
        panel.message = "현재 필터에 표시된 \(list.count)건을 내보냅니다. URL과 본문에는 민감정보가 포함될 수 있습니다."
        if panel.runModal() == .OK, let url = panel.url {
            do {
                let data = try exportData(format)
                try data.write(to: url, options: .atomic)
                status = "\(list.count)건 내보냄 · \(url.lastPathComponent)"
            } catch { alert = error.localizedDescription }
        }
    }

    func printFlows() {
        let text = NSTextView(frame: NSRect(x: 0, y: 0, width: 720, height: 900))
        text.string = "TrafficLab · \(filtered.count) requests\n\n" + filtered.map {
            "\($0.method)  \($0.status)  \($0.url)\n\(String(format: "%.1f", $0.durationMs)) ms · \($0.size) bytes\n"
        }.joined(separator: "\n")
        text.font = .monospacedSystemFont(ofSize: 10, weight: .regular)
        text.isHorizontallyResizable = false
        text.isVerticallyResizable = true
        text.textContainer?.widthTracksTextView = true
        text.sizeToFit()
        let info = NSPrintInfo.shared.copy() as! NSPrintInfo
        info.horizontalPagination = .fit
        info.verticalPagination = .automatic
        NSPrintOperation(view: text, printInfo: info).run()
    }
}
