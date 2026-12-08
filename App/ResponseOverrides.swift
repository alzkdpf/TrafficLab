import SwiftUI

struct ResponseOverride: Codable, Identifiable {
    var id = UUID()
    var enabled = true
    var name: String
    let host: String
    let method: String
    var pattern: String
    var status: Int
    var body: String
    var contentType: String

    init?(flow: CapturedFlow) {
        guard let url = URLComponents(string: flow.url),
              let host = url.host?.lowercased(),
              ["http", "https"].contains(url.scheme),
              ["GET", "HEAD", "POST", "PUT", "PATCH", "DELETE", "OPTIONS"].contains(flow.method) else { return nil }
        self.host = host.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        method = flow.method
        let path = url.percentEncodedPath.isEmpty ? "/" : url.percentEncodedPath
        name = String("\(flow.method) \(path)".prefix(180))
        pattern = "^" + NSRegularExpression.escapedPattern(for: path) + #"(?:\?.*)?$"#
        status = (200...599).contains(flow.status) ? flow.status : 200
        let type = flow.responseHeaders.first { $0.count == 2 && $0[0].lowercased() == "content-type" }?[1] ?? ""
        // Seed only the media type. Captured bodies can contain credentials.
        contentType = type.contains("json") ? "application/json" : type.contains("html") ? "text/html" : "text/plain"
        body = ""
    }

    var mcpSummary: [String: Any] {
        ["rule_id": id.uuidString, "name": name, "host": host, "method": method,
         "pattern": pattern, "status": status, "content_type": contentType, "enabled": enabled]
    }

    var valid: Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && name.count <= 180
        && !pattern.isEmpty && pattern.utf8.count <= 2048 && (try? NSRegularExpression(pattern: pattern)) != nil
        && (200...599).contains(status) && body.utf8.count <= 65536
        && ["application/json", "text/html", "text/plain"].contains(contentType)
    }
}

struct ResponseOverrideEditor: View {
    @ObservedObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State var rule: ResponseOverride
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L10n.text("Response Overrides")).font(.title2.weight(.semibold))
            Form {
                Toggle(L10n.text("Enable Rule"), isOn: $rule.enabled)
                TextField(L10n.text("Name"), text: $rule.name)
                LabeledContent(L10n.text("Target"), value: "\(rule.method) \(rule.host)")
                TextField(L10n.text("Path and Query Regex"), text: $rule.pattern).font(.body.monospaced())
                TextField(L10n.text("HTTP Status"), value: $rule.status, format: .number)
                Picker(L10n.text("Body Type"), selection: $rule.contentType) {
                    Text("JSON").tag("application/json")
                    Text("HTML").tag("text/html")
                    Text(L10n.text("Text")).tag("text/plain")
                }
                TextEditor(text: $rule.body)
                    .font(.body.monospaced())
                    .frame(minHeight: 140)
                    .accessibilityLabel(L10n.text("Replacement Response Body"))
                Text(L10n.text("Returns the configured response when the method and host match and the regex matches the entire path and query. Generated rules match every query on the same path."))
                    .font(.caption).foregroundStyle(.secondary)
                if !rule.valid {
                    Text(L10n.text("Check the name and regex, the status range (200–599), and the body limit (64 KiB)."))
                        .font(.caption).foregroundStyle(.red)
                }
                if let error { Text(error).foregroundStyle(.red) }
            }.formStyle(.grouped)
            HStack {
                Button(L10n.text("Cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button(L10n.text("Save")) {
                    do { try model.saveResponseOverride(rule); dismiss() }
                    catch { self.error = error.localizedDescription }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!rule.valid)
            }
        }.padding(20).frame(width: 590, height: 515)
    }
}
