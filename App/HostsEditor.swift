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
            Text(L10n.text("Save and Apply updates /etc/hosts. In ‘127.0.0.1:3000 app.example.test’, the port applies only to the TrafficLab proxy."))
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
                List(selection: $selected) {
                    ForEach(profiles) { profile in Text(profile.name).tag(profile.id) }
                }.frame(minWidth: 175, idealWidth: 200, maxWidth: 260)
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
                if hasSystemProfile || model.activeHostsProfile != nil {
                    Button(L10n.text("Unapply")) { removeSystemProfile() }.disabled(applying)
                }
                Button(applying ? L10n.text("Applying…") : L10n.text("Save and Apply")) { save() }
                    .keyboardShortcut("s").disabled(!loaded || applying || selected == nil)
            }
        }.padding(20).frame(width: 760, height: 520).disabled(applying).interactiveDismissDisabled(applying)
            .onChange(of: selected) { _, _ in feedback = ""; hasError = false }
            .onAppear {
                do {
                    if FileManager.default.fileExists(atPath: store.path) {
                        profiles = try JSONDecoder().decode([HostsProfile].self, from: Data(contentsOf: store))
                    }
                    selected = model.activeHostsProfile?.id ?? profiles.first?.id
                    hasSystemProfile = SystemHosts.hasManagedBlock()
                    loaded = true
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

    private func save() {
        feedback = ""
        hasError = false
        guard profiles.allSatisfy({ !$0.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else {
            hasError = true
            feedback = L10n.text("Enter a name for every profile.")
            return
        }
        guard let profile = profiles.first(where: { $0.id == selected }) else { return }
        applying = true
        Task {
            defer { applying = false }
            do {
                let data = try JSONEncoder().encode(profiles)
                let result = try await SystemHosts.apply(profile: profile.contents)
                hasSystemProfile = SystemHosts.hasManagedBlock()
                model.applyHostsProfile(profile)
                do {
                    try data.write(to: store, options: .atomic)
                    feedback = switch result {
                    case .updated: L10n.text("{0} · Applied and verified in /etc/hosts", profile.name)
                    case .alreadyApplied: L10n.text("{0} · Matching entries already present in /etc/hosts", profile.name)
                    }
                } catch {
                    hasError = true
                    feedback = L10n.text("Updated /etc/hosts, but could not save the profile. {0}", error.localizedDescription)
                }
            } catch {
                hasError = true
                feedback = error.localizedDescription
            }
        }
    }

    private func removeSystemProfile() {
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
                hasError = true
                feedback = error.localizedDescription
            }
        }
    }
}
