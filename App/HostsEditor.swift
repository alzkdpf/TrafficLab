import SwiftUI

struct HostsEditor: View {
    @ObservedObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var profiles: [HostsProfile] = []
    @State private var selected: UUID?
    @State private var feedback = ""
    @State private var loaded = false
    private var store: URL { model.hostsProfilesURL }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Hosts 프로필").font(.title2)
            Text("127.0.0.1:3000 app.example.test 형식으로 입력하세요. 브라우저는 https://app.example.test를 엽니다.")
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
                if model.activeHostsProfile != nil {
                    Button("라우팅 끄기") { model.applyHostsProfile(nil); feedback = "라우팅을 껐습니다." }
                }
                Button("저장 및 적용") { save() }.keyboardShortcut("s").disabled(!loaded)
            }
        }.padding(20).frame(width: 760, height: 520)
            .onAppear {
                do {
                    if FileManager.default.fileExists(atPath: store.path) {
                        profiles = try JSONDecoder().decode([HostsProfile].self, from: Data(contentsOf: store))
                    }
                    selected = model.activeHostsProfile?.id ?? profiles.first?.id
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
            if let profile = profiles.first(where: { $0.id == selected }), !profile.routes.isEmpty {
                model.applyHostsProfile(profile)
                feedback = "\(profile.name) 적용 완료"
            } else {
                if selected == model.activeHostsProfile?.id { model.applyHostsProfile(nil) }
                feedback = "저장했습니다. 라우팅에 사용할 루프백 주소와 도메인을 입력하세요."
            }
        } catch { feedback = "저장 실패 · \(error.localizedDescription)" }
    }
}
