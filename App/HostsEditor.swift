import SwiftUI

struct HostsEditor: View {
    @ObservedObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var profiles: [HostsProfile] = []
    @State private var selected: UUID?
    @State private var feedback = ""
    @State private var hasError = false
    @State private var loaded = false
    @State private var applying = false
    @State private var hasSystemProfile = false
    private var store: URL { model.hostsProfilesURL }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L10n.text("Hosts Profiles")).font(.title2)
            Text(L10n.text("Use the switches to apply or remove a profile. Only one profile can be active. Ports apply only to the TrafficLab proxy."))
                .font(.callout).foregroundStyle(.secondary)
            HStack {
                Button(L10n.text("Import System Hosts")) { addFromSystem() }
                Button(L10n.text("Add Empty Profile")) {
                    let profile = HostsProfile(name: L10n.text("New Profile"), contents: "")
                    profiles.append(profile)
                    selected = profile.id
                }
            }.disabled(!loaded)
            HSplitView {
                List {
                    ForEach(profiles) { profile in
                        let editing = selected == profile.id
                        let active = model.activeHostsProfile?.id == profile.id
                        HStack(spacing: 8) {
                            Button {
                                selected = profile.id
                            } label: {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(profile.name).fontWeight(editing ? .semibold : .regular).lineLimit(1)
                                    if active {
                                        Label(L10n.text("Profile Active"), systemImage: "checkmark.circle")
                                            .font(.caption2).foregroundStyle(.secondary)
                                    }
                                }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(editing ? .isSelected : [])
                            Toggle(profile.name, isOn: Binding(
                                get: { active },
                                set: { enabled in
                                    if enabled { apply(profile) }
                                    else { removeSystemProfile() }
                                }
                            ))
                            .toggleStyle(.switch)
                            .tint(.green)
                            .labelsHidden()
                            .controlSize(.small)
                            .help(L10n.text("Apply or remove this Hosts profile"))
                        }
                        .padding(.horizontal, 7).padding(.vertical, 5)
                        .background(editing ? Color.primary.opacity(0.09) : .clear,
                                    in: RoundedRectangle(cornerRadius: 6))
                        .listRowInsets(EdgeInsets(top: 2, leading: 4, bottom: 2, trailing: 4))
                    }
                }.listStyle(.plain).frame(minWidth: 175, idealWidth: 200, maxWidth: 260)
                if let index = profiles.firstIndex(where: { $0.id == selected }) {
                    VStack {
                        TextField(L10n.text("Profile Name"), text: $profiles[index].name)
                        let hosts = profiles[index].routes.keys.sorted()
                        if !hosts.isEmpty {
                            Picker(L10n.text("Domain to Open in Browser"), selection: $profiles[index].testHost) {
                                Text(L10n.text("First Domain")).tag(nil as String?)
                                ForEach(hosts, id: \.self) { Text($0).tag(Optional($0)) }
                            }
                        }
                        TextEditor(text: $profiles[index].contents)
                            .font(.system(.body, design: .monospaced))
                            .accessibilityLabel(L10n.text("Hosts File Contents"))
                    }.padding(.leading, 8).frame(minWidth: 420)
                } else {
                    ContentUnavailableView(L10n.text("Select a Profile"), systemImage: "doc.text")
                        .frame(minWidth: 420)
                }
            }
            HStack {
                Text(feedback)
                    .font(.caption)
                    .foregroundStyle(hasError ? Color.red : .secondary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button(L10n.text("Close")) { dismiss() }
                if hasSystemProfile && model.activeHostsProfile == nil {
                    Button(L10n.text("Remove Remaining Hosts Entries")) { removeSystemProfile() }
                }
                let editingActive = selected != nil && selected == model.activeHostsProfile?.id
                Button(applying ? L10n.text("Applying…") : L10n.text(editingActive ? "Save and Apply" : "Save Profile")) {
                    saveSelected()
                }
                    .keyboardShortcut("s").disabled(!loaded || applying || selected == nil)
            }
        }.padding(20).frame(width: 760, height: 520).disabled(applying).interactiveDismissDisabled(applying)
            .task {
                while !Task.isCancelled {
                    if loaded && !applying { refreshSystemState() }
                    do { try await Task.sleep(for: .seconds(1)) }
                    catch { return }
                }
            }
            .onAppear {
                do {
                    if FileManager.default.fileExists(atPath: store.path) {
                        profiles = try JSONDecoder().decode([HostsProfile].self, from: Data(contentsOf: store))
                    }
                    selected = model.activeHostsProfile?.id ?? profiles.first?.id
                    loaded = true
                    refreshSystemState()
                } catch { hasError = true; feedback = L10n.text("Could not read profiles · {0}", error.localizedDescription) }
            }
    }

    private func addFromSystem() {
        do {
            let contents = try SystemHosts.unmanagedContents(String(contentsOf: SystemHosts.file, encoding: .utf8))
            let profile = HostsProfile(name: L10n.text("System Hosts Copy"), contents: contents)
            profiles.append(profile)
            selected = profile.id
        } catch { hasError = true; feedback = L10n.text("Could not read hosts · {0}", error.localizedDescription) }
    }

    private func refreshSystemState() {
        hasSystemProfile = SystemHosts.hasManagedBlock()
        guard let active = model.activeHostsProfile,
              let current = try? String(contentsOf: SystemHosts.file, encoding: .utf8),
              !SystemHosts.profileIsApplied(active.contents, in: current) else { return }
        model.applyHostsProfile(nil)
        hasError = true
        feedback = L10n.text("/etc/hosts changed outside TrafficLab. The profile is off.")
    }

    private func persistProfiles() throws {
        guard profiles.allSatisfy({ !$0.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else {
            throw NSError(domain: "TrafficLab.HostsProfiles", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: L10n.text("Enter a name for every profile.")])
        }
        try JSONEncoder().encode(profiles).write(to: store, options: .atomic)
    }

    private func saveSelected() {
        guard let profile = profiles.first(where: { $0.id == selected }) else { return }
        if model.activeHostsProfile?.id == profile.id {
            apply(profile)
        } else {
            do {
                try persistProfiles()
                hasError = false
                feedback = L10n.text("{0} · Profile saved", profile.name)
            } catch {
                hasError = true
                feedback = error.localizedDescription
            }
        }
    }

    private func apply(_ profile: HostsProfile) {
        guard !applying else { return }
        feedback = ""
        hasError = false
        applying = true
        Task {
            defer { applying = false }
            do {
                try persistProfiles()
                let result = try await SystemHosts.apply(profile: profile.contents)
                model.applyHostsProfile(profile)
                hasSystemProfile = SystemHosts.hasManagedBlock()
                feedback = switch result {
                case .updated: L10n.text("{0} · Applied and verified in /etc/hosts", profile.name)
                case .alreadyApplied: L10n.text("{0} · Matching entries already present in /etc/hosts", profile.name)
                }
            } catch {
                refreshSystemState()
                hasError = true
                feedback = error.localizedDescription
            }
        }
    }

    private func removeSystemProfile() {
        guard !applying else { return }
        feedback = ""
        hasError = false
        applying = true
        Task {
            defer { applying = false }
            do {
                try await SystemHosts.apply(profile: nil)
                hasSystemProfile = SystemHosts.hasManagedBlock()
                model.applyHostsProfile(nil)
                feedback = L10n.text("Removed the profile from the system hosts file.")
            } catch {
                refreshSystemState()
                hasError = true
                feedback = error.localizedDescription
            }
        }
    }
}
