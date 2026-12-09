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
    var responseOverrideID: UUID? = nil
    var storedHost: String?
    var storedType: String?
    var storedCache: String?
    var storedCanReplay: Bool?
    var graphQLOperations: [String]?
    var operationLabel: String { (graphQLOperations ?? []).filter { !$0.isEmpty }.joined(separator: ", ") }

    var summary: CapturedFlow {
        CapturedFlow(id: id, url: url, method: method, status: status, timestamp: timestamp,
                     completedTimestamp: completedTimestamp, durationMs: durationMs, httpVersion: httpVersion,
                     requestHeaders: [], responseHeaders: [], requestBody: "", responseBody: "",
                     requestBodyTruncated: requestBodyTruncated, responseBodyTruncated: responseBodyTruncated,
                     requestBodyUnavailable: requestBodyUnavailable, responseBodyUnavailable: responseBodyUnavailable,
                     size: size, error: error, responseOverrideID: responseOverrideID,
                     storedHost: host.lowercased(), storedType: resourceType, storedCache: cacheSummary,
                     storedCanReplay: curlArguments != nil, graphQLOperations: graphQLOperations)
    }

    var completionSortValue: Double { completedTimestamp ?? -.infinity }
    func matchesSearch(_ query: String) -> Bool {
        query.isEmpty || "\(method) \(url) \(status) \(operationLabel)".localizedCaseInsensitiveContains(query)
            || responseBody.localizedCaseInsensitiveContains(query)
    }
    var host: String { storedHost ?? URL(string: url)?.host ?? url }
    var path: String {
        guard let target = URLComponents(string: url) else { return url }
        let path = target.percentEncodedPath.isEmpty ? "/" : target.percentEncodedPath
        return path + (target.percentEncodedQuery.map { "?" + $0 } ?? "")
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

private final class CaptureStreamDecoder: @unchecked Sendable {
    enum Event {
        case flow(CapturedFlow)
        case webSocket(WebSocketFrame)
        case message(String)
    }

    private var buffer = Data()
    private let decoder = JSONDecoder()

    // The pipe invokes one readability handler at a time. Tests use a separate
    // decoder on the main actor to feed fragmented records directly.
    func decode(_ data: Data) -> [Event] {
        buffer.append(data)
        var events: [Event] = []
        var start = buffer.startIndex
        for end in buffer.indices where buffer[end] == 10 {
            let line = buffer[start..<end]
            if line.starts(with: "TLFLOW ".utf8),
               let flow = try? decoder.decode(CapturedFlow.self, from: Data(line.dropFirst(7))) {
                events.append(.flow(flow))
            } else if line.starts(with: "TLWS ".utf8),
                      let frame = try? decoder.decode(WebSocketFrame.self, from: Data(line.dropFirst(5))) {
                events.append(.webSocket(frame))
            } else {
                events.append(.message(String(decoding: line, as: UTF8.self)))
            }
            start = end + 1
        }
        buffer.removeSubrange(..<start)
        return events
    }
}

@MainActor
final class AppModel: ObservableObject {
    @Published var flows: [CapturedFlow] = [] {
        didSet { flowRevision &+= 1 }
    }
    private var flowRevision = 0
    private var positions: [String: Int] = [:]
    private var history: CaptureHistory?
    @Published private(set) var webSocketFrames: [WebSocketFrame] = []
    private var pendingWebSocketFrames: [WebSocketFrame] = []

    func capturedFlow(_ id: String) -> CapturedFlow? {
        if let selectedDetail, selectedDetail.id == id { return selectedDetail }
        if let history { return history.flow(id) }
        return flows.first { $0.id == id }
    }

    func clearCaptureHistory() {
        do {
            try history?.clear()
            captureFlush?.cancel()
            captureFlush = nil
            pendingCaptureBatch.removeAll()
            pendingWebSocketFrames.removeAll()
            webSocketFrames.removeAll()
            bodySearchTask?.cancel()
            bodySearchTask = nil
            searchingBodies = false
            bodyMatches.removeAll()
            searchedBodies.removeAll()
            changedDuringSearch.removeAll()
            positions.removeAll()
            filterCache = nil
            orderCache = nil
            scopeCache = nil
            groupCache = nil
            selectedDetail = nil
            flows = []
        } catch { alert = error.localizedDescription }
    }

    @Published var projects: [RegisteredProject] = []
    @Published var projectID: String?
    @Published var selection: String?
    @Published var query = "" {
        didSet {
            guard oldValue != query else { return }
            bodySearchTask?.cancel()
            bodySearchTask = nil
            bodyMatches.removeAll()
            searchedBodies.removeAll()
            searchingBodies = false
        }
    }
    @Published private(set) var searchingBodies = false
    private var bodySearchTask: Task<Void, Never>?
    private var bodyMatches: Set<String> = []
    private var searchedBodies: Set<String> = []
    private var changedDuringSearch: Set<String> = []
    @Published var selectedDomain = ""
    @Published var selectsDomainGroup = false

    private typealias DomainGroup = (domain: String, hosts: [(host: String, count: Int)], count: Int)
    private var groupCache: (ScopeKey, [DomainGroup])?
    private var scopeCache: (ScopeKey, [CapturedFlow])?
    private var facetsCache: (ScopeKey, String, Bool, Set<String>, Set<Int>)?

    var domainGroups: [(domain: String, hosts: [(host: String, count: Int)], count: Int)] {
        let key = scopeKey
        if let groupCache, groupCache.0 == key { return groupCache.1 }
        let groups = Dictionary(grouping: domainCounts) { DomainGrouping.group(for: $0.host) }
        let result: [DomainGroup] = groups.keys.sorted().compactMap { domain in
            guard let hosts = groups[domain] else { return nil }
            return (domain, hosts, hosts.reduce(0) { $0 + $1.count })
        }
        groupCache = (key, result)
        return result
    }

    private func matchesDomain(_ flow: CapturedFlow) -> Bool {
        if selectedDomain.isEmpty { return true }
        return (selectsDomainGroup ? DomainGrouping.group(for: flow.host) : flow.host.lowercased()) == selectedDomain
    }

    var scopedFlows: [CapturedFlow] {
        guard project == nil, let patterns = Self.parseCaptureDomains(captureDomains),
              !patterns.isEmpty else { return flows }
        let routedHosts = usesLocalCapture ? [] : Set(activeHostsProfile?.routes.keys.map { $0 } ?? [])
        let key = scopeKey
        if let scopeCache, scopeCache.0 == key { return scopeCache.1 }
        let rows = flows.filter { flow in
            let host = flow.host.lowercased()
            return routedHosts.contains(host) || patterns.contains { pattern in
                pattern.hasPrefix("*.") ? host.hasSuffix(pattern.dropFirst()) : host == pattern
            }
        }
        scopeCache = (key, rows)
        return rows
    }

    var domainCounts: [(host: String, count: Int)] {
        var counts: [String: Int] = [:]
        for flow in scopedFlows { counts[flow.host.lowercased(), default: 0] += 1 }
        return counts.keys.sorted().map { ($0, counts[$0] ?? 0) }
    }

    func selectDomain(_ host: String, includeSubdomains: Bool = false) {
        showsOverriddenCalls = false
        responseOverrideFilter = nil
        selectedDomain = host
        selectsDomainGroup = includeSubdomains
        selection = nil
        query = ""
        selectedMethods.removeAll()
        selectedTypes.removeAll()
        statusFilter = "All"
    }
    @Published var selectedTypes: Set<String> = []
    private var captureFacets: (types: Set<String>, codes: Set<Int>) {
        let key = scopeKey
        if let cached = facetsCache, cached.0 == key, cached.1 == selectedDomain, cached.2 == selectsDomainGroup {
            return (cached.3, cached.4)
        }
        var types: Set<String> = []
        var codes: Set<Int> = []
        for flow in scopedFlows where matchesDomain(flow) {
            types.insert(flow.resourceType)
            codes.insert(flow.status)
        }
        facetsCache = (key, selectedDomain, selectsDomainGroup, types, codes)
        return (types, codes)
    }

    var availableTypes: [String] { captureFacets.types.union(selectedTypes).sorted() }

    @Published var selectedMethods: Set<String> = []
    var methodFilter: String {
        get { selectedMethods.isEmpty ? "All" : selectedMethods.sorted().joined(separator: ",") }
        set { selectedMethods = newValue == "All" ? [] : [newValue] }
    }
    @Published var selectedStatuses: Set<String> = []
    var statusFilter: String {
        get { selectedStatuses.isEmpty ? "All" : selectedStatuses.sorted().joined(separator: ",") }
        set { selectedStatuses = newValue == "All" ? [] : [newValue] }
    }
    static let statusGroups = ["All", "Errors", "1xx", "2xx", "3xx", "4xx", "5xx"]

    var observedStatusCodes: [Int] {
        var codes = captureFacets.codes
        codes.formUnion(selectedStatuses.compactMap(Int.init))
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
        status = L10n.text("Simulator proxy on · {0}", proxy.networkService)
    }

    func disableSimulatorProxy() {
        guard let simulatorProxy else { return }
        do {
            try simulatorProxy.disable()
            self.simulatorProxy = nil
            status = L10n.text("Simulator proxy off")
        } catch {
            alert = error.localizedDescription
        }
    }

    func includeSimulatorHost(_ host: String) -> Bool {
        do {
            if let domains = try inspectionDomainsIncluding(host) { captureDomains = domains }
            return true
        } catch {
            alert = error.localizedDescription
            return false
        }
    }

    private func inspectionDomainsIncluding(_ hostname: String) throws -> String? {
        let host = hostname.lowercased()
        guard project == nil else { return nil }
        if let patterns = Self.parseCaptureDomains(captureDomains) {
            if patterns.isEmpty || activeHostsProfile?.routes[host] != nil || patterns.contains(where: { pattern in
                pattern.hasPrefix("*.") ? host.hasSuffix(pattern.dropFirst()) : host == pattern
            }) { return nil }
            if Self.parseCaptureDomains(host) == [host], patterns.count < 100 {
                return (patterns + [host]).joined(separator: ", ")
            }
        }
        throw NSError(domain: "TrafficLab.InspectDomains", code: 1, userInfo: [
            NSLocalizedDescriptionKey: L10n.text("Add {0} to Inspect Domains or clear the list, then try again.", host)
        ])
    }

    func saveDesktopResponseOverride(_ rule: ResponseOverride) throws {
        let domains = if rule.enabled && rule.selectedResponse.enabled && rule.capturedOrigin != nil {
            try inspectionDomainsIncluding(rule.host)
        } else { nil as String? }
        try saveResponseOverride(rule)
        if let domains { captureDomains = domains }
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
        status = L10n.text("Applying capture settings…")
        engine.terminate()
    }

    func prepareProxyCapture() async -> Bool {
        guard !usesLocalCapture else {
            alert = L10n.text("Stop capture and select HTTP Proxy mode to capture browser traffic through the proxy.")
            return false
        }
        if !capturing { startCapture() }
        for _ in 0..<100 {
            if replayAvailable { return true }
            guard capturing else { return false }
            do { try await Task.sleep(for: .milliseconds(100)) }
            catch { return false }
        }
        alert = L10n.text("The proxy is not ready. Check the engine log.")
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
    @Published private(set) var responseOverrides: [ResponseOverride] = []
    private enum OverrideScope: Equatable {
        case all
        case overridden(UUID?)
    }
    @Published private var overrideScope: OverrideScope = .all

    var responseOverrideFilter: UUID? {
        get {
            if case .overridden(let rule) = overrideScope { return rule }
            return nil
        }
        set {
            if showsOverriddenCalls || newValue != nil { setOverrideScope(true, rule: newValue) }
        }
    }

    var showsOverriddenCalls: Bool {
        get { overrideScope != .all }
        set { setOverrideScope(newValue, rule: responseOverrideFilter) }
    }

    func setOverrideScope(_ enabled: Bool, rule: UUID? = nil) {
        let next: OverrideScope = enabled ? .overridden(rule) : .all
        if next != overrideScope { overrideScope = next }
    }

    private var responseOverridesURL: URL { dataDirectory.appendingPathComponent("response-overrides.json") }

    func canOverrideResponse(_ host: String) -> Bool {
        !usesLocalCapture && (["localhost", "127.0.0.1", "::1"].contains(host) || activeHostsProfile?.routes[host] != nil)
    }

    func saveResponseOverride(_ rule: ResponseOverride) throws {
        let allowedTarget = !usesLocalCapture && (rule.capturedOrigin != nil || canOverrideResponse(rule.host))
        guard rule.valid, allowedTarget || !rule.enabled else {
            throw CocoaError(.validationMissingMandatoryProperty)
        }
        var rules = responseOverrides
        if let index = rules.firstIndex(where: { $0.id == rule.id }) { rules[index] = rule }
        else { rules.append(rule) }
        try persistResponseOverrides(rules)
    }

    func deleteResponseOverride(_ id: UUID) throws {
        try persistResponseOverrides(responseOverrides.filter { $0.id != id })
        if responseOverrideFilter == id { responseOverrideFilter = nil }
    }

    private func persistResponseOverrides(_ rules: [ResponseOverride]) throws {
        let data = try JSONEncoder().encode(rules)
        guard rules.count <= 100, data.count <= 8 * 1024 * 1024 else { throw CocoaError(.fileWriteOutOfSpace) }
        try data.write(to: responseOverridesURL, options: .atomic)
        responseOverrides = rules
    }

    @Published var localRule = LocalRule() {
        didSet {
            if let data = try? JSONEncoder().encode(localRule) {
                UserDefaults.standard.set(data, forKey: "localRule")
            }
        }
    }
    @Published var engineReady = false
    @Published var mcpStatus = L10n.text("Not started")
    @Published var mcpEnabled = true {
        didSet {
            UserDefaults.standard.set(mcpEnabled, forKey: "mcpEnabled")
            if mcpEnabled { startMCP() } else { stopMCP() }
        }
    }
    @Published var commandRunning = false
    @Published var status = L10n.text("Start capture to see requests here.")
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
    private let testCaptureStream = CaptureStreamDecoder()
    private var pendingCaptureBatch: [CapturedFlow] = []
    private var captureFlush: DispatchWorkItem?
    private var pipes: [Pipe] = []
    private var bridge: LocalBridge?
    private(set) var activeCA: URL?
    let dataDirectory: URL
    static let maxFlows = 100_000

    init(storageDirectory: URL? = nil, storeCaptureOnDisk: Bool = false) {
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
        } catch { alert = L10n.text("Could not read the project store: {0}", error.localizedDescription) }
        if storageDirectory == nil || storeCaptureOnDisk {
            do { history = try CaptureHistory(root: dataDirectory.appendingPathComponent("TemporaryCaptures")) }
            catch {
                alert = L10n.text("Could not open capture history. Keeping up to 10,000 requests in memory. {0}", error.localizedDescription)
            }
        }
        if UserDefaults.standard.object(forKey: "mcpEnabled") != nil {
            mcpEnabled = UserDefaults.standard.bool(forKey: "mcpEnabled")
        }
        if storageDirectory == nil, let data = UserDefaults.standard.data(forKey: "localRule"),
           let saved = try? JSONDecoder().decode(LocalRule.self, from: data) {
            localRule = saved
        }
        if let data = try? Data(contentsOf: responseOverridesURL),
           let rules = try? JSONDecoder().decode([ResponseOverride].self, from: data) {
            responseOverrides = rules
        }
        if storageDirectory == nil {
            captureDomains = UserDefaults.standard.string(forKey: "captureDomains") ?? ""
        }
        if storageDirectory == nil,
           let id = UserDefaults.standard.string(forKey: "activeHostsProfile"),
           let data = try? Data(contentsOf: hostsProfilesURL),
           let profiles = try? JSONDecoder().decode([HostsProfile].self, from: data),
           let profile = profiles.first(where: { $0.id.uuidString == id }),
           let current = try? String(contentsOf: SystemHosts.file, encoding: .utf8),
           SystemHosts.profileIsApplied(profile.contents, in: current) {
            activeHostsProfile = profile
        }
        if storageDirectory == nil {
            do { try SimulatorProxy.restoreInterruptedSession() }
            catch { alert = error.localizedDescription }
            if mcpEnabled { startMCP() }
        }
    }

    var project: RegisteredProject? { projects.first { $0.id == projectID } }
    private struct ScopeKey: Equatable {
        let revision: Int
        let domains: String
        let routes: Set<String>
        let projectCapture: Bool
    }

    private struct FilterKey: Equatable {
        let scope: ScopeKey
        let query: String
        let domain: String
        let includesSubdomains: Bool
        let methods: Set<String>
        let types: Set<String>
        let statuses: Set<String>
    }

    private var scopeKey: ScopeKey {
        ScopeKey(revision: flowRevision, domains: captureDomains,
                 routes: usesLocalCapture ? [] : Set(activeHostsProfile?.routes.keys.map { $0 } ?? []),
                 projectCapture: project != nil)
    }

    private struct FilterResult {
        let key: FilterKey
        let rows: [CapturedFlow]
        let overridden: [CapturedFlow]
        let byRule: [UUID: [CapturedFlow]]
        let ids: Set<String>
    }

    private var filterCache: FilterResult?
    private var selectedDetail: CapturedFlow?

    var selectedFlow: CapturedFlow? {
        guard let selection, filterResult.ids.contains(selection),
              !showsOverriddenCalls || positions[selection].map({
                  let rule = flows[$0].responseOverrideID
                  return rule != nil && (responseOverrideFilter == nil || responseOverrideFilter == rule)
              }) ?? filtered.contains(where: { $0.id == selection }) else {
            selectedDetail = nil
            return nil
        }
        if let selectedDetail, selectedDetail.id == selection {
            return selectedDetail
        }
        guard let flow = capturedFlow(selection) else { return nil }
        selectedDetail = flow
        return flow
    }

    private var filterResult: FilterResult {
        let key = FilterKey(scope: scopeKey, query: query, domain: selectedDomain,
                            includesSubdomains: selectsDomainGroup, methods: selectedMethods,
                            types: selectedTypes, statuses: selectedStatuses)
        if let filterCache, filterCache.key == key { return filterCache }
        let candidates = scopedFlows.filter { flow in
            (selectedMethods.isEmpty || selectedMethods.contains(flow.method))
                && (selectedStatuses.isEmpty || selectedStatuses.contains { Self.statusMatches(flow.status, filter: $0) })
                && (selectedTypes.isEmpty || selectedTypes.contains(flow.resourceType))
                && matchesDomain(flow)
        }
        let matches: [CapturedFlow]
        if query.isEmpty {
            matches = candidates
        } else if let history {
            let metadataMatches = Set(candidates.lazy.filter { $0.matchesSearch(self.query) }.map(\.id))
            let remaining = candidates.lazy.map(\.id).filter { !metadataMatches.contains($0) && !self.searchedBodies.contains($0) }
            if bodySearchTask == nil, !remaining.isEmpty { searchBodies(Array(remaining), in: history) }
            matches = candidates.filter { metadataMatches.contains($0.id) || bodyMatches.contains($0.id) }
        } else {
            matches = candidates.filter { $0.matchesSearch(query) }
        }
        var overridden: [CapturedFlow] = []
        var byRule: [UUID: [CapturedFlow]] = [:]
        for flow in matches {
            guard let rule = flow.responseOverrideID else { continue }
            overridden.append(flow)
            byRule[rule, default: []].append(flow)
        }
        let result = FilterResult(key: key, rows: matches, overridden: overridden,
                                  byRule: byRule, ids: Set(matches.map(\.id)))
        filterCache = result
        return result
    }

    private func searchBodies(_ ids: [String], in history: CaptureHistory) {
        let query = query
        changedDuringSearch.removeAll()
        bodySearchTask = Task { [weak self] in
            guard let self, !Task.isCancelled else { return }
            self.searchingBodies = true
            let worker = Task.detached(priority: .userInitiated) {
                var matches: Set<String> = []
                for start in stride(from: 0, to: ids.count, by: 32) {
                    if Task.isCancelled { break }
                    matches.formUnion(history.matchingBodies(Array(ids[start..<min(start + 32, ids.count)]), query: query))
                }
                return matches
            }
            let matches = await withTaskCancellationHandler {
                await worker.value
            } onCancel: { worker.cancel() }
            guard !Task.isCancelled else { return }
            self.searchedBodies.formUnion(ids.lazy.filter { !self.changedDuringSearch.contains($0) })
            self.bodyMatches.formUnion(matches.subtracting(self.changedDuringSearch))
            self.filterCache = nil
            self.orderCache = nil
            self.bodySearchTask = nil
            self.searchingBodies = false
        }
    }

    var filteredWithoutResponseOverrides: [CapturedFlow] { filterResult.rows }
    var overriddenCount: Int { filterResult.overridden.count }

    var filtered: [CapturedFlow] {
        guard showsOverriddenCalls else { return filterResult.rows }
        if let responseOverrideFilter { return filterResult.byRule[responseOverrideFilter] ?? [] }
        return filterResult.overridden
    }

    private var orderCache: (key: FilterKey, rule: UUID?, overridden: Bool,
                             sort: [KeyPathComparator<CapturedFlow>], rows: [CapturedFlow])?

    func orderedFlows(using sort: [KeyPathComparator<CapturedFlow>]) -> [CapturedFlow] {
        guard !sort.isEmpty else { return filtered }
        let key = filterResult.key
        if let orderCache, orderCache.key == key, orderCache.rule == responseOverrideFilter,
           orderCache.overridden == showsOverriddenCalls, orderCache.sort == sort { return orderCache.rows }
        let rows = filtered.sorted(using: sort)
        orderCache = (key, responseOverrideFilter, showsOverriddenCalls, sort, rows)
        return rows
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
        let bundle = TrafficLabResources.bundle
        return bundle.resourceURL ?? bundle.bundleURL
    }

    func resource(_ name: String) -> URL {
        resources.appendingPathComponent(name)
    }

    var mcpIsListening: Bool { bridge != nil }

    var socketPath: String { dataDirectory.appendingPathComponent("mcp.sock").path }

    func startMCP() {
        guard bridge == nil else { return }
        do {
            bridge = try LocalBridge(path: socketPath) { [weak self] request in
                self?.handleBridge(request) ?? ["error": ["code": "APP_CLOSED", "message": "App is closing"]]
            }
            mcpStatus = L10n.text("Ready · Local user only")
        } catch { mcpStatus = L10n.text("Connection failed · {0}", error.localizedDescription) }
    }

    func stopMCP() {
        bridge?.stop(); bridge = nil
        mcpStatus = L10n.text("Disconnected")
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
        func matching() -> [CapturedFlow] {
            let candidates = flows.filter { (m == "All" || $0.method == m) && Self.statusMatches($0.status, filter: s) }
            guard !q.isEmpty, let history else { return candidates.filter { $0.matchesSearch(q) } }
            let bodyIDs = candidates.filter { !$0.matchesSearch(q) }.map(\.id)
            let found = history.matchingBodies(bodyIDs, query: q)
            return candidates.filter { $0.matchesSearch(q) || found.contains($0.id) }
        }
        let limit = min(200, max(1, args["limit"] as? Int ?? 50))
        switch method {
        case "app_status":
            return ["result": ["version": "0.1.18", "capturing": capturing, "engineReady": engineReady,
                "flowCount": flows.count, "visibleCount": filtered.count, "mcp": mcpStatus]]
        case "projects_list":
            return ["result": projects.map { ["id": $0.id, "name": $0.name] }]
        case "traffic_search":
            let matched = matching()
            let offset = min(matched.count, max(0, args["offset"] as? Int ?? 0))
            let rows: [[String: Any]] = matched.dropFirst(offset).prefix(limit).map {
                ["id": $0.id, "url": $0.url, "method": $0.method, "status": $0.status,
                 "durationMs": $0.durationMs, "size": $0.size, "timestamp": $0.timestamp,
                 "responseOverrideID": $0.responseOverrideID.map { $0.uuidString } as Any? ?? NSNull()]
            }
            return ["result": ["total": matched.count, "offset": offset, "items": rows]]
        case "traffic_inspect":
            guard let id = args["id"] as? String, let flow = capturedFlow(id),
                  let encoded = try? JSONEncoder().encode(flow),
                  let value = try? JSONSerialization.jsonObject(with: encoded) else { return failure("FLOW_NOT_FOUND", "Request is no longer in the capture buffer") }
            return ["result": value]
        case "traffic_export":
            let matched = matching()
            let format = args["format"] as? String ?? "json"
            guard ["json", "har", "csv"].contains(format),
                  let data = try? FlowExporter.data(matched.prefix(limit).compactMap { capturedFlow($0.id) }, format: format), data.count < 3 * 1024 * 1024 else {
                return failure("EXPORT_LIMIT", "Use a narrower query or a lower limit")
            }
            return ["result": ["format": format, "count": min(matched.count, limit), "text": String(decoding: data, as: UTF8.self)]]
        case "response_overrides_list":
            return ["result": responseOverrides.map(\.mcpSummary)]
        case "response_override_create":
            guard let id = args["flow_id"] as? String,
                  let flow = capturedFlow(id) else {
                return failure("FLOW_NOT_FOUND", "Request is no longer in the capture buffer")
            }
            guard var rule = ResponseOverride(flow: flow), canOverrideResponse(rule.host) else {
                return failure("TARGET_NOT_LOCAL", "Overrides require an HTTP proxy capture of a loopback or active Hosts development domain")
            }
            guard let status = args["status"] as? Int, let body = args["body"] as? String,
                  body.utf8.count <= 8192, let contentType = args["content_type"] as? String else {
                return failure("INVALID_ARGUMENT", "Provide status, content type and a replacement body up to 8 KiB")
            }
            rule.status = status
            rule.body = body
            rule.contentType = contentType
            if let pattern = args["pattern"] as? String { rule.pattern = pattern }
            guard rule.valid else { return failure("INVALID_ARGUMENT", "Invalid response override") }
            do { try saveResponseOverride(rule) }
            catch { return failure("OVERRIDE_SAVE_FAILED", "Could not save the local response override") }
            return ["result": rule.mcpSummary]
        case "response_override_set_enabled":
            guard let id = (args["rule_id"] as? String).flatMap(UUID.init(uuidString:)),
                  var rule = responseOverrides.first(where: { $0.id == id }) else {
                return failure("RULE_NOT_FOUND", "No response override has that ID")
            }
            guard let enabled = args["enabled"] as? Bool else {
                return failure("INVALID_ARGUMENT", "Enabled must be a boolean")
            }
            guard !enabled || canOverrideResponse(rule.host) else {
                return failure("TARGET_NOT_LOCAL", "The configured development target is no longer available")
            }
            rule.enabled = enabled
            do { try saveResponseOverride(rule) }
            catch { return failure("OVERRIDE_SAVE_FAILED", "Could not save the local response override") }
            return ["result": rule.mcpSummary]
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
                alert = L10n.text("You can edit up to 64 KiB of the body.")
                return
            }
            let command = forward ? (body.map { "edit\n" + $0 } ?? "continue") : "cancel"
            try Data(command.utf8).write(to: file, options: .atomic)
            pendingRequests.removeAll { $0.id == request.id }
        } catch { alert = error.localizedDescription }
    }

    func receive(_ data: Data) {
        receiveEvents(testCaptureStream.decode(data), batchUpdates: false)
    }

    private func receiveEvents(_ events: [CaptureStreamDecoder.Event], batchUpdates: Bool) {
        var messages: [String] = []
        for event in events {
            switch event {
            case .flow(let flow): pendingCaptureBatch.append(flow)
            case .webSocket(let frame): pendingWebSocketFrames.append(frame)
            case .message(let text): messages.append(text)
            }
        }
        for text in messages {
            if text == "TLREADY" {
                engineReady = true
                status = usesLocalCapture ? L10n.text("Capturing · Mac outbound traffic") : L10n.text("Capturing · 127.0.0.1:{0}", port)
            } else if text.hasPrefix("TLOVERRIDEERROR ") {
                alert = L10n.text("Could not apply response override rules. ") + String(text.dropFirst("TLOVERRIDEERROR ".count))
            } else if text.hasPrefix("TLUPSTREAMCAERROR ") {
                alert = L10n.text("Could not apply the upstream CA. ") + String(text.dropFirst("TLUPSTREAMCAERROR ".count))
            } else if text.hasPrefix("TLPENDING "),
                      let item = try? JSONDecoder().decode(PendingRequest.self, from: Data(text.dropFirst(10).utf8)) {
                pendingRequests.append(item)
                DispatchQueue.main.asyncAfter(deadline: .now() + 30) { [weak self] in
                    self?.pendingRequests.removeAll { $0.id == item.id }
                }
            } else { log(text + "\n") }
        }
        let total = pendingCaptureBatch.count + pendingWebSocketFrames.count
        if !batchUpdates || total >= 128 {
            flushCaptureBatch()
        } else if captureFlush == nil && total > 0 {
            let work = DispatchWorkItem { [weak self] in self?.flushCaptureBatch() }
            captureFlush = work
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(50), execute: work)
        }
    }

    private func flushCaptureBatch() {
        captureFlush?.cancel()
        captureFlush = nil
        let batch = pendingCaptureBatch
        pendingCaptureBatch = []
        ingest(batch)
        if !pendingWebSocketFrames.isEmpty {
            let retained = (webSocketFrames + pendingWebSocketFrames).suffix(512)
            webSocketFrames = retained.filter { positions[$0.flowID] != nil }
            pendingWebSocketFrames.removeAll()
        }
    }

    private func ingest(_ batch: [CapturedFlow]) {
        guard !batch.isEmpty else { return }
        var rows = flows
        if history == nil || positions.count != rows.count {
            positions = Dictionary(rows.enumerated().map { ($0.element.id, $0.offset) },
                                   uniquingKeysWith: { first, _ in first })
        }
        var updates = positions
        for flow in batch {
            let row = history == nil ? flow : flow.summary
            if let index = updates[flow.id] { rows[index] = row }
            else { updates[flow.id] = rows.count; rows.append(row) }
        }
        let capacity = history == nil ? 10_000 : Self.maxFlows
        var overflow = max(0, rows.count - capacity)
        if overflow > 0, history != nil { overflow = min(rows.count, max(512, overflow)) }
        var evicted: [String] = []
        while true {
            evicted = rows.prefix(overflow).map(\.id)
            do {
                let removed = Set(evicted)
                try history?.apply(batch.filter { !removed.contains($0.id) }, removing: evicted)
                break
            } catch {
                if CaptureHistory.isFull(error), overflow < flows.count {
                    overflow = min(flows.count, max(512, overflow * 2))
                } else {
                    alert = error.localizedDescription
                    return
                }
            }
        }
        if overflow > 0 {
            rows.removeFirst(overflow)
            updates = Dictionary(uniqueKeysWithValues: rows.enumerated().map { ($0.element.id, $0.offset) })
        }
        let invalidated = Set(batch.map(\.id)).union(evicted)
        searchedBodies.subtract(invalidated)
        bodyMatches.subtract(invalidated)
        if bodySearchTask != nil { changedDuringSearch.formUnion(invalidated) }
        if let selectedDetail, invalidated.contains(selectedDetail.id) { self.selectedDetail = nil }
        positions = updates
        flows = rows
    }

    func startCapture() {
        guard !capturing else { return }
        guard FileManager.default.isExecutableFile(atPath: enginePath) else {
            alert = L10n.text("Select the mitmdump executable in Settings. The mitmproxy engine is required.")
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
                    alert = L10n.text("Enter comma-separated process names or PIDs.")
                    return
                }
                arguments += ["--mode", mode]
            }
            let routes = usesLocalCapture ? [:] : activeHostsProfile?.routes ?? [:]
            guard !routes.values.contains(where: { $0.port == port }) else {
                alert = L10n.text("Use a different port for the local server and the TrafficLab proxy.")
                return
            }
            var domains: [String] = []
            if project == nil {
                guard let parsed = Self.parseCaptureDomains(captureDomains) else {
                    alert = L10n.text("Enter domain names or patterns such as *.example.com, without URLs or ports.")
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
            env.removeValue(forKey: "TRAFFICLAB_RESPONSE_OVERRIDES")
            if !usesLocalCapture { env["TRAFFICLAB_RESPONSE_OVERRIDES"] = responseOverridesURL.path }
            env["TRAFFICLAB_HOST_ROUTES"] = String(decoding: try JSONEncoder().encode(routes), as: UTF8.self)
            env["PYTHONUNBUFFERED"] = "1"
            env["PYTHONDONTWRITEBYTECODE"] = "1"
            env.removeValue(forKey: "TRAFFICLAB_LOCAL_RULE")
            if localRule.enabled {
                guard localRule.valid else {
                    alert = L10n.text("Check the local response rule settings.")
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
            let stream = CaptureStreamDecoder()
            let handoff = DispatchSemaphore(value: 2)
            engineReady = false
            output.fileHandleForReading.readabilityHandler = { [weak self, weak proc] handle in
                let bytes = handle.availableData
                guard !bytes.isEmpty else { handle.readabilityHandler = nil; return }
                let events = stream.decode(bytes)
                guard !events.isEmpty else { return }
                handoff.wait()
                DispatchQueue.main.async {
                    defer { handoff.signal() }
                    guard let self, let proc, self.engine === proc else { return }
                    self.receiveEvents(events, batchUpdates: true)
                }
            }
            proc.terminationHandler = { [weak self] p in
                DispatchQueue.main.async {
                    guard let self, self.engine === p else { return }
                    self.flushCaptureBatch()
                    self.capturing = false
                    self.engineReady = false
                    self.status = L10n.text("Capture stopped · Exit {0}", p.terminationStatus)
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
            status = usesLocalCapture ? L10n.text("Starting local capture · Check the macOS extension approval prompt.") : L10n.text("Starting engine · 127.0.0.1:{0} · Check the log for readiness.", port)
            DispatchQueue.main.asyncAfter(deadline: .now() + 15) { [weak self, weak proc] in
                guard let self, let proc, self.engine === proc, self.capturing, !self.engineReady else { return }
                self.status = L10n.text("The engine is taking longer than expected. Check for a macOS folder access prompt or review the log.")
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
            alert = L10n.text("The engine has not generated a CA yet. Check the log and try again.")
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
                    self.log(L10n.text("\nProject command exited with code {0}\n", p.terminationStatus))
                    self.command = nil
                }
            }
            try proc.run()
            command = proc
            commandRunning = true
            log(L10n.text("\nPreparing {0} · The command will start after certificate verification.\n", item.name))
        } catch { alert = error.localizedDescription }
    }

    func stopCommand() {
        // Python's SIGTERM handler converts termination into managed group cleanup.
        command?.terminate()
    }

    func exportData(_ format: String) throws -> Data {
        guard bodySearchTask == nil else { throw CocoaError(.userCancelled) }
        return try FlowExporter.data(filtered.compactMap { capturedFlow($0.id) }, format: format)
    }

    func export(_ format: String) {
        let list = filtered
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "trafficlab-\(Int(Date().timeIntervalSince1970)).\(format)"
        panel.allowedContentTypes = format == "csv" ? [.commaSeparatedText] : format == "har" ? [UTType(filenameExtension: "har") ?? .data] : [.json]
        panel.message = L10n.text("Exporting {0} requests from the current filter. URLs and bodies may contain sensitive information.", list.count)
        if panel.runModal() == .OK, let url = panel.url {
            do {
                try FlowExporter.write(list, format: format, to: url, load: capturedFlow)
                status = L10n.text("Exported {0} requests · {1}", list.count, url.lastPathComponent)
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
