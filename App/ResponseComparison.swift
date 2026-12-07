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
            return "본문 일부가 누락되어 전체 내용을 비교할 수 없습니다."
        }
        return baseline.responseBody == current.responseBody ? "본문 동일" : "본문 변경"
    }
}

struct ResponseComparisonView: View {
    let pair: ResponseComparison
    @Environment(\.dismiss) private var dismiss
    @State private var pretty = true

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("응답 비교").font(.title2.weight(.semibold))
                Spacer()
                Picker("본문 형식", selection: $pretty) {
                    Text("Raw").tag(false)
                    Text("Pretty").tag(true)
                }.pickerStyle(.segmented).frame(width: 170)
            }
            Text("상태 \(pair.baseline.status) → \(pair.current.status) · \(pair.bodySummary)")
                .foregroundStyle(.secondary)
            Divider()
            HSplitView {
                column("기준 응답", pair.baseline)
                column("비교 응답", pair.current)
            }
            HStack {
                Spacer()
                Button("닫기") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }.padding(20).frame(width: 840, height: 560)
    }

    private func column(_ title: String, _ flow: CapturedFlow) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.headline)
            Text("\(flow.method) \(flow.url)").font(.caption).textSelection(.enabled)
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    Text("헤더").font(.headline)
                    Text(flow.responseHeaders.filter { $0.count == 2 }.map { "\($0[0]): \($0[1])" }.joined(separator: "\n"))
                    Divider()
                    Text("본문").font(.headline)
                    if flow.responseBodyUnavailable {
                        Text("수집되지 않은 본문")
                    } else if flow.responseBody.isEmpty {
                        Text("응답 본문이 비어 있습니다.")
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
