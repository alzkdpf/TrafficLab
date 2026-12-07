import SwiftUI

struct HostsEditor: View {
    @ObservedObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var profiles: [HostsProfile] = []
    @State private var selected: UUID?
    @State private var feedback = ""
    @State private var loaded = false
    @State private var applying = false
    @State private var hasSystemProfile = false
    private var store: URL { model.hostsProfilesURL }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Hosts 프로필").font(.title2)
            Text("저장 및 적용은 macOS의 /etc/hosts를 갱신합니다. 127.0.0.1:3000 app.example.test의 포트는 TrafficLab 프록시에만 적용됩니다.")
                .font(.callout).foregroundStyle(.secondary)
            HStack {
                Button("시스템 hosts에서 추가") { addFromSystem() }
                Button("빈 프로필 추가") {
                    let profile = HostsProfile(name: "새 프로필", contents: "")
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
                        TextField("프로필 이름", text: $profiles[index].name)
                        let hosts = profiles[index].routes.keys.sorted()
                        if !hosts.isEmpty {
                            Picker("브라우저에서 열 도메인", selection: $profiles[index].testHost) {
                                Text("첫 번째 도메인").tag(nil as String?)
                                ForEach(hosts, id: \.self) { Text($0).tag(Optional($0)) }
                            }
                        }
                        TextEditor(text: $profiles[index].contents)
                            .font(.system(.body, design: .monospaced))
                            .accessibilityLabel("Hosts 파일 내용")
                    }.padding(.leading, 8).frame(minWidth: 420)
                } else {
                    ContentUnavailableView("프로필 선택", systemImage: "doc.text")
                        .frame(minWidth: 420)
                }
            }
            HStack {
                Text(feedback).font(.caption)
                Spacer()
                Button("닫기") { dismiss() }
                if hasSystemProfile || model.activeHostsProfile != nil {
                    Button("적용 해제") { removeSystemProfile() }.disabled(applying)
                }
                Button(applying ? "적용 중…" : "저장 및 적용") { save() }
                    .keyboardShortcut("s").disabled(!loaded || applying || selected == nil)
            }
        }.padding(20).frame(width: 760, height: 520).disabled(applying).interactiveDismissDisabled(applying)
            .onAppear {
                do {
                    if FileManager.default.fileExists(atPath: store.path) {
                        profiles = try JSONDecoder().decode([HostsProfile].self, from: Data(contentsOf: store))
                    }
                    selected = model.activeHostsProfile?.id ?? profiles.first?.id
                    hasSystemProfile = SystemHosts.hasManagedBlock()
                    loaded = true
                } catch { feedback = "프로필 읽기 실패 · \(error.localizedDescription)" }
            }
    }

    private func addFromSystem() {
        do {
            let contents = try SystemHosts.unmanagedContents(String(contentsOf: SystemHosts.file, encoding: .utf8))
            let profile = HostsProfile(name: "시스템 hosts 복사본", contents: contents)
            profiles.append(profile)
            selected = profile.id
        } catch { feedback = "hosts 읽기 실패 · \(error.localizedDescription)" }
    }

    private func save() {
        guard profiles.allSatisfy({ !$0.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else {
            feedback = "모든 프로필에 이름을 입력하세요."
            return
        }
        guard let profile = profiles.first(where: { $0.id == selected }) else { return }
        applying = true
        Task {
            defer { applying = false }
            do {
                let data = try JSONEncoder().encode(profiles)
                try await SystemHosts.apply(profile: profile.contents)
                hasSystemProfile = SystemHosts.hasManagedBlock()
                model.applyHostsProfile(profile)
                do {
                    try data.write(to: store, options: .atomic)
                    feedback = "\(profile.name) · /etc/hosts 적용 완료"
                } catch {
                    feedback = "/etc/hosts는 적용됐지만 프로필을 저장하지 못했습니다. \(error.localizedDescription)"
                }
            } catch {
                feedback = error.localizedDescription
            }
        }
    }

    private func removeSystemProfile() {
        applying = true
        Task {
            defer { applying = false }
            do {
                try await SystemHosts.apply(profile: nil)
                hasSystemProfile = SystemHosts.hasManagedBlock()
                model.applyHostsProfile(nil)
                feedback = "시스템 hosts 적용을 해제했습니다."
            } catch {
                feedback = error.localizedDescription
            }
        }
    }
}
