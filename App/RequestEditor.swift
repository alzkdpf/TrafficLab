import SwiftUI

struct RequestDraft: Identifiable {
    let id = UUID()
    var method = "GET"
    var url = ""
    var headers = ""
    var body = ""

    init() {}

    init(flow: CapturedFlow) {
        method = flow.method
        url = flow.url
        headers = flow.requestHeaders.filter { $0.count == 2 && $0[1] != "[redacted]" && !$0[0].hasPrefix(":") }
            .map { "\($0[0]): \($0[1])" }.joined(separator: "\n")
        if !flow.requestBodyUnavailable && !flow.requestBodyTruncated && !flow.requestBody.hasPrefix("[Binary content:") {
            body = flow.requestBody
        }
    }

    var arguments: [String]? {
        var pairs: [[String]] = []
        for line in headers.split(whereSeparator: \.isNewline) {
            let pieces = line.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
            guard pieces.count == 2, !pieces[0].isEmpty,
                  pieces[0].utf8.allSatisfy({ (33...126).contains($0) }),
                  !pieces[1].contains("\0") else { return nil }
            pairs.append([String(pieces[0]), pieces[1].trimmingCharacters(in: .whitespaces)])
        }
        return CapturedFlow.requestArguments(url: url, method: method, headers: pairs, body: body)
    }
}

struct RequestEditor: View {
    @State var draft: RequestDraft
    @ObservedObject var model: AppModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(L10n.text("Compose HTTP Request")).font(.title2.weight(.semibold))
            HStack {
                TextField(L10n.text("Method"), text: $draft.method).frame(width: 88)
                TextField(L10n.text("http:// or https://"), text: $draft.url).accessibilityLabel(L10n.text("Request URL"))
            }
            editor(L10n.text("Headers · One name and value per line"), text: $draft.headers)
            editor(L10n.text("Body"), text: $draft.body)
            HStack {
                if !model.replayAvailable {
                    Label(L10n.text("Start capture to send this request."), systemImage: "info.circle").font(.caption)
                } else if draft.arguments == nil {
                    Text(L10n.text("Check the method, URL, and header format.")).font(.caption)
                }
                Spacer()
                Button(L10n.text("Close")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(L10n.text("Send")) {
                    guard let args = draft.arguments else { return }
                    model.sendRequest(args)
                    dismiss()
                }.buttonStyle(.borderedProminent)
                    .disabled(!model.replayAvailable || draft.arguments == nil)
            }
        }.padding(22).frame(width: 620, height: 460)
    }

    private func editor(_ title: String, text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.headline)
            TextEditor(text: text).font(.system(.body, design: .monospaced))
                .accessibilityLabel(title)
                .border(Color.secondary.opacity(0.25))
        }
    }
}
