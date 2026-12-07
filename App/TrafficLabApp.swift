import AppKit
import SwiftUI

@main
struct TrafficLabApp: App {
    @StateObject private var model = AppModel()
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        WindowGroup {
            MainView(model: model)
                .frame(minWidth: 1040, minHeight: 700)
                .onAppear { delegate.model = model }
        }
        .defaultSize(width: 1440, height: 900)
        .commands {
            CommandGroup(replacing: .printItem) {
                Button("호출 목록 인쇄…") { model.printFlows() }
                    .keyboardShortcut("p")
                    .disabled(model.filtered.isEmpty)
            }
        }
        Settings { EngineSettings(model: model).frame(width: 640) }
    }
}

private enum TrafficLabIcon {
    static let image = Bundle.main.url(forResource: "TrafficLab", withExtension: "icns")
        .flatMap { NSImage(contentsOf: $0) }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    weak var model: AppModel?
    func applicationDidFinishLaunching(_ notification: Notification) {
        if let icon = TrafficLabIcon.image { NSApp.applicationIconImage = icon }
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }
    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated { model?.stopCapture(); model?.stopMCP() }
    }
}

struct MainView: View {
    @ObservedObject var model: AppModel
    @State private var enablingSimulatorProxy = false
    @State private var openingSimulator = false
    @State private var showHosts = false
    @State private var certificateToTrust: CaptureCertificateTrust?
    @State private var installingCertificate = false
    @State private var showLocalRules = false
    @State private var prettyBody = true
    @State private var retryFlow: CapturedFlow?
    @State private var requestDraft: RequestDraft?
    @State private var comparisonBaseline: CapturedFlow?
    @State private var comparison: ResponseComparison?
    @State private var detailTab = "Response"
    @State private var showLogs = false
    @State private var collapsedDomainGroups: Set<String> = []
    @State private var columnSort: [KeyPathComparator<CapturedFlow>] = []
    @AppStorage("trafficTableColumns") private var tableColumns = TableColumnCustomization<CapturedFlow>()
    private static let captureTimeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss.SSS"
        return formatter
    }()

    private func captureTime(_ timestamp: Double?) -> some View {
        Text(timestamp.map { Self.captureTimeFormatter.string(from: Date(timeIntervalSince1970: $0)) } ?? "—")
            .font(.caption.monospacedDigit())
    }

    @FocusState private var searchFocused: Bool

    var body: some View {
        NavigationSplitView {
            VStack(alignment: .leading, spacing: 0) {
                Label {
                    Text("TrafficLab").font(.title2.weight(.semibold))
                } icon: {
                    if let icon = TrafficLabIcon.image {
                        Image(nsImage: icon).resizable().scaledToFit().frame(width: 30, height: 30)
                    } else {
                        Image(systemName: "network")
                    }
                }.padding(20)
                Divider()
                VStack(alignment: .leading, spacing: 8) {
                    Picker("캡처 방식", selection: $model.localCapture) {
                        Text("HTTP 프록시").tag(false)
                        Text("Mac 앱 직접 캡처").tag(true)
                    }.disabled(model.capturing)
                    if model.localCapture {
                        TextField("프로세스 이름 또는 PID", text: $model.captureProcesses)
                            .disabled(model.capturing)
                        Text("쉼표로 구분 · 비우면 지원되는 발신 트래픽 전체")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    if !model.usesLocalCapture {
                        Text("프록시 127.0.0.1:\(String(model.port))")
                            .font(.caption.monospaced()).textSelection(.enabled)
                        Button {
                            if let url = model.activeHostsProfile?.testURL {
                                Task {
                                    if await model.prepareProxyCapture() { model.openCaptureBrowser(at: url) }
                                }
                            } else {
                                model.openCaptureBrowser()
                            }
                        } label: {
                            sidebarActionLabel("캡처용 Chrome 열기", icon: "globe")
                        }.disabled(!model.replayAvailable && model.activeHostsProfile?.testURL == nil)
                        Text("일반 브라우저 창은 시스템 프록시를 설정해야 수집됩니다.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Toggle(isOn: Binding(
                        get: { model.simulatorProxy != nil },
                        set: { enabled in
                            if enabled { enableSimulatorProxy() }
                            else { model.disableSimulatorProxy() }
                        }
                    )) {
                        sidebarActionLabel("시뮬레이터 프록시", icon: "antenna.radiowaves.left.and.right")
                    }
                    .toggleStyle(.switch)
                    .padding(.leading, 12)
                    .disabled(enablingSimulatorProxy || openingSimulator ||
                              (model.simulatorProxy == nil && simulatorDomains.isEmpty))
                    if enablingSimulatorProxy {
                        Text("프록시 연결 중…").font(.caption).foregroundStyle(.secondary)
                    } else if let proxy = model.simulatorProxy {
                        Text(proxy.networkService + " · " + proxy.hosts.sorted().joined(separator: ", "))
                            .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    } else if simulatorDomains.isEmpty {
                        Text("검사 도메인이나 Hosts 프로필을 추가하면 켤 수 있습니다.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Button { openSimulator() } label: {
                        sidebarActionLabel(openingSimulator ? "시뮬레이터 여는 중…" : "iOS Simulator 열기", icon: "iphone")
                    }
                    .disabled(enablingSimulatorProxy || openingSimulator)
                    Text("HTTPS 본문을 검사하려면 클라이언트에서 캡처 CA를 신뢰해야 합니다.")
                        .font(.caption).foregroundStyle(.secondary)
                    Button {
                        if let url = model.activeCA, let certificate = CaptureCertificateTrust(url: url) {
                            certificateToTrust = certificate
                        } else {
                            model.alert = "캡처를 시작한 뒤 공개 CA 파일이 생성되었는지 확인하세요."
                        }
                    } label: {
                        sidebarActionLabel(installingCertificate ? "CA 신뢰 설정 중…" : "캡처 CA 신뢰 설정…",
                                           icon: "checkmark.shield")
                    }.disabled(model.activeCA == nil || installingCertificate)
                    Button {
                        if let url = model.activeCA { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                    } label: {
                        sidebarActionLabel("CA 파일 위치 열기", icon: "folder")
                    }.disabled(model.activeCA == nil)
                    Divider()
                    Button { showHosts = true } label: { sidebarActionLabel("Hosts 프로필", icon: "doc.text") }
                    SettingsLink { sidebarActionLabel("엔진 설정", icon: "gearshape") }
                }
                .buttonStyle(.bordered)
                .controlSize(.regular)
                .padding(16)
                List {
                    Section("캡처된 도메인") {
                        domainButton("전체 호출", host: "", count: model.scopedFlows.count, icon: "tray.full")
                        ForEach(model.domainGroups, id: \.domain) { group in
                            if group.hosts.count == 1 && group.hosts.first?.host == group.domain {
                                domainButton(group.domain, host: group.domain, count: group.count, icon: "globe", group: true)
                            } else {
                                DisclosureGroup(isExpanded: Binding(
                                    get: { !collapsedDomainGroups.contains(group.domain) },
                                    set: { expanded in
                                        if expanded { collapsedDomainGroups.remove(group.domain) }
                                        else { collapsedDomainGroups.insert(group.domain) }
                                    }
                                )) {
                                    ForEach(group.hosts, id: \.host) { entry in
                                        domainButton(entry.host, host: entry.host, count: entry.count, icon: "globe")
                                    }
                                } label: {
                                    domainButton(group.domain, host: group.domain, count: group.count, icon: "folder", group: true)
                                }
                            }
                        }
                    }
                }.listStyle(.sidebar)
            }.navigationSplitViewColumnWidth(min: 210, ideal: 240)
        } detail: {
            VStack(spacing: 0) {
                header
                Divider()
                filterBar
                if let pending = model.pendingRequests.first {
                    BreakpointControls(request: pending, model: model).id(pending.id)
                }
                Divider()
                HSplitView {
                    flowList.frame(minWidth: 470, maxHeight: .infinity, alignment: .top)
                    inspector.frame(minWidth: 300, idealWidth: 430, maxHeight: .infinity, alignment: .top)
                }.frame(maxHeight: .infinity)
                if showLogs {
                    Divider()
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Label("실행 로그", systemImage: "terminal").font(.headline)
                            Spacer()
                            Button("로그 지우기") { model.logs = "" }.buttonStyle(.borderless)
                        }
                        ScrollView([.vertical, .horizontal]) {
                            Text(model.logs.isEmpty ? "엔진과 프로젝트 실행 결과가 여기에 표시됩니다." : model.logs)
                                .font(.system(.caption, design: .monospaced))
                                .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }.padding(12).frame(height: 155)
                }
                Divider()
                HStack(spacing: 8) {
                    Image(systemName: model.capturing ? "record.circle.fill" : "circle")
                        .foregroundStyle(model.capturing ? .red : .secondary)
                    Text(model.status).font(.caption).lineLimit(2)
                    Spacer()
                    Text("\(model.filtered.count) / \(model.scopedFlows.count)건").font(.caption.monospacedDigit())
                }.padding(.horizontal, 16).padding(.vertical, 10)
            }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .onChange(of: model.selection) { _, _ in
            detailTab = "Response"
        }
        .sheet(item: $comparison) { pair in
            ResponseComparisonView(pair: pair)
        }
        .sheet(item: $requestDraft) { draft in
            RequestEditor(draft: draft, model: model)
        }
        .sheet(isPresented: $showLocalRules) { LocalRuleEditor(model: model) }
        .sheet(item: $certificateToTrust) { certificate in
            VStack(alignment: .leading, spacing: 12) {
                Text("TrafficLab CA 신뢰 설정").font(.title2.weight(.semibold))
                Text("현재 캡처 CA를 사용자 키체인에 추가하고 SSL용으로 신뢰합니다. 이 설정은 캡처용 Chrome 외에 이 사용자 계정의 다른 앱에도 적용될 수 있습니다.")
                Text("SHA-256").font(.caption.weight(.semibold))
                Text(certificate.id).font(.caption.monospaced()).textSelection(.enabled)
                HStack {
                    Spacer()
                    Button("취소") { certificateToTrust = nil }.keyboardShortcut(.cancelAction)
                    Button("SSL 신뢰 적용") {
                        certificateToTrust = nil
                        installTrust(certificate)
                    }.buttonStyle(.borderedProminent)
                }
            }.padding(24).frame(width: 500)
        }
        .sheet(isPresented: $showHosts) { HostsEditor(model: model) }
        .confirmationDialog("저장된 요청을 다시 전송할까요?", isPresented: Binding(
            get: { retryFlow != nil }, set: { if !$0 { retryFlow = nil } }
        ), presenting: retryFlow) { flow in
            Button("재전송", role: .destructive) { model.retry(flow) }
        } message: { flow in
            Text("\(flow.method) \(flow.url)\n서버 상태가 바뀔 수 있습니다. 마스킹된 헤더는 제외됩니다.")
        }
        .alert("TrafficLab", isPresented: Binding(get: { model.alert != nil }, set: { if !$0 { model.alert = nil } })) {
            Button("확인", role: .cancel) { model.alert = nil }
        } message: { Text(model.alert ?? "") }
    }

    private func installTrust(_ certificate: CaptureCertificateTrust) {
        installingCertificate = true
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try certificate.install() }
            DispatchQueue.main.async {
                installingCertificate = false
                switch result {
                case .success:
                    model.status = "CA SSL 신뢰를 확인했습니다. 캡처용 Chrome을 종료 후 다시 열어주세요."
                case .failure(let error):
                    model.alert = "CA 신뢰 설정을 확인하지 못했습니다. " + error.localizedDescription
                }
            }
        }
    }

    private func domainButton(_ title: String, host: String, count: Int, icon: String, group: Bool = false) -> some View {
        let selected = model.selectedDomain == host && model.selectsDomainGroup == group
        return Button {
            model.selectDomain(host, includeSubdomains: group)
        } label: {
            HStack {
                Label(title, systemImage: icon).lineLimit(1)
                Spacer()
                Text(count.formatted()).monospacedDigit().foregroundStyle(.secondary)
            }
            .padding(.vertical, 5)
            .padding(.horizontal, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(selected ? Color.accentColor.opacity(0.18) : Color.clear,
                        in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .help(title)
    }

    private var header: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(model.selectedDomain.isEmpty ? "일반 캡처" : model.selectedDomain)
                    .font(.title2.weight(.semibold)).lineLimit(1)
                Text(model.usesLocalCapture ? "Mac 앱 직접 캡처" : "HTTP 프록시 · 127.0.0.1:" + String(model.port))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            CaptureDomainFilter(domains: $model.captureDomains, capturing: model.capturing)
            Button { showLocalRules = true } label: {
                Label("트래픽 규칙", systemImage: "slider.horizontal.3")
            }
            Button { requestDraft = RequestDraft() } label: {
                Label("새 요청", systemImage: "square.and.pencil")
            }.disabled(model.usesLocalCapture)
            Button { model.capturing ? model.stopCapture() : model.startCapture() } label: {
                Label(model.capturing ? "캡처 중지" : "캡처 시작", systemImage: model.capturing ? "stop.circle" : "record.circle")
            }.buttonStyle(.borderedProminent)
            Toggle(isOn: $showLogs) { Label("실행 로그", systemImage: "terminal").labelStyle(.iconOnly) }.toggleStyle(.button)
                .help("실행 로그 표시 또는 숨기기").accessibilityLabel("실행 로그 표시 또는 숨기기")
        }.padding(20)
    }

    private var filterBar: some View {
        VStack(alignment: .leading, spacing: 8) {
        HStack(spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
                TextField("URL, 호스트, 상태 또는 응답 본문 검색", text: $model.query)
                    .textFieldStyle(.plain).focused($searchFocused).accessibilityLabel("호출 검색")
                if !model.query.isEmpty {
                    Button { model.query = ""; searchFocused = true } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).accessibilityLabel("검색어 지우기")
                }
            }.padding(8).background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
            Button("호출 검색") { searchFocused = true }.keyboardShortcut("f").hidden()
                .frame(width: 0, height: 0).accessibilityHidden(true)
            Menu {
                Button("전체 유형") { model.selectedTypes.removeAll() }
                Divider()
                ForEach(model.availableTypes, id: \.self) { type in
                    Toggle(type, isOn: Binding(
                        get: { model.selectedTypes.contains(type) },
                        set: { selected in
                            if selected { model.selectedTypes.insert(type) }
                            else { model.selectedTypes.remove(type) }
                        }
                    ))
                }
            } label: {
                Label(model.selectedTypes.isEmpty ? "유형" : model.selectedTypes.sorted().joined(separator: ", "),
                      systemImage: "doc")
                    .lineLimit(1)
            }
            .help("응답 Content-Type 또는 URL 확장자로 필터링")
            .disabled(model.availableTypes.isEmpty)
            Picker("상태", selection: $model.statusFilter) {
                ForEach(AppModel.statusGroups, id: \.self) { group in
                    Text(group == "All" ? "전체" : group == "Errors" ? "전체 오류" : group).tag(group)
                }
                if !model.observedStatusCodes.isEmpty {
                    Divider()
                    ForEach(model.observedStatusCodes, id: \.self) { code in
                        Text(code == 0 ? "연결 실패" : String(code)).tag(String(code))
                    }
                }
            }.frame(width: 125)
            Menu {
                Button("JSON 내보내기…") { model.export("json") }
                Button("HAR 내보내기…") { model.export("har") }
                Button("CSV 내보내기…") { model.export("csv") }
                Divider()
                Button("호출 목록 인쇄 / PDF…") { model.printFlows() }
            } label: { Label("출력", systemImage: "square.and.arrow.up") }
                .disabled(model.filtered.isEmpty)
            Button("지우기") { model.flows = []; model.selectDomain(""); comparisonBaseline = nil }.disabled(model.flows.isEmpty)
        }
            ScrollView(.horizontal) {
                HStack(spacing: 6) {
                    methodBadge("전체", selected: model.selectedMethods.isEmpty) { model.selectedMethods.removeAll() }
                    ForEach(Set(["GET", "POST", "PUT", "PATCH", "DELETE", "OPTIONS", "HEAD"] + model.flows.map(\.method)).sorted(), id: \.self) { method in
                        methodBadge(method, selected: model.selectedMethods.contains(method)) {
                            if !model.selectedMethods.insert(method).inserted { model.selectedMethods.remove(method) }
                        }
                    }
                }
            }.scrollIndicators(.hidden).accessibilityLabel("HTTP 메서드 필터")
            if !model.selectedMethods.isEmpty || !model.selectedTypes.isEmpty || model.statusFilter != "All" || !model.query.isEmpty {
                Button("필터 초기화", action: resetFilters).buttonStyle(.link).font(.caption)
            }
        }.padding(.horizontal, 16).padding(.vertical, 12)
    }

    private func resetFilters() {
        model.query = ""
        model.selectedMethods.removeAll()
        model.selectedTypes.removeAll()
        model.statusFilter = "All"
    }

    private func methodBadge(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: selected ? "checkmark.circle.fill" : "circle")
                .font(.caption.monospaced()).padding(.horizontal, 8).padding(.vertical, 4)
                .background(selected ? Color.accentColor.opacity(0.18) : Color.secondary.opacity(0.10), in: Capsule())
        }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func sidebarActionLabel(_ title: String, icon: String) -> some View {
        Label {
            Text(title)
                .lineLimit(1)
        } icon: {
            Image(systemName: icon)
                .frame(width: 16)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func panelEmptyState(
        _ title: LocalizedStringKey,
        icon: String,
        description: String,
        @ViewBuilder actions: () -> some View
    ) -> some View {
        ContentUnavailableView {
            Label(title, systemImage: icon)
        } description: {
            Text(description)
                .frame(maxWidth: 320)
                .multilineTextAlignment(.center)
        } actions: {
            actions()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder private var flowList: some View {
        if model.scopedFlows.isEmpty {
            panelEmptyState(
                "수집된 호출이 없습니다",
                icon: "network",
                description: model.usesLocalCapture
                    ? "캡처를 시작하고 대상 Mac 앱에서 새 연결을 발생시키세요."
                    : "캡처를 시작한 뒤 클라이언트의 HTTP·HTTPS 프록시를 127.0.0.1:\(model.port)로 지정하세요."
            ) {}
        } else {
            let visibleRows = model.filtered
            Table(columnSort.isEmpty ? visibleRows : visibleRows.sorted(using: columnSort),
                  selection: $model.selection, sortOrder: $columnSort, columnCustomization: $tableColumns) {
                TableColumn("메서드", value: \.method) { flow in
                    Text(flow.method).font(.system(.caption, design: .monospaced).weight(.medium))
                }.width(min: 56, ideal: 68).customizationID("method")
                TableColumn("호출", value: \.url) { flow in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(flow.path).font(.system(.body, design: .monospaced)).lineLimit(1).truncationMode(.middle)
                        Text(flow.host).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }.padding(.vertical, 3)
                }.width(min: 150, ideal: 370).customizationID("url")
                TableColumn("유형", value: \.resourceType) { flow in
                    Text(flow.resourceType).font(.caption.monospaced())
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(.quaternary, in: Capsule())
                }.width(min: 50, ideal: 65).customizationID("type")
                TableColumn("상태", value: \.status) { flow in
                    Text(flow.status == 0 ? "ERR" : String(flow.status))
                        .foregroundStyle(flow.status == 0 || flow.status >= 400 ? .red : .primary)
                }.width(min: 48, ideal: 60).customizationID("status")
                TableColumn("CDN 캐시", value: \.cacheSummary) { flow in
                    Text(flow.cacheSummary.isEmpty ? "—" : flow.cacheSummary)
                        .font(.caption).lineLimit(1)
                        .help(flow.cacheSummary.isEmpty ? "응답에 CDN 캐시 상태 헤더가 없습니다." : flow.cacheSummary)
                }.width(min: 74, ideal: 130).customizationID("cdnCache")
                TableColumn("호출 시간", value: \.timestamp) { flow in captureTime(flow.timestamp) }
                    .width(min: 82, ideal: 108).customizationID("started")
                TableColumn("완료 시간", value: \.completionSortValue) { flow in captureTime(flow.completedTimestamp) }
                    .width(min: 82, ideal: 108).customizationID("completed")
                TableColumn("ms", value: \.durationMs) { flow in
                    Text(String(format: "%.0f", flow.durationMs)).monospacedDigit()
                }.width(min: 45, ideal: 58).customizationID("duration")
                TableColumn("작업") { flow in
                    Menu {
                        Button("응답 비교 기준으로 지정") {
                            comparisonBaseline = flow
                            model.status = "비교 기준 지정 · \(flow.method) \(flow.path)"
                        }
                        if let baseline = comparisonBaseline, baseline.id != flow.id {
                            Button("기준 응답과 비교…") {
                                comparison = ResponseComparison(baseline: baseline, current: flow)
                            }
                        }
                        if comparisonBaseline != nil {
                            Button("비교 기준 해제") { comparisonBaseline = nil }
                        }
                        Divider()
                        Button("cURL 복사") { model.copyCurl(flow) }.disabled(flow.curlArguments == nil)
                        Button("편집 후 재전송…") { requestDraft = RequestDraft(flow: flow) }.disabled(flow.curlArguments == nil)
                        Button("재시도…") { retryFlow = flow }.disabled(flow.curlArguments == nil || !model.replayAvailable)
                    } label: { Image(systemName: "ellipsis.circle").accessibilityLabel("호출 작업") }
                    .menuStyle(.borderlessButton)
                }.width(min: 45, ideal: 55).customizationID("actions")
            }.overlay {
                if model.filtered.isEmpty {
                    panelEmptyState(
                        "필터와 일치하는 호출이 없습니다",
                        icon: "line.3.horizontal.decrease.circle",
                        description: "검색어나 필터를 변경해 보세요."
                    ) {
                        Button("필터 초기화", action: resetFilters)
                    }
                }
            }
        }
    }

    private func httpURL(_ value: String) -> URL? {
        guard let url = URL(string: value.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = url.host, !host.isEmpty else { return nil }
        return url
    }

    private var simulatorTarget: URL? {
        model.activeHostsProfile?.testURL ?? httpURL(model.selectedFlow?.url ?? "")
    }

    private var simulatorDomains: Set<String> {
        var domains = model.configuredSimulatorDomains
        if let host = simulatorTarget?.host?.lowercased(), AppModel.parseCaptureDomains(host) == [host] {
            domains.insert(host)
        }
        return domains
    }

    private func enableSimulatorProxy() {
        let domains = simulatorDomains
        let target = simulatorTarget
        guard !domains.isEmpty else { return }
        enablingSimulatorProxy = true
        Task {
            defer { enablingSimulatorProxy = false }
            if let host = target?.host, !model.includeSimulatorHost(host) { return }
            guard await model.prepareProxyCapture() else { return }
            do { try await model.enableSimulatorProxy(for: domains) }
            catch { model.alert = error.localizedDescription }
        }
    }

    private func openSimulator() {
        let target = simulatorTarget
        openingSimulator = true
        Task {
            defer { openingSimulator = false }
            do {
                let capturesTarget = target.map {
                    SimulatorBrowser.canUseSystemProxy(for: $0, port: model.port)
                } ?? false
                let needsRoute = model.activeHostsProfile?.testURL != nil
                let url = needsRoute && !capturesTarget ? nil : target
                if capturesTarget, let host = url?.host {
                    guard model.includeSimulatorHost(host), await model.prepareProxyCapture() else { return }
                }
                let timestamp = Date().timeIntervalSince1970
                let device = try await SimulatorBrowser.open(url)
                guard let host = url?.host, capturesTarget else {
                    model.status = needsRoute && url == nil
                        ? "\(device) 열림 · Hosts 테스트 페이지를 열려면 시뮬레이터 프록시를 켜세요."
                        : "\(device) 시뮬레이터 열림"
                    return
                }
                model.status = "\(device) Safari · \(host) 요청 기다리는 중"
                if let flow = await model.waitForSimulatorFlow(host: host, since: timestamp) {
                    model.selectDomain(host.lowercased())
                    model.selection = flow.id
                    if flow.method == "TLS" {
                        model.status = "TLS 연결 감지 · \(host) · 시뮬레이터의 캡처 CA 신뢰를 확인하세요."
                    } else if flow.status == 0 {
                        model.status = "요청 캡처됨 · \(host) · 서버 연결 오류"
                    } else {
                        model.status = "요청 캡처됨 · \(host) · HTTP \(flow.status)"
                    }
                } else {
                    model.status = "캡처 미확인 · \(host) · Safari에서 새로고침하고 프록시 예외 설정을 확인하세요."
                }
            } catch {
                model.alert = error.localizedDescription
            }
        }
    }

    @ViewBuilder private var inspector: some View {
        if let flow = model.selectedFlow {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Label(flow.method, systemImage: "arrow.up.arrow.down").font(.headline)
                    Spacer()
                    Text(flow.status == 0 ? "연결 실패" : "HTTP \(flow.status)").font(.headline)
                }
                Text(flow.url).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                HStack {
                    Text("\(String(format: "%.1f", flow.durationMs)) ms")
                    Text("· \(flow.size) bytes")
                }.font(.caption).foregroundStyle(.secondary)
                Picker("상세", selection: $detailTab) {
                    Text("요청").tag("Request")
                    Text("응답").tag("Response")
                }.pickerStyle(.segmented)
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        if !flow.error.isEmpty { Label(flow.error, systemImage: "exclamationmark.triangle").foregroundStyle(.red) }
                        let isRequest = detailTab == "Request" && flow.method != "TLS"
                        let headers = isRequest ? flow.requestHeaders : flow.responseHeaders
                        HStack {
                            Text(flow.method == "TLS" ? "TLS 진단 데이터" : "본문").font(.headline)
                            Spacer()
                            Picker("본문 표시", selection: $prettyBody) {
                                Text("Raw").tag(false)
                                Text("Pretty").tag(true)
                            }.pickerStyle(.segmented).labelsHidden().frame(width: 132)
                        }
                        if isRequest ? flow.requestBodyTruncated : flow.responseBodyTruncated {
                            Label("본문은 64 KiB까지만 표시·내보냅니다.", systemImage: "scissors").font(.caption)
                        }
                        let unavailable = isRequest ? flow.requestBodyUnavailable : flow.responseBodyUnavailable
                        let body = isRequest ? flow.requestBody : flow.responseBody
                        if !body.isEmpty {
                            BodyCodeView(bodyText: body, headers: headers, pretty: prettyBody)
                                .id(detailTab + flow.id)
                        } else {
                            Text(bodyPlaceholder(flow, isRequest: isRequest, unavailable: unavailable))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Divider()
                        if !isRequest && (!flow.cacheEvidence.isEmpty || flow.cacheAge != nil) {
                            Text("CDN 캐시").font(.headline)
                            ForEach(Array(flow.cacheEvidence.enumerated()), id: \.offset) { _, evidence in
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(evidence.provider + " · " + evidence.status).font(.caption.weight(.semibold))
                                    Text(evidence.header + ": " + evidence.value)
                                        .font(.caption.monospaced()).textSelection(.enabled)
                                }
                            }
                            if let age = flow.cacheAge {
                                Text("Age: " + age).font(.caption.monospaced()).textSelection(.enabled)
                            }
                            Divider()
                        }
                        Text("헤더").font(.headline)
                        Text(headers.filter { $0.count == 2 }.map { "\($0[0]): \($0[1])" }.joined(separator: "\n"))
                            .font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }.id(flow.id)
            }.padding(16)
        } else {
            panelEmptyState(
                "호출 상세",
                icon: "sidebar.right",
                description: "목록에서 호출을 선택하면 요청·응답 헤더와 본문을 확인할 수 있습니다."
            ) {}
        }
    }
    private func bodyPlaceholder(_ flow: CapturedFlow, isRequest: Bool, unavailable: Bool) -> String {
        if flow.method == "TLS" { return "복호화된 HTTP 메시지를 수집하지 못했습니다." }
        if !isRequest && flow.status == 304 { return "HTTP 304 응답에는 본문이 없습니다. 브라우저가 캐시된 본문을 사용합니다." }
        if !isRequest && (flow.method == "HEAD" || [204, 205].contains(flow.status)) {
            return "이 HTTP 응답에는 본문이 없습니다."
        }
        if unavailable {
            return isRequest ? "요청 본문이 수집되지 않았습니다." : "응답 본문이 수집되지 않았습니다. 연결 오류나 스트리밍 여부를 확인하세요."
        }
        return isRequest ? "요청 본문이 없습니다. 서버가 보낸 데이터는 응답 탭에서 확인할 수 있습니다." : "응답 본문이 비어 있습니다."
    }

}

struct EngineSettings: View {
    @ObservedObject var model: AppModel
    @State private var connecting = false
    @State private var connectionMessage: String?

    @State private var upstreamCAError: String?
    @State private var assistantPrompt = AssistantClient.defaultPrompt

    var body: some View {
        Form {
            Section("실행 엔진") {
                HStack {
                    TextField("mitmdump 경로", text: $model.enginePath)
                    Button("선택…") {
                        let p = NSOpenPanel(); p.canChooseDirectories = false
                        if p.runModal() == .OK { model.enginePath = p.url?.path ?? "" }
                    }
                }
                TextField("Python 3 경로", text: $model.pythonPath)
                Stepper("프록시 포트: \(model.port)", value: $model.port, in: 1024...65535)
                Text("mitmproxy 12.3.0으로 검증했습니다. 사용자 명령을 실행할 때 Python 3가 필요합니다. 시스템 프록시와 hosts는 이 버전에서 자동 변경하지 않습니다.")
                    .font(.caption).foregroundStyle(.secondary)
            }.disabled(model.capturing)
            Section("업스트림 TLS") {
                LabeledContent("추가 CA 파일") {
                    Text(model.upstreamCAPath ?? "기본 공개 CA 사용")
                        .lineLimit(2)
                        .textSelection(.enabled)
                }
                HStack {
                    Button("PEM 파일 선택…") { chooseUpstreamCA() }
                    if model.upstreamCAPath != nil {
                        Button("제거") {
                            model.upstreamCAPath = nil
                            upstreamCAError = nil
                        }
                    }
                }.disabled(model.capturing)
                if let upstreamCAError {
                    Text(upstreamCAError).foregroundStyle(.red)
                }
                Text("mkcert 루트 CA 같은 PEM 인증서를 기본 공개 CA 목록에 추가합니다. 다음 캡처 시작부터 적용됩니다.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("MCP 연결") {
                Toggle("로컬 MCP 연결 허용", isOn: $model.mcpEnabled)
                Text(model.mcpStatus).font(.callout)
                Text("호출 검색·상세·출력과 화면 필터 변경을 제공합니다. Shell 실행·관리자 작업은 제공하지 않습니다.")
                    .font(.caption).foregroundStyle(.secondary)
                TextField("연결 프롬프트", text: $assistantPrompt, axis: .vertical)
                    .lineLimit(2...4)
                    .disabled(connecting)
                HStack {
                    assistantMenu(.claude, icon: "sparkle")
                    assistantMenu(.codex, icon: "chevron.left.forwardslash.chevron.right")
                }
                .disabled(connecting || !model.mcpEnabled || assistantPrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                if let connectionMessage { Text(connectionMessage).font(.callout) }
                Text("두 MCP 서버의 응답을 확인한 뒤 Desktop에는 프롬프트 초안을, CLI에는 시작 프롬프트를 전달합니다.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }.formStyle(.grouped).padding(12)
    }

    private func chooseUpstreamCA() {
        let panel = NSOpenPanel()
        panel.title = "업스트림 CA 파일 선택"
        panel.prompt = "CA 추가"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            do {
                try UpstreamCA.validate(url)
                model.upstreamCAPath = url.path
                upstreamCAError = nil
            } catch {
                upstreamCAError = error.localizedDescription
            }
        }
    }

    private func assistantMenu(_ client: AssistantClient, icon: String) -> some View {
        Menu {
            Button("Desktop 연결") { connect(AssistantConnectionIntent(client: client, destination: .desktop, prompt: assistantPrompt)) }
            Button(client == .claude ? "Claude Code 연결" : "Codex CLI 연결") {
                connect(AssistantConnectionIntent(client: client, destination: .cli, prompt: assistantPrompt))
            }
        } label: {
            Label(client.rawValue, systemImage: icon)
        }
    }

    private func connect(_ intent: AssistantConnectionIntent) {
        connecting = true
        connectionMessage = "연결 등록 중…"
        Task {
            defer { connecting = false }
            do { connectionMessage = try await intent.perform(using: model) }
            catch { connectionMessage = error.localizedDescription }
        }
    }
}

private struct BreakpointControls: View {
    let request: AppModel.PendingRequest
    @ObservedObject var model: AppModel
    @State private var editedBody: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label(request.phase == "response" ? "응답 일시정지" : "요청 일시정지", systemImage: "pause.circle")
                Text(request.url).lineLimit(1)
                Spacer()
                if let original = request.editableBody, editedBody == nil {
                    Button("본문 편집") { editedBody = original }
                }
                Button("중단") { model.decide(request, forward: false) }
                Button(editedBody == nil ? "계속" : "적용 후 계속") {
                    model.decide(request, forward: true, body: editedBody)
                }.buttonStyle(.borderedProminent)
            }
            if editedBody != nil {
                TextEditor(text: Binding(get: { editedBody ?? "" }, set: { editedBody = $0 }))
                    .font(.system(.body, design: .monospaced))
                    .frame(height: 96)
                    .accessibilityLabel("일시정지된 메시지 본문")
            }
        }.padding(12).background(.quaternary)
    }
}
