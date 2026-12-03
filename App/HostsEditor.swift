import SwiftUI

private struct HostsProfile: Codable, Identifiable {
    var id = UUID()
    var name: String
    var contents: String
}

struct HostsEditor: View {
    let directory: URL
    @Environment(\.dismiss) private var dismiss
    @State private var profiles: [HostsProfile] = []
    @State private var selected: UUID?
    @State private var feedback = ""
    @State private var loaded = false
    private var store: URL { directory.appendingPathComponent("hosts-profiles.json") }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Hosts 프로필").font(.title2)
            Text("현재 /etc/hosts를 복제해 프로필별로 편집하고 저장할 수 있습니다.")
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
                Button("프로필 저장") { save() }.keyboardShortcut("s").disabled(!loaded)
            }
        }.padding(20).frame(width: 760, height: 520)
            .onAppear {
                do {
                    if FileManager.default.fileExists(atPath: store.path) {
                        profiles = try JSONDecoder().decode([HostsProfile].self, from: Data(contentsOf: store))
                    }
                    selected = profiles.first?.id
                    loaded = true
                } catch { feedback = "프로필 읽기 실패 · \(error.localizedDescription)" }
            }
    }

    private func addFromSystem() {
        do {
            let contents = try String(contentsOfFile: "/etc/hosts", encoding: .utf8)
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
        do {
            try JSONEncoder().encode(profiles).write(to: store, options: .atomic)
            feedback = "프로필 저장 완료"
        } catch { feedback = "저장 실패 · \(error.localizedDescription)" }
    }
}
