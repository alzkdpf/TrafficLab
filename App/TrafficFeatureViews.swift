import SwiftUI

struct WebSocketFrame: Codable, Identifiable {
    let flowID: String
    let sequence: Int
    let timestamp: Double
    let sent: Bool
    let isText: Bool
    let length: Int
    let preview: String
    let truncated: Bool

    var id: String { "\(flowID):\(sequence)" }
    var direction: String { L10n.text(sent ? "Sent" : "Received") }
}

struct WebSocketInspector: View {
    let frames: [WebSocketFrame]
    @State private var direction = 0
    @State private var selection: String?
    @State private var pretty = true

    private var visible: [WebSocketFrame] {
        frames.filter { direction == 0 || $0.sent == (direction == 1) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker(L10n.text("Frame Direction"), selection: $direction) {
                Text(L10n.text("All")).tag(0)
                Text(L10n.text("Sent")).tag(1)
                Text(L10n.text("Received")).tag(2)
            }.pickerStyle(.segmented)
            if visible.isEmpty {
                Text(L10n.text("No WebSocket Messages")).foregroundStyle(.secondary)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(visible) { frame in
                            Button {
                                selection = frame.id
                            } label: {
                                HStack {
                                    Text("#\(frame.sequence)").monospacedDigit()
                                    Text(frame.direction)
                                    Text(frame.isText ? L10n.text("Text") : "HEX")
                                    Text(Date(timeIntervalSince1970: frame.timestamp).formatted(date: .omitted, time: .standard))
                                        .monospacedDigit()
                                    Spacer()
                                    Text(ByteCountFormatter.string(fromByteCount: Int64(frame.length), countStyle: .file))
                                }
                                .font(.caption)
                                .padding(5)
                                .contentShape(Rectangle())
                                .background(selection == frame.id ? Color.accentColor.opacity(0.15) : .clear,
                                            in: RoundedRectangle(cornerRadius: 4))
                            }.buttonStyle(.plain)
                                .accessibilityAddTraits(selection == frame.id ? .isSelected : [])
                        }
                    }
                }.frame(height: min(CGFloat(visible.count) * 27, 132))
                if let frame = visible.first(where: { $0.id == selection }) ?? visible.last {
                    if frame.truncated {
                        Text(L10n.text("Only the first 4 KiB of this message are shown.")).font(.caption)
                    }
                    if frame.isText {
                        Picker(L10n.text("Body View"), selection: $pretty) {
                            Text("Raw").tag(false)
                            Text("Pretty").tag(true)
                        }.pickerStyle(.segmented)
                        BodyCodeView(bodyText: frame.preview, headers: [], pretty: pretty).id(frame.id)
                    } else {
                        Text(frame.preview).font(.caption.monospaced()).textSelection(.enabled)
                    }
                }
            }
        }
    }
}

struct GraphQLInspector: View {
    let flow: CapturedFlow

    private var documents: [[String: Any]] {
        if flow.method == "GET" {
            let items = URLComponents(string: flow.url)?.queryItems ?? []
            var payload: [String: Any] = [:]
            for item in items {
                if item.name == "query" { payload["query"] = item.value }
                if item.name == "variables", let value = item.value {
                    payload["variables"] = try? JSONSerialization.jsonObject(with: Data(value.utf8))
                }
            }
            return [payload]
        }
        if let payload = try? JSONSerialization.jsonObject(with: Data(flow.requestBody.utf8)) {
            if let single = payload as? [String: Any] { return [single] }
            if let batch = payload as? [[String: Any]] { return batch }
        }
        return [["query": flow.requestBody]]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(Array(documents.prefix(32).enumerated()), id: \.offset) { index, document in
                let operations = flow.graphQLOperations ?? []
                let operation = operations.indices.contains(index) ? operations[index] : ""
                Text(operation.isEmpty ? L10n.text("GraphQL Operation") : operation).font(.headline)
                if let query = document["query"] as? String, !query.isEmpty {
                    BodyCodeView(bodyText: query, headers: [], pretty: false)
                } else {
                    Text(L10n.text("No GraphQL Document Captured")).font(.caption).foregroundStyle(.secondary)
                }
                if let variables = document["variables"], JSONSerialization.isValidJSONObject(variables),
                   let json = try? JSONSerialization.data(withJSONObject: variables, options: [.prettyPrinted, .sortedKeys]) {
                    Text(L10n.text("Variables")).font(.headline)
                    BodyCodeView(bodyText: String(decoding: json, as: UTF8.self), headers: [], pretty: true)
                }
            }
        }
    }
}

struct IndependentComparisonView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        HSplitView {
            ComparisonPane(title: L10n.text("Left Capture"), model: model)
            ComparisonPane(title: L10n.text("Right Capture"), model: model)
        }.frame(minWidth: 780, minHeight: 460)
    }
}

private struct ComparisonPane: View {
    let title: String
    @ObservedObject var model: AppModel
    @State private var query = ""
    @State private var status = "All"
    @State private var selection: String?
    @State private var showsRequest = false
    @State private var limit = 100

    private var matching: [CapturedFlow] {
        model.scopedFlows.filter {
            $0.matchesSearch(query) && AppModel.statusMatches($0.status, filter: status)
        }
    }

    var body: some View {
        let rows = matching
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.headline)
            HStack {
                TextField(L10n.text("Filter URL, method, status or operation"), text: $query)
                Picker(L10n.text("Status"), selection: $status) {
                    ForEach(AppModel.statusGroups, id: \.self) { key in
                        Text(key == "All" ? L10n.text("All") : key == "Errors" ? L10n.text("All Errors") : key).tag(key)
                    }
                }.fixedSize()
            }
            VSplitView {
                VStack(spacing: 5) {
                    List(Array(rows.suffix(limit).reversed()), selection: $selection) { flow in
                        HStack(spacing: 8) {
                            Text(flow.method).foregroundStyle(.secondary)
                            Text(flow.operationLabel.isEmpty ? flow.path : flow.operationLabel)
                                .lineLimit(1)
                            Spacer()
                            Text(flow.status == 0 ? "ERR" : String(flow.status)).monospacedDigit()
                        }.font(.caption.monospaced()).tag(flow.id).help(flow.url)
                    }.listStyle(.inset)
                    HStack {
                        Text(L10n.text("{0} / {1} requests", min(limit, rows.count), rows.count))
                            .foregroundStyle(.secondary).font(.caption)
                        Spacer()
                        if rows.count > limit { Button(L10n.text("Show Older Requests")) { limit += 100 } }
                    }
                }.frame(minHeight: 135)
                if let selection, rows.contains(where: { $0.id == selection }),
                   let flow = model.capturedFlow(selection) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(flow.url).font(.caption.monospaced()).lineLimit(2).textSelection(.enabled)
                        Picker(L10n.text("Details"), selection: $showsRequest) {
                            Text(L10n.text("Response")).tag(false)
                            Text(L10n.text("Request")).tag(true)
                        }.pickerStyle(.segmented)
                        ScrollView {
                            let body = showsRequest ? flow.requestBody : flow.responseBody
                            let headers = showsRequest ? flow.requestHeaders : flow.responseHeaders
                            VStack(alignment: .leading, spacing: 8) {
                                if !body.isEmpty { BodyCodeView(bodyText: body, headers: headers, pretty: true) }
                                Text(headers.filter { $0.count == 2 }.map { "\($0[0]): \($0[1])" }.joined(separator: "\n"))
                                    .font(.caption.monospaced()).textSelection(.enabled)
                            }.frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }.frame(minHeight: 125)
                } else {
                    ContentUnavailableView(L10n.text("Request Details"), systemImage: "doc.text")
                        .frame(minHeight: 125)
                }
            }
        }
        .padding(12)
        .onChange(of: query) { _, _ in limit = 100 }
        .onChange(of: status) { _, _ in limit = 100 }
    }
}
