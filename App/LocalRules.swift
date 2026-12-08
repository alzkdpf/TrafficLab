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
            Text(L10n.text("Local Response Rule")).font(.title2.weight(.semibold))
            Form {
                Toggle(L10n.text("Apply on Next Capture"), isOn: $model.localRule.enabled)
                TextField(L10n.text("Local HTTP URL"), text: $model.localRule.url)
                Picker(L10n.text("Method"), selection: $model.localRule.method) {
                    ForEach(["GET", "POST", "PUT", "PATCH", "DELETE", "OPTIONS"], id: \.self) { Text($0) }
                }
                Picker(L10n.text("Action"), selection: $model.localRule.action) {
                    Text(L10n.text("Mock Response")).tag("mock")
                    Text(L10n.text("Delay Request")).tag("delay")
                    Text(L10n.text("Map to Local Target")).tag("map")
                    Text(L10n.text("Pause Request")).tag("breakpoint")
                    Text(L10n.text("Pause Response")).tag("response-breakpoint")
                    Text(L10n.text("Revalidate Cache")).tag("no-cache")
                }
                if model.localRule.action == "mock" {
                    TextField(L10n.text("Response Status Code"), value: $model.localRule.status, format: .number)
                    Button(L10n.text("Load Response File…")) { importBody() }
                    if let importError { Text(importError).font(.caption).foregroundStyle(.red) }
                    TextEditor(text: $model.localRule.body)
                        .font(.system(.body, design: .monospaced))
                        .frame(minHeight: 95).accessibilityLabel(L10n.text("Mock Response Body"))
                } else if model.localRule.action == "map" {
                    TextField(L10n.text("Local Target HTTP URL"), text: Binding(
                        get: { model.localRule.destination ?? "" },
                        set: { model.localRule.destination = $0 }
                    ))
                } else if ["breakpoint", "response-breakpoint"].contains(model.localRule.action) {
                    Text(L10n.text("Waits up to 30 seconds for Continue or Abort."))
                } else if model.localRule.action == "delay" {
                    TextField(L10n.text("Delay (ms)"), value: $model.localRule.delay, format: .number)
                }
            }
            if !model.localRule.valid {
                Text(L10n.text("Enter a local HTTP URL with a port, a status from 200 to 599, a delay from 0 to 10,000 ms, and a body up to 64 KiB."))
                    .font(.caption).foregroundStyle(.red)
            }
            Text(L10n.text("The method and URL must both match. Changes take effect on the next capture."))
                .font(.caption).foregroundStyle(.secondary)
            Button(L10n.text("Close")) { dismiss() }.keyboardShortcut(.defaultAction)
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
                importError = L10n.text("Select a UTF-8 file up to 64 KiB.")
                return
            }
            model.localRule.body = body
            importError = nil
        } catch {
            importError = error.localizedDescription
        }
    }
}
