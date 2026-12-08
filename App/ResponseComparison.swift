import SwiftUI

struct ResponseComparison: Identifiable {
    let id = UUID()
    let baseline: CapturedFlow
    let current: CapturedFlow

    var bodySummary: String {
        guard !baseline.responseBodyUnavailable, !current.responseBodyUnavailable,
              !baseline.responseBodyTruncated, !current.responseBodyTruncated,
              !baseline.responseBody.hasPrefix("[Binary content:"),
              !current.responseBody.hasPrefix("[Binary content:") else {
            return L10n.text("The full bodies cannot be compared because some content is missing.")
        }
        return baseline.responseBody == current.responseBody ? L10n.text("Bodies match") : L10n.text("Bodies differ")
    }
}

struct ResponseComparisonView: View {
    let pair: ResponseComparison
    @Environment(\.dismiss) private var dismiss
    @State private var pretty = true

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(L10n.text("Compare Responses")).font(.title2.weight(.semibold))
                Spacer()
                Picker(L10n.text("Body Format"), selection: $pretty) {
                    Text("Raw").tag(false)
                    Text("Pretty").tag(true)
                }.pickerStyle(.segmented).frame(width: 170)
            }
            Text(L10n.text("Status {0} → {1} · {2}", pair.baseline.status, pair.current.status, pair.bodySummary))
                .foregroundStyle(.secondary)
            Divider()
            HSplitView {
                column(L10n.text("Baseline Response"), pair.baseline)
                column(L10n.text("Current Response"), pair.current)
            }
            HStack {
                Spacer()
                Button(L10n.text("Close")) { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }.padding(20).frame(width: 840, height: 560)
    }

    private func column(_ title: String, _ flow: CapturedFlow) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.headline)
            Text("\(flow.method) \(flow.url)").font(.caption).textSelection(.enabled)
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    Text(L10n.text("Headers")).font(.headline)
                    Text(flow.responseHeaders.filter { $0.count == 2 }.map { "\($0[0]): \($0[1])" }.joined(separator: "\n"))
                    Divider()
                    Text(L10n.text("Body")).font(.headline)
                    if flow.responseBodyUnavailable {
                        Text(L10n.text("Body Not Captured"))
                    } else if flow.responseBody.isEmpty {
                        Text(L10n.text("The response body is empty."))
                    } else {
                        BodyCodeView(bodyText: flow.responseBody, headers: flow.responseHeaders, pretty: pretty)
                    }
                }.textSelection(.enabled)
                    .font(.system(.caption, design: .monospaced))
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }.padding(8).frame(minWidth: 310, maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}
