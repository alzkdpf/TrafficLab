import AppKit
import SwiftUI

@main
struct TrafficLabApp: App {
    @StateObject private var model = AppModel()
    @StateObject private var updates = AppUpdates()
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        WindowGroup {
            MainView(model: model)
                .frame(minWidth: 1040, minHeight: 700)
                .onAppear { delegate.model = model }
                .task { await updates.checkOnLaunch() }
                .alert(L10n.text("TrafficLab Update"), isPresented: $updates.showInstallerPrompt) {
                    if updates.readyInstaller != nil { Button(L10n.text("Open DMG")) { updates.openInstaller() } }
                    Button(L10n.text("Close"), role: .cancel) {}
                } message: {
                    Text(updates.status)
                }
        }
        .defaultSize(width: 1440, height: 900)
        .commands {
            CommandGroup(after: .appInfo) {
                Button(L10n.text("Check for Updates…")) {
                    Task { await updates.check(showResult: true) }
                }
                .disabled(updates.busy)
            }
            CommandGroup(replacing: .printItem) {
                Button(L10n.text("Print Requests…")) { model.printFlows() }
                    .keyboardShortcut("p")
                    .disabled(model.filtered.isEmpty || model.searchingBodies)
            }
        }
        Settings { EngineSettings(updates: updates, model: model).frame(width: 640) }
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

private struct SidebarTextButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(isEnabled ? .primary : .tertiary)
            .background {
                if configuration.isPressed {
                    RoundedRectangle(cornerRadius: 5)
                        .fill(Color.accentColor.opacity(0.16))
                }
            }
            .contentShape(Rectangle())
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
    @State private var showResponseOverrides = false
    @State private var editingResponseOverride: ResponseOverride?
    @State private var prettyBody = true
    @State private var retryFlow: CapturedFlow?
    @State private var requestDraft: RequestDraft?
    @State private var comparisonBaseline: CapturedFlow?
    @State private var comparison: ResponseComparison?
    @State private var detailTab = "Response"
    @State private var showLogs = false
    @State private var collapsedDomainGroups: Set<String> = []
    @AppStorage("flowNewestAtBottom") private var newestAtBottom = true
    @AppStorage("flowFollowLatest") private var followLatest = false
    @State private var flowPages: [String: Int] = [:]
    private let flowPageSize = 250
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
                    Picker(L10n.text("Capture Mode"), selection: $model.localCapture) {
                        Text(L10n.text("HTTP Proxy")).tag(false)
                        Text(L10n.text("Direct Mac Capture")).tag(true)
                    }.disabled(model.capturing)
                    if model.localCapture {
                        TextField(L10n.text("Process Name or PID"), text: $model.captureProcesses)
                            .disabled(model.capturing)
                        Text(L10n.text("Separate with commas. Leave empty to capture all supported outbound traffic."))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    if !model.usesLocalCapture {
                        Text(L10n.text("Proxy 127.0.0.1:{0}", String(model.port)))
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
                            sidebarActionLabel(L10n.text("Open Capture Chrome"))
                        }.disabled(!model.replayAvailable && model.activeHostsProfile?.testURL == nil)
                        Text(L10n.text("Configure the system proxy to capture traffic from regular browser windows."))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Toggle(isOn: Binding(
                        get: { model.simulatorProxy != nil },
                        set: { enabled in
                            if enabled { enableSimulatorProxy() }
                            else { model.disableSimulatorProxy() }
                        }
                    )) {
                        sidebarActionLabel(L10n.text("Simulator Proxy"))
                    }
                    .toggleStyle(.switch)
                    .disabled(enablingSimulatorProxy || openingSimulator ||
                              (model.simulatorProxy == nil && simulatorDomains.isEmpty))
                    if enablingSimulatorProxy {
                        Text(L10n.text("Connecting Proxy…")).font(.caption).foregroundStyle(.secondary)
                    } else if let proxy = model.simulatorProxy {
                        Text(proxy.networkService + " · " + proxy.hosts.sorted().joined(separator: ", "))
                            .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    } else if simulatorDomains.isEmpty {
                        Text(L10n.text("Add an inspect domain or Hosts profile to enable this switch."))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Button { openSimulator() } label: {
                        sidebarActionLabel(openingSimulator ? L10n.text("Opening Simulator…") : L10n.text("Open iOS Simulator"))
                    }
                    .disabled(enablingSimulatorProxy || openingSimulator)
                    Text(L10n.text("Trust the capture CA on the client to inspect HTTPS bodies."))
                        .font(.caption).foregroundStyle(.secondary)
                    Button {
                        if let url = model.activeCA, let certificate = CaptureCertificateTrust(url: url) {
                            certificateToTrust = certificate
                        } else {
                            model.alert = L10n.text("Start capture and check whether the public CA file was generated.")
                        }
                    } label: {
                        sidebarActionLabel(installingCertificate ? L10n.text("Setting Up CA Trust…") : L10n.text("Set Up Capture CA Trust…"))
                    }.disabled(model.activeCA == nil || installingCertificate)
                    Button {
                        if let url = model.activeCA { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                    } label: {
                        sidebarActionLabel(L10n.text("Show CA File in Finder"))
                    }.disabled(model.activeCA == nil)
                    Divider()
                    Button { showHosts = true } label: { sidebarActionLabel(L10n.text("Hosts Profiles")) }
                    SettingsLink { sidebarActionLabel(L10n.text("Engine Settings")) }
                }
                .buttonStyle(SidebarTextButtonStyle())
                .controlSize(.regular)
                .padding(16)
                List {
                    Section(L10n.text("Captured Domains")) {
                        domainButton(L10n.text("All Requests"), host: "", count: model.scopedFlows.count)
                        ForEach(model.domainGroups, id: \.domain) { group in
                            if group.hosts.count == 1 && group.hosts.first?.host == group.domain {
                                domainButton(group.domain, host: group.domain, count: group.count, group: true)
                            } else {
                                DisclosureGroup(isExpanded: Binding(
                                    get: { !collapsedDomainGroups.contains(group.domain) },
                                    set: { expanded in
                                        if expanded { collapsedDomainGroups.remove(group.domain) }
                                        else { collapsedDomainGroups.insert(group.domain) }
                                    }
                                )) {
                                    ForEach(group.hosts, id: \.host) { entry in
                                        domainButton(entry.host, host: entry.host, count: entry.count)
                                    }
                                } label: {
                                    domainButton(group.domain, host: group.domain, count: group.count, group: true)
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
                            Label(L10n.text("Engine Log"), systemImage: "terminal").font(.headline)
                            Spacer()
                            Button(L10n.text("Clear Log")) { model.logs = "" }.buttonStyle(.borderless)
                        }
                        ScrollView([.vertical, .horizontal]) {
                            Text(model.logs.isEmpty ? L10n.text("Engine and project command output appears here.") : model.logs)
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
                    Text(L10n.text("{0} / {1} requests", model.filtered.count, model.scopedFlows.count)).font(.caption.monospacedDigit())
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
                Text(L10n.text("Trust the TrafficLab CA")).font(.title2.weight(.semibold))
                Text(L10n.text("Add the capture CA to your user keychain and trust it for SSL. This also affects other apps in your macOS account."))
                Text("SHA-256").font(.caption.weight(.semibold))
                Text(certificate.id).font(.caption.monospaced()).textSelection(.enabled)
                HStack {
                    Spacer()
                    Button(L10n.text("Cancel")) { certificateToTrust = nil }.keyboardShortcut(.cancelAction)
                    Button(L10n.text("Trust for SSL")) {
                        certificateToTrust = nil
                        installTrust(certificate)
                    }.buttonStyle(.borderedProminent)
                }
            }.padding(24).frame(width: 500)
        }
        .sheet(isPresented: $showHosts) { HostsEditor(model: model) }
        .confirmationDialog(L10n.text("Resend the saved request?"), isPresented: Binding(
            get: { retryFlow != nil }, set: { if !$0 { retryFlow = nil } }
        ), presenting: retryFlow) { flow in
            Button(L10n.text("Resend"), role: .destructive) { model.retry(flow) }
        } message: { flow in
            Text(L10n.text("{0} {1}\nThis may change server state. Redacted headers are left out.", flow.method, flow.url))
        }
        .alert("TrafficLab", isPresented: Binding(get: { model.alert != nil }, set: { if !$0 { model.alert = nil } })) {
            Button(L10n.text("OK"), role: .cancel) { model.alert = nil }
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
                    model.status = L10n.text("SSL trust verified. Quit and reopen Capture Chrome.")
                case .failure(let error):
                    model.alert = L10n.text("Could not verify CA trust. ") + error.localizedDescription
                }
            }
        }
    }

    private func domainButton(_ title: String, host: String, count: Int, group: Bool = false) -> some View {
        let selected = model.selectedDomain == host && model.selectsDomainGroup == group
        return Button {
            model.selectDomain(host, includeSubdomains: group)
        } label: {
            HStack {
                Text(title).lineLimit(1)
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
                Text(model.selectedDomain.isEmpty ? L10n.text("General Capture") : model.selectedDomain)
                    .font(.title2.weight(.semibold)).lineLimit(1)
                Text(model.usesLocalCapture ? L10n.text("Direct Mac Capture") : L10n.text("HTTP Proxy · 127.0.0.1:") + String(model.port))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            CaptureDomainFilter(domains: $model.captureDomains, capturing: model.capturing)
            Button { showLocalRules = true } label: {
                Label(L10n.text("Traffic Rules"), systemImage: "slider.horizontal.3")
            }
            Button { requestDraft = RequestDraft() } label: {
                Label(L10n.text("New Request"), systemImage: "square.and.pencil")
            }.disabled(model.usesLocalCapture)
            Button { model.capturing ? model.stopCapture() : model.startCapture() } label: {
                Label(model.capturing ? L10n.text("Stop Capture") : L10n.text("Start Capture"), systemImage: model.capturing ? "stop.circle" : "record.circle")
            }.buttonStyle(.borderedProminent)
            Toggle(isOn: $showLogs) { Label(L10n.text("Engine Log"), systemImage: "terminal").labelStyle(.iconOnly) }.toggleStyle(.button)
                .help(L10n.text("Show or Hide Engine Log")).accessibilityLabel(L10n.text("Show or Hide Engine Log"))
        }.padding(20)
    }

    private var filterBar: some View {
        VStack(alignment: .leading, spacing: 8) {
        HStack(spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
                TextField(L10n.text("Search URL, host, status, or response body"), text: $model.query)
                    .textFieldStyle(.plain).focused($searchFocused).accessibilityLabel(L10n.text("Search Requests"))
                if !model.query.isEmpty {
                    Button { model.query = ""; searchFocused = true } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).accessibilityLabel(L10n.text("Clear Search"))
                }
            }.padding(8).background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
            Button(L10n.text("Search Requests")) { searchFocused = true }.keyboardShortcut("f").hidden()
                .frame(width: 0, height: 0).accessibilityHidden(true)
            Menu {
                Button(L10n.text("All Types")) { model.selectedTypes.removeAll() }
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
                Label(model.selectedTypes.isEmpty ? L10n.text("Type") : model.selectedTypes.sorted().joined(separator: ", "),
                      systemImage: "doc")
                    .lineLimit(1)
            }
            .help(L10n.text("Filter by response Content-Type or URL extension"))
            .disabled(model.availableTypes.isEmpty)
            Picker(L10n.text("Status"), selection: $model.statusFilter) {
                ForEach(AppModel.statusGroups, id: \.self) { group in
                    Text(group == "All" ? L10n.text("All") : group == "Errors" ? L10n.text("All Errors") : group).tag(group)
                }
                if !model.observedStatusCodes.isEmpty {
                    Divider()
                    ForEach(model.observedStatusCodes, id: \.self) { code in
                        Text(code == 0 ? L10n.text("Connection Failed") : String(code)).tag(String(code))
                    }
                }
            }.frame(width: 125)
            Menu {
                Button(L10n.text("Export JSON…")) { model.export("json") }
                Button(L10n.text("Export HAR…")) { model.export("har") }
                Button(L10n.text("Export CSV…")) { model.export("csv") }
                Divider()
                Button(L10n.text("Print Requests or Save as PDF…")) { model.printFlows() }
            } label: { Label(L10n.text("Export"), systemImage: "square.and.arrow.up") }
                .disabled(model.filtered.isEmpty || model.searchingBodies)
            Button(L10n.text("Clear")) { model.clearCaptureHistory(); model.selectDomain(""); comparisonBaseline = nil; flowPages.removeAll() }.disabled(model.flows.isEmpty)
        }
            HStack(spacing: 8) {
                ScrollView(.horizontal) {
                    HStack(spacing: 6) {
                        methodBadge(L10n.text("All"), selected: model.selectedMethods.isEmpty) { model.selectedMethods.removeAll() }
                        ForEach(Set(["GET", "POST", "PUT", "PATCH", "DELETE", "OPTIONS", "HEAD"] + model.flows.map(\.method)).sorted(), id: \.self) { method in
                            methodBadge(method, selected: model.selectedMethods.contains(method)) {
                                if !model.selectedMethods.insert(method).inserted { model.selectedMethods.remove(method) }
                            }
                        }
                    }
                }.scrollIndicators(.hidden).accessibilityLabel(L10n.text("HTTP Method Filter"))
                Button {
                    newestAtBottom.toggle()
                    columnSort.removeAll()
                } label: {
                    Label(newestAtBottom ? L10n.text("Newest at Bottom") : L10n.text("Newest at Top"),
                          systemImage: newestAtBottom ? "arrow.down" : "arrow.up")
                }
                .help(L10n.text("Switch where new requests appear and restore capture order."))
                Toggle(isOn: $followLatest) {
                    Label(L10n.text("Auto-scroll"), systemImage: "arrow.up.and.down.text.horizontal")
                }
                .toggleStyle(.button)
                .disabled(!columnSort.isEmpty)
                .help(columnSort.isEmpty
                      ? L10n.text("Follow the newest request as it arrives.")
                      : L10n.text("Switch the newest-request position to restore capture order and use auto-scroll."))
            }
            HStack(spacing: 8) {
                let count = model.overriddenCount
                Toggle(isOn: Binding(
                    get: { model.showsOverriddenCalls },
                    set: { enabled in
                        model.setOverrideScope(enabled)
                    }
                )) {
                    Label(L10n.text("Overridden Only · {0}", count), systemImage: "line.3.horizontal.decrease.circle")
                }.toggleStyle(.button)
                Button { showResponseOverrides.toggle() } label: {
                    Label(L10n.text("Response Overrides · {0}", model.responseOverrides.count),
                          systemImage: "arrow.triangle.branch")
                }
                .popover(isPresented: $showResponseOverrides, arrowEdge: .bottom) { responseOverrideRules }
                if let rule = model.responseOverrides.first(where: { $0.id == model.responseOverrideFilter }) {
                    Button { model.responseOverrideFilter = nil } label: {
                        Label(rule.name, systemImage: "xmark.circle.fill").lineLimit(1)
                    }
                    .help(L10n.text("Clear Rule Filter"))
                }
                Spacer(minLength: 0)
                if model.showsOverriddenCalls || !model.selectedMethods.isEmpty || !model.selectedTypes.isEmpty
                    || model.statusFilter != "All" || !model.query.isEmpty {
                    Button(L10n.text("Reset Filters"), action: resetFilters).buttonStyle(.link).font(.caption)
                }
            }
        }.padding(.horizontal, 16).padding(.vertical, 12)
    }

    private func resetFilters() {
        model.query = ""
        model.selectedMethods.removeAll()
        model.selectedTypes.removeAll()
        model.statusFilter = "All"
        model.showsOverriddenCalls = false
        model.responseOverrideFilter = nil
    }

    private func methodBadge(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: selected ? "checkmark.circle.fill" : "circle")
                .font(.caption.monospaced()).padding(.horizontal, 8).padding(.vertical, 4)
                .background(selected ? Color.accentColor.opacity(0.18) : Color.secondary.opacity(0.10), in: Capsule())
        }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func showOverriddenCalls(rule: UUID? = nil) {
        model.setOverrideScope(true, rule: rule)
        showResponseOverrides = false
    }

    private var responseOverrideRules: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L10n.text("Response Overrides")).font(.headline)
            if model.responseOverrides.isEmpty {
                Text(L10n.text("Create a rule from a request’s Actions menu."))
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(model.responseOverrides) { rule in
                            HStack {
                                Toggle(rule.name, isOn: Binding(
                                    get: { rule.enabled },
                                    set: { enabled in
                                        var edited = rule
                                        edited.enabled = enabled
                                        do { try saveResponseOverrideFromMenu(edited) }
                                        catch { model.alert = error.localizedDescription }
                                    }
                                ))
                                .lineLimit(1)
                                Spacer()
                                Menu {
                                    responseChoiceMenu(rule)
                                    Button(L10n.text("View Matching Requests")) { showOverriddenCalls(rule: rule.id) }
                                    Button(L10n.text("Edit…")) {
                                        showResponseOverrides = false
                                        editingResponseOverride = rule
                                    }
                                    Button(L10n.text("Delete"), role: .destructive) {
                                        do { try model.deleteResponseOverride(rule.id) }
                                        catch { model.alert = error.localizedDescription }
                                    }
                                } label: {
                                    Image(systemName: "ellipsis.circle").accessibilityLabel(L10n.text("Rule Actions"))
                                }.menuStyle(.borderlessButton).fixedSize()
                            }
                        }
                    }
                }.frame(maxHeight: 240)
            }
            Text(L10n.text("Rules made from captured requests keep the original scheme, host, and port. The earliest saved matching rule wins."))
                .font(.caption).foregroundStyle(.secondary)
        }.padding(16).frame(width: 330, alignment: .leading)
    }

    private func sidebarActionLabel(_ title: String) -> some View {
        Text(title)
            .lineLimit(1)
            .frame(maxWidth: .infinity, minHeight: 24, alignment: .leading)
            .padding(.horizontal, 6)
    }

    private func panelEmptyState(
        _ title: String,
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
                model.showsOverriddenCalls ? L10n.text("No Overridden Requests to Show") : L10n.text("No Requests Captured"),
                icon: "network",
                description: model.showsOverriddenCalls
                    ? L10n.text("Start capture and send a request that matches a rule.")
                    : model.usesLocalCapture
                    ? L10n.text("Start capture and open a new connection from the target Mac app.")
                    : L10n.text("Start capture, then set the client’s HTTP and HTTPS proxy to 127.0.0.1:{0}.", model.port)
            ) {}
        } else {
            let visibleRows = model.filtered
            let sorted = model.orderedFlows(using: columnSort)
            let lastPage = max(0, (visibleRows.count - 1) / flowPageSize)
            let pageKey = model.showsOverriddenCalls ? (model.responseOverrideFilter?.uuidString ?? "overridden") : "all"
            let following = followLatest && columnSort.isEmpty
            let page = following ? (newestAtBottom ? lastPage : 0) :
                min(lastPage, max(0, flowPages[pageKey] ?? (newestAtBottom && columnSort.isEmpty ? lastPage : 0)))
            let start = page * flowPageSize
            let end = min(start + flowPageSize, sorted.count)
            let orderedRows = newestAtBottom || !columnSort.isEmpty
                ? Array(sorted[start..<end])
                : Array(sorted[(sorted.count - end)..<(sorted.count - start)].reversed())
            let followTarget = (following ? visibleRows.last : nil).map {
                FlowTableFollow.Target(flowID: $0.id, rowCount: orderedRows.count, newestAtBottom: newestAtBottom)
            }
            VStack(spacing: 0) {
                Table(orderedRows,
                      selection: $model.selection, sortOrder: $columnSort, columnCustomization: $tableColumns) {
                    TableColumn(L10n.text("Method"), value: \.method) { flow in
                        Text(flow.method).font(.system(.caption, design: .monospaced).weight(.medium))
                    }.width(min: 56, ideal: 68).customizationID("method")
                    TableColumn(L10n.text("Request Path"), value: \.url) { flow in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(flow.path).font(.system(.body, design: .monospaced)).lineLimit(1).truncationMode(.middle)
                            HStack(spacing: 6) {
                                Text(flow.host).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                if flow.responseOverrideID != nil {
                                    Label(L10n.text("Overridden"), systemImage: "arrow.triangle.branch")
                                        .font(.caption2.weight(.medium))
                                        .padding(.horizontal, 5).padding(.vertical, 2)
                                        .background(.quaternary, in: Capsule())
                                        .fixedSize()
                                }
                            }
                        }.padding(.vertical, 3)
                    }.width(min: 150, ideal: 370).customizationID("url")
                    TableColumn(L10n.text("Type"), value: \.resourceType) { flow in
                        Text(flow.resourceType).font(.caption.monospaced())
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(.quaternary, in: Capsule())
                    }.width(min: 50, ideal: 65).customizationID("type")
                    TableColumn(L10n.text("Status"), value: \.status) { flow in
                        Text(flow.status == 0 ? "ERR" : String(flow.status))
                            .foregroundStyle(flow.status == 0 || flow.status >= 400 ? .red : .primary)
                    }.width(min: 48, ideal: 60).customizationID("status")
                    TableColumn(L10n.text("CDN Cache"), value: \.cacheSummary) { flow in
                        Text(flow.cacheSummary.isEmpty ? "—" : flow.cacheSummary)
                            .font(.caption).lineLimit(1)
                            .help(flow.cacheSummary.isEmpty ? L10n.text("The response has no CDN cache status header.") : flow.cacheSummary)
                    }.width(min: 74, ideal: 130).customizationID("cdnCache")
                    TableColumn(L10n.text("Started"), value: \.timestamp) { flow in captureTime(flow.timestamp) }
                        .width(min: 82, ideal: 108).customizationID("started")
                    TableColumn(L10n.text("Completed"), value: \.completionSortValue) { flow in captureTime(flow.completedTimestamp) }
                        .width(min: 82, ideal: 108).customizationID("completed")
                    TableColumn("ms", value: \.durationMs) { flow in
                        Text(String(format: "%.0f", flow.durationMs)).monospacedDigit()
                    }.width(min: 45, ideal: 58).customizationID("duration")
                    TableColumn(L10n.text("Actions")) { flow in
                        Menu {
                            flowActions(flow)
                        } label: { Image(systemName: "ellipsis.circle").accessibilityLabel(L10n.text("Request Actions")) }
                        .menuStyle(.borderlessButton)
                    }.width(min: 45, ideal: 55).customizationID("actions")
                }
                .contextMenu(forSelectionType: String.self) { ids in
                    if ids.count == 1, let id = ids.first, let flow = orderedRows.first(where: { $0.id == id }) {
                        flowActions(flow)
                    }
                }
                .background {
                    FlowTableFollow(
                        target: followTarget,
                        overriddenRows: Set(orderedRows.indices.filter { orderedRows[$0].responseOverrideID != nil }),
                        rowCount: orderedRows.count
                    )
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
                .overlay {
                    if model.searchingBodies && visibleRows.isEmpty {
                        ProgressView(L10n.text("Searching response bodies…"))
                    } else if visibleRows.isEmpty {
                        panelEmptyState(
                            model.showsOverriddenCalls ? L10n.text("No Overridden Requests to Show") : L10n.text("No Matching Requests"),
                            icon: "line.3.horizontal.decrease.circle",
                            description: model.showsOverriddenCalls
                                ? L10n.text("Send a new request that matches a rule or change the search.")
                                : L10n.text("Try changing the search or filters.")
                        ) {
                            Button(L10n.text("Reset Filters"), action: resetFilters)
                        }
                    }
                }
                if lastPage > 0 {
                    HStack {
                        Button { flowPages[pageKey] = page - 1 } label: { Image(systemName: "chevron.left") }
                            .accessibilityLabel(L10n.text("Previous Page")).disabled(page == 0 || following)
                        Text(L10n.text("Page {0} of {1}", page + 1, lastPage + 1)).monospacedDigit()
                        Button { flowPages[pageKey] = page + 1 } label: { Image(systemName: "chevron.right") }
                            .accessibilityLabel(L10n.text("Next Page")).disabled(page == lastPage || following)
                    }
                    .padding(6)
                }
                if model.searchingBodies && !visibleRows.isEmpty {
                    ProgressView(L10n.text("Searching response bodies…")).controlSize(.small).padding(6)
                }
            }
        }
    }

    @ViewBuilder private func responseChoiceMenu(_ rule: ResponseOverride) -> some View {
        if let choices = rule.alternatives, !choices.isEmpty {
            Picker(L10n.text("Selected Response"), selection: Binding(
                get: { rule.selectedResponseID },
                set: { id in
                    var edited = rule
                    edited.selectedResponseID = id
                    do { try saveResponseOverrideFromMenu(edited) }
                    catch { model.alert = error.localizedDescription }
                }
            )) {
                let title = L10n.text("Default Response")
                Text(rule.primaryResponseDisabled == true ? L10n.text("{0} · Disabled", title) : title).tag(nil as UUID?)
                ForEach(choices) { choice in
                    Text(choice.enabled ? choice.name : L10n.text("{0} · Disabled", choice.name)).tag(Optional(choice.id))
                }
            }
        }
    }

    @ViewBuilder private func flowActions(_ flow: CapturedFlow) -> some View {
        if let id = flow.responseOverrideID,
           let rule = model.responseOverrides.first(where: { $0.id == id }) {
            Button(L10n.text("Edit Response Override…")) { editingResponseOverride = rule }
            responseChoiceMenu(rule)
            Button(rule.enabled ? L10n.text("Disable Response Override") : L10n.text("Enable Response Override")) {
                var edited = rule
                edited.enabled.toggle()
                do { try saveResponseOverrideFromMenu(edited) }
                catch { model.alert = error.localizedDescription }
            }
            Button(L10n.text("Show Requests from This Rule")) { showOverriddenCalls(rule: id) }
        } else {
            Button(L10n.text("Create Response Override…")) {
                if let detail = model.capturedFlow(flow.id) { openResponseOverride(for: detail) }
            }
        }
        Button(L10n.text("Set as Comparison Baseline")) {
            comparisonBaseline = model.capturedFlow(flow.id)
            model.status = L10n.text("Baseline set · {0} {1}", flow.method, flow.path)
        }
        if let baseline = comparisonBaseline, baseline.id != flow.id {
            Button(L10n.text("Compare with Baseline…")) {
                if let detail = model.capturedFlow(flow.id) {
                    comparison = ResponseComparison(baseline: baseline, current: detail)
                }
            }
        }
        if comparisonBaseline != nil {
            Button(L10n.text("Clear Baseline")) { comparisonBaseline = nil }
        }
        Divider()
        let canReplay = flow.storedCanReplay ?? (flow.curlArguments != nil)
        Button(L10n.text("Copy as cURL")) {
            if let detail = model.capturedFlow(flow.id) { model.copyCurl(detail) }
        }.disabled(!canReplay)
        Button(L10n.text("Edit and Resend…")) {
            if let detail = model.capturedFlow(flow.id) { requestDraft = RequestDraft(flow: detail) }
        }.disabled(!canReplay)
        Button(L10n.text("Retry…")) { retryFlow = model.capturedFlow(flow.id) }
            .disabled(!canReplay || !model.replayAvailable)
    }

    private func saveResponseOverrideFromMenu(_ rule: ResponseOverride) throws {
        let previous = model.responseOverrides.first { $0.id == rule.id }
        try model.saveDesktopResponseOverride(rule)
        guard let origin = rule.capturedOrigin, rule.enabled, rule.selectedResponse.enabled,
              previous?.enabled != true || previous?.selectedResponse.enabled != true || !model.replayAvailable else { return }

        Task {
            guard await model.prepareProxyCapture() else { return }
            model.status = L10n.text("Response override ready · Reload the request in Capture Chrome.")
            guard origin.scheme == "https",
                  let url = model.activeCA, let certificate = CaptureCertificateTrust(url: url) else { return }
            let trusted = await Task.detached { certificate.isTrustedForSSL() }.value
            guard !trusted, model.activeCA == url, model.replayAvailable,
                  model.responseOverrides.contains(where: {
                      $0.id == rule.id && $0.enabled && $0.selectedResponse.enabled
                  }) else { return }
            model.status = L10n.text("Response override saved · Trust the capture CA to inspect HTTPS.")
            certificateToTrust = certificate
        }
    }

    private func openResponseOverride(for flow: CapturedFlow) {
        guard !model.usesLocalCapture else {
            model.alert = L10n.text("Switch to HTTP Proxy capture to create a response override.")
            return
        }
        guard let draft = ResponseOverride(flow: flow, bindToOrigin: true) else {
            model.alert = L10n.text("Select a captured HTTP request with a supported method to create a response override.")
            return
        }
        editingResponseOverride = draft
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
                        ? L10n.text("Opened {0} · Turn on Simulator Proxy to open the Hosts test page.", device)
                        : L10n.text("Opened the {0} Simulator.", device)
                    return
                }
                model.status = L10n.text("{0} Safari · Waiting for a request to {1}", device, host)
                if let flow = await model.waitForSimulatorFlow(host: host, since: timestamp) {
                    model.selectDomain(host.lowercased())
                    model.selection = flow.id
                    if flow.method == "TLS" {
                        model.status = L10n.text("TLS detected · {0} · Check capture CA trust in the Simulator.", host)
                    } else if flow.status == 0 {
                        model.status = L10n.text("Request captured · {0} · Server connection failed", host)
                    } else {
                        model.status = L10n.text("Request captured · {0} · HTTP {1}", host, flow.status)
                    }
                } else {
                    model.status = L10n.text("No capture confirmed · {0} · Reload in Safari and check proxy exceptions.", host)
                }
            } catch {
                model.alert = error.localizedDescription
            }
        }
    }

    @ViewBuilder private var inspector: some View {
        if let rule = editingResponseOverride {
            ResponseOverrideEditor(model: model, close: { editingResponseOverride = nil },
                                   save: saveResponseOverrideFromMenu, rule: rule)
                .id(rule.id)
        } else if let flow = model.selectedFlow {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Label(flow.method, systemImage: "arrow.up.arrow.down").font(.headline)
                    Spacer()
                    if flow.responseOverrideID != nil {
                        Text(L10n.text("Overridden Response")).font(.caption).foregroundStyle(.secondary)
                    }
                    Text(flow.status == 0 ? L10n.text("Connection Failed") : "HTTP \(flow.status)").font(.headline)
                }
                Text(flow.url).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                HStack {
                    Text("\(String(format: "%.1f", flow.durationMs)) ms")
                    Text("· \(flow.size) bytes")
                }.font(.caption).foregroundStyle(.secondary)
                Picker(L10n.text("Details"), selection: $detailTab) {
                    Text(L10n.text("Request")).tag("Request")
                    Text(L10n.text("Response")).tag("Response")
                }.pickerStyle(.segmented)
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        if !flow.error.isEmpty { Label(flow.error, systemImage: "exclamationmark.triangle").foregroundStyle(.red) }
                        let isRequest = detailTab == "Request" && flow.method != "TLS"
                        let headers = isRequest ? flow.requestHeaders : flow.responseHeaders
                        HStack {
                            Text(flow.method == "TLS" ? L10n.text("TLS Diagnostics") : L10n.text("Body")).font(.headline)
                            Spacer()
                            Picker(L10n.text("Body View"), selection: $prettyBody) {
                                Text("Raw").tag(false)
                                Text("Pretty").tag(true)
                            }.pickerStyle(.segmented).labelsHidden().frame(width: 132)
                        }
                        if isRequest ? flow.requestBodyTruncated : flow.responseBodyTruncated {
                            Label(L10n.text("Display and export are limited to the first 64 KiB of the body."), systemImage: "scissors").font(.caption)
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
                            Text(L10n.text("CDN Cache")).font(.headline)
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
                        Text(L10n.text("Headers")).font(.headline)
                        Text(headers.filter { $0.count == 2 }.map { "\($0[0]): \($0[1])" }.joined(separator: "\n"))
                            .font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }.id(flow.id)
            }.padding(16)
        } else {
            panelEmptyState(
                L10n.text("Request Details"),
                icon: "sidebar.right",
                description: L10n.text("Select a request to inspect its headers and body.")
            ) {}
        }
    }
    private func bodyPlaceholder(_ flow: CapturedFlow, isRequest: Bool, unavailable: Bool) -> String {
        if flow.method == "TLS" { return L10n.text("No decrypted HTTP message was captured.") }
        if !isRequest && flow.status == 304 { return L10n.text("HTTP 304 has no response body. The browser uses its cached copy.") }
        if !isRequest && (flow.method == "HEAD" || [204, 205].contains(flow.status)) {
            return L10n.text("This HTTP response has no body.")
        }
        if unavailable {
            return isRequest ? L10n.text("The request body was not captured.") : L10n.text("The response body was not captured. Check for connection errors or streaming.")
        }
        return isRequest ? L10n.text("This request has no body. View data from the server in the Response tab.") : L10n.text("The response body is empty.")
    }

}

struct EngineSettings: View {
    @ObservedObject var updates: AppUpdates
    @ObservedObject var model: AppModel
    @State private var connecting = false
    @State private var connectionMessage: String?

    @State private var upstreamCAError: String?
    @State private var assistantPrompt = AssistantClient.defaultPrompt

    var body: some View {
        Form {
            Section(L10n.text("App Updates")) {
                Button(L10n.text("Check for Updates…")) { Task { await updates.check() } }
                    .disabled(updates.busy)
                if updates.readyInstaller != nil {
                    Button(L10n.text("Open Downloaded DMG")) { updates.openInstaller() }
                }
                if !updates.status.isEmpty { Text(updates.status).font(.callout) }
            }
            Section(L10n.text("Capture Engine")) {
                HStack {
                    TextField(L10n.text("mitmdump Path"), text: $model.enginePath)
                    Button(L10n.text("Choose…")) {
                        let p = NSOpenPanel(); p.canChooseDirectories = false
                        if p.runModal() == .OK { model.enginePath = p.url?.path ?? "" }
                    }
                }
                TextField(L10n.text("Python 3 Path"), text: $model.pythonPath)
                Stepper(L10n.text("Proxy Port: {0}", model.port), value: $model.port, in: 1024...65535)
                Text(L10n.text("Verified with mitmproxy 12.3.0. Python 3 is needed for custom commands."))
                    .font(.caption).foregroundStyle(.secondary)
            }.disabled(model.capturing)
            Section(L10n.text("Upstream TLS")) {
                LabeledContent(L10n.text("Additional CA File")) {
                    Text(model.upstreamCAPath ?? L10n.text("Use Default Public CAs"))
                        .lineLimit(2)
                        .textSelection(.enabled)
                }
                HStack {
                    Button(L10n.text("Choose PEM File…")) { chooseUpstreamCA() }
                    if model.upstreamCAPath != nil {
                        Button(L10n.text("Remove")) {
                            model.upstreamCAPath = nil
                            upstreamCAError = nil
                        }
                    }
                }.disabled(model.capturing)
                if let upstreamCAError {
                    Text(upstreamCAError).foregroundStyle(.red)
                }
                Text(L10n.text("Adds a PEM certificate, such as a local mkcert root CA, to the default public CAs. Takes effect on the next capture."))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section(L10n.text("MCP Connection")) {
                Toggle(L10n.text("Allow Local MCP Connections"), isOn: $model.mcpEnabled)
                Text(model.mcpStatus).font(.callout)
                Text(L10n.text("Search, inspect and export requests, change view filters, and manage local response overrides."))
                    .font(.caption).foregroundStyle(.secondary)
                TextField(L10n.text("Connection Prompt"), text: $assistantPrompt, axis: .vertical)
                    .lineLimit(2...4)
                    .disabled(connecting)
                HStack {
                    assistantMenu(.claude, icon: "sparkle")
                    assistantMenu(.codex, icon: "chevron.left.forwardslash.chevron.right")
                }
                .disabled(connecting || !model.mcpEnabled || assistantPrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                if let connectionMessage { Text(connectionMessage).font(.callout) }
                Text(L10n.text("TrafficLab verifies both MCP servers before handing off the prompt. Claude Desktop reopens when it needs to load new MCP settings."))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }.formStyle(.grouped).padding(12)
    }

    private func chooseUpstreamCA() {
        let panel = NSOpenPanel()
        panel.title = L10n.text("Choose Upstream CA File")
        panel.prompt = L10n.text("Add CA")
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
            Button(L10n.text("Connect Desktop")) { connect(AssistantConnectionIntent(client: client, destination: .desktop, prompt: assistantPrompt)) }
            Button(client == .claude ? L10n.text("Connect Claude Code") : L10n.text("Connect Codex CLI")) {
                connect(AssistantConnectionIntent(client: client, destination: .cli, prompt: assistantPrompt))
            }
        } label: {
            Label(client.rawValue, systemImage: icon)
        }
    }

    private func connect(_ intent: AssistantConnectionIntent) {
        connecting = true
        connectionMessage = L10n.text("Registering MCP connection…")
        Task {
            defer { connecting = false }
            do { connectionMessage = try await intent.perform(using: model) { connectionMessage = $0 } }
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
                Label(request.phase == "response" ? L10n.text("Pause Response") : L10n.text("Pause Request"), systemImage: "pause.circle")
                Text(request.url).lineLimit(1)
                Spacer()
                if let original = request.editableBody, editedBody == nil {
                    Button(L10n.text("Edit Body")) { editedBody = original }
                }
                Button(L10n.text("Abort")) { model.decide(request, forward: false) }
                Button(editedBody == nil ? L10n.text("Continue") : L10n.text("Apply and Continue")) {
                    model.decide(request, forward: true, body: editedBody)
                }.buttonStyle(.borderedProminent)
            }
            if editedBody != nil {
                TextEditor(text: Binding(get: { editedBody ?? "" }, set: { editedBody = $0 }))
                    .font(.system(.body, design: .monospaced))
                    .frame(height: 96)
                    .accessibilityLabel(L10n.text("Paused Message Body"))
            }
        }.padding(12).background(.quaternary)
    }
}
