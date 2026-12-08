import SwiftUI
import UniformTypeIdentifiers

struct ResponseOverrideChoice: Codable, Identifiable {
    var id = UUID()
    var name: String
    var enabled = true
    var status: Int
    var body: String
    var contentType: String

    var valid: Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && name.count <= 180
        && (200...599).contains(status) && body.utf8.count <= 65536
        && ["application/json", "text/html", "text/plain"].contains(contentType)
    }
}

struct ResponseOverride: Codable, Identifiable {
    struct CapturedOrigin: Codable {
        let scheme: String
        let port: Int

        var valid: Bool { ["http", "https"].contains(scheme) && (1...65535).contains(port) }
    }

    static let maximumAlternatives = 15
    var id = UUID()
    var enabled = true
    var name: String
    let host: String
    let method: String
    var capturedOrigin: CapturedOrigin?
    var pattern: String
    var status: Int
    var body: String
    var contentType: String

    var alternatives: [ResponseOverrideChoice]?
    var selectedResponseID: UUID?
    var primaryResponseDisabled: Bool?

    var selectedResponse: ResponseOverrideChoice {
        get {
            if let selectedResponseID,
               let choice = alternatives?.first(where: { $0.id == selectedResponseID }) {
                return choice
            }
            return ResponseOverrideChoice(id: id, name: L10n.text("Default Response"),
                                          enabled: primaryResponseDisabled != true,
                                          status: status, body: body, contentType: contentType)
        }
        set {
            if let selectedResponseID, let index = alternatives?.firstIndex(where: { $0.id == selectedResponseID }) {
                alternatives?[index] = newValue
            } else {
                primaryResponseDisabled = !newValue.enabled
                status = newValue.status
                body = newValue.body
                contentType = newValue.contentType
            }
        }
    }

    mutating func addAlternative() {
        var options = alternatives ?? []
        guard options.count < Self.maximumAlternatives else { return }
        let existing = Set(options.map(\.name))
        var number = options.count + 1
        while existing.contains(L10n.text("Response {0}", number)) { number += 1 }
        var choice = selectedResponse
        choice.id = UUID()
        choice.name = L10n.text("Response {0}", number)
        choice.enabled = true
        options.append(choice)
        alternatives = options
        selectedResponseID = choice.id
    }

    mutating func removeSelectedAlternative() {
        guard let selectedResponseID else { return }
        alternatives?.removeAll { $0.id == selectedResponseID }
        self.selectedResponseID = nil
    }

    init?(flow: CapturedFlow, bindToOrigin: Bool = false) {
        guard let url = URLComponents(string: flow.url),
              let host = url.host?.lowercased(), !host.isEmpty,
              let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
              url.user == nil, url.password == nil,
              ["GET", "HEAD", "POST", "PUT", "PATCH", "DELETE", "OPTIONS"].contains(flow.method) else { return nil }
        self.host = host.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        method = flow.method
        if bindToOrigin {
            let origin = CapturedOrigin(scheme: scheme, port: url.port ?? (scheme == "https" ? 443 : 80))
            guard origin.valid else { return nil }
            capturedOrigin = origin
        }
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
        let response = selectedResponse
        return ["rule_id": id.uuidString, "name": name, "host": host, "method": method,
                "pattern": pattern, "status": response.status, "content_type": response.contentType,
                "enabled": enabled, "selected_response": response.name, "response_enabled": response.enabled]
    }

    var valid: Bool {
        let options = alternatives ?? []
        return !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && name.count <= 180
            && !pattern.isEmpty && pattern.utf8.count <= 2048 && (try? NSRegularExpression(pattern: pattern)) != nil
            && (200...599).contains(status) && body.utf8.count <= 65536
            && ["application/json", "text/html", "text/plain"].contains(contentType)
            && capturedOrigin?.valid != false
            && options.count <= Self.maximumAlternatives && options.allSatisfy(\.valid)
            && Set(options.map(\.id)).count == options.count
            && (selectedResponseID == nil || options.contains { $0.id == selectedResponseID })
    }
}

struct ResponseOverrideEditor: View {
    @ObservedObject var model: AppModel
    let close: () -> Void
    let save: (ResponseOverride) throws -> Void
    @State var rule: ResponseOverride
    @State private var error: String?

    private var target: String {
        guard let origin = rule.capturedOrigin else { return "\(rule.method) \(rule.host)" }
        let hostname = rule.host.contains(":") ? "[\(rule.host)]" : rule.host
        return "\(rule.method) \(origin.scheme)://\(hostname):\(origin.port)"
    }

    private var isEditing: Bool { model.responseOverrides.contains { $0.id == rule.id } }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(isEditing ? L10n.text("Edit Response Override") : L10n.text("Create Response Override"))
                .font(.title2.weight(.semibold))
            Form {
                Toggle(L10n.text("Enable Rule"), isOn: $rule.enabled)
                TextField(L10n.text("Name"), text: $rule.name)
                LabeledContent(L10n.text("Target"), value: target)
                if rule.capturedOrigin?.scheme == "https" {
                    Text(L10n.text("Saving an enabled rule starts HTTP Proxy capture and includes this host in Inspect Domains. If needed, TrafficLab will ask you to trust its CA for HTTPS."))
                        .font(.caption).foregroundStyle(.secondary)
                }
                TextField(L10n.text("Path and Query Regex"), text: $rule.pattern)
                    .font(.body.monospaced())
                    .textFieldStyle(.roundedBorder)
                Picker(L10n.text("Selected Response"), selection: $rule.selectedResponseID) {
                    Text(L10n.text("Default Response")).tag(nil as UUID?)
                    ForEach(rule.alternatives ?? []) { response in
                        Text(response.enabled ? response.name : L10n.text("{0} · Disabled", response.name))
                            .tag(Optional(response.id))
                    }
                }
                HStack {
                    Button(L10n.text("Add Response")) { rule.addAlternative() }
                        .disabled((rule.alternatives?.count ?? 0) >= ResponseOverride.maximumAlternatives)
                    if rule.selectedResponseID != nil {
                        Button(L10n.text("Remove Response"), role: .destructive) { rule.removeSelectedAlternative() }
                    }
                }
                if rule.selectedResponseID != nil {
                    TextField(L10n.text("Response Name"), text: $rule.selectedResponse.name)
                }
                Toggle(L10n.text("Enable Selected Response"), isOn: $rule.selectedResponse.enabled)
                if !rule.selectedResponse.enabled {
                    Text(L10n.text("This rule is skipped while the selected response is disabled."))
                        .font(.caption).foregroundStyle(.secondary)
                }
                TextField(L10n.text("HTTP Status"), value: $rule.selectedResponse.status, format: .number)
                Picker(L10n.text("Body Type"), selection: $rule.selectedResponse.contentType) {
                    Text("JSON").tag("application/json")
                    Text("HTML").tag("text/html")
                    Text(L10n.text("Text")).tag("text/plain")
                }
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(L10n.text("Replacement Response Body")).font(.headline)
                        Spacer(minLength: 8)
                        Button(L10n.text("Load Response File…")) { importResponse() }
                    }
                    TextEditor(text: $rule.selectedResponse.body)
                        .font(.body.monospaced())
                        .scrollContentBackground(.hidden)
                        .padding(5)
                        .frame(minHeight: 110)
                        .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
                        .overlay {
                            RoundedRectangle(cornerRadius: 6).strokeBorder(.secondary.opacity(0.45))
                                .allowsHitTesting(false)
                        }
                        .overlay(alignment: .topLeading) {
                            if rule.selectedResponse.body.isEmpty {
                                Text(L10n.text("Enter a response body…"))
                                    .font(.body.monospaced())
                                    .foregroundStyle(.secondary)
                                    .padding(.top, 6)
                                    .padding(.leading, 10)
                                    .allowsHitTesting(false)
                                    .accessibilityHidden(true)
                            }
                        }
                        .accessibilityLabel(L10n.text("Replacement Response Body"))
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Text(L10n.text("Returns the configured response when the method and host match and the regex matches the entire path and query. Generated rules match every query on the same path."))
                    .font(.caption).foregroundStyle(.secondary)
                if !rule.valid {
                    Text(L10n.text("Check the name and regex, the status range (200–599), and the body limit (64 KiB)."))
                        .font(.caption).foregroundStyle(.red)
                }
                if let error { Text(error).foregroundStyle(.red) }
            }.formStyle(.grouped)
            HStack {
                Button(L10n.text("Cancel")) { close() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button(isEditing ? L10n.text("Save Changes") : L10n.text("Save Rule")) {
                    do { try save(rule); close() }
                    catch { self.error = error.localizedDescription }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(!rule.valid)
            }
        }.padding(16).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func importResponse() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.plainText, .json, .html]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let file = try FileHandle(forReadingFrom: url)
            defer { try? file.close() }
            let data = try file.read(upToCount: 65_537) ?? Data()
            guard data.count <= 65_536, let text = String(data: data, encoding: .utf8) else {
                error = L10n.text("Select a UTF-8 file up to 64 KiB.")
                return
            }
            rule.selectedResponse.body = text
            switch url.pathExtension.lowercased() {
            case "json": rule.selectedResponse.contentType = "application/json"
            case "html", "htm": rule.selectedResponse.contentType = "text/html"
            default: rule.selectedResponse.contentType = "text/plain"
            }
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }

}
