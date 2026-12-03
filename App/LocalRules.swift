import SwiftUI
import UniformTypeIdentifiers

struct LocalRule: Codable {
    var enabled = false
    var url = "http://127.0.0.1:3000/api/example"
    var method = "GET"
    var action = "mock"
    var status = 503
    var destination: String?
    var delay = 500
    var body = "{\"message\":\"Try again\"}"

    private func isLocalURL(_ value: String) -> Bool {
        guard let target = URLComponents(string: value), target.scheme == "http",
              ["127.0.0.1", "::1", "[::1]", "localhost"].contains(target.host ?? ""),
              target.port.map({ (1...65535).contains($0) }) == true,
              target.user == nil, target.password == nil, target.fragment == nil
        else { return false }
        return true
    }

    var valid: Bool {
        guard isLocalURL(url), action != "map" || isLocalURL(destination ?? "") else { return false }
        return ["GET", "POST", "PUT", "PATCH", "DELETE", "OPTIONS"].contains(method)
            && ["mock", "delay", "map", "breakpoint", "response-breakpoint", "no-cache"].contains(action) && (200...599).contains(status)
            && (0...10000).contains(delay) && body.utf8.count <= 65536
    }
}

struct LocalRuleEditor: View {
    @ObservedObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var importError: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("로컬 응답 규칙").font(.title2.weight(.semibold))
            Form {
                Toggle("다음 캡처부터 적용", isOn: $model.localRule.enabled)
                TextField("로컬 HTTP URL", text: $model.localRule.url)
                Picker("메서드", selection: $model.localRule.method) {
                    ForEach(["GET", "POST", "PUT", "PATCH", "DELETE", "OPTIONS"], id: \.self) { Text($0) }
                }
                Picker("동작", selection: $model.localRule.action) {
                    Text("모의 응답").tag("mock")
                    Text("요청 지연").tag("delay")
                    Text("로컬 대상으로 매핑").tag("map")
                    Text("요청 일시정지").tag("breakpoint")
                    Text("응답 일시정지").tag("response-breakpoint")
                    Text("캐시 재검증").tag("no-cache")
                }
                if model.localRule.action == "mock" {
                    TextField("응답 상태 코드", value: $model.localRule.status, format: .number)
                    Button("응답 파일 불러오기…") { importBody() }
                    if let importError { Text(importError).font(.caption).foregroundStyle(.red) }
                    TextEditor(text: $model.localRule.body)
                        .font(.system(.body, design: .monospaced))
                        .frame(minHeight: 95).accessibilityLabel("모의 응답 본문")
                } else if model.localRule.action == "map" {
                    TextField("대상 로컬 HTTP URL", text: Binding(
                        get: { model.localRule.destination ?? "" },
                        set: { model.localRule.destination = $0 }
                    ))
                } else if ["breakpoint", "response-breakpoint"].contains(model.localRule.action) {
                    Text("계속 또는 중단을 선택할 때까지 최대 30초 대기합니다.")
                } else if model.localRule.action == "delay" {
                    TextField("지연 시간(ms)", value: $model.localRule.delay, format: .number)
                }
            }
            if !model.localRule.valid {
                Text("포트를 포함한 로컬 HTTP URL, 상태 200–599, 지연 0–10,000ms, 본문 최대 64KiB를 확인하세요.")
                    .font(.caption).foregroundStyle(.red)
            }
            Text("메서드와 URL이 모두 일치하면 적용합니다. 캡처 중 변경한 설정은 다음 캡처에서 적용됩니다.")
                .font(.caption).foregroundStyle(.secondary)
            Button("닫기") { dismiss() }.keyboardShortcut(.defaultAction)
        }.padding(22).frame(width: 560)
    }

    private func importBody() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.text, .json, .xml]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let file = try FileHandle(forReadingFrom: url)
            defer { try? file.close() }
            let data = try file.read(upToCount: 65_537) ?? Data()
            guard data.count <= 65_536, let body = String(data: data, encoding: .utf8) else {
                importError = "64KiB 이하의 UTF-8 파일을 선택하세요."
                return
            }
            model.localRule.body = body
            importError = nil
        } catch {
            importError = error.localizedDescription
        }
    }
}
