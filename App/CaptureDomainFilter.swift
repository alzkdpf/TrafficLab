import SwiftUI

struct CaptureDomainFilter: View {
    @Binding var domains: String
    let capturing: Bool
    @State private var showingEditor = false
    @State private var entry = ""
    @State private var validationMessage: String?
    @FocusState private var entryFocused: Bool

    private var savedDomains: [String] {
        AppModel.parseCaptureDomains(domains) ?? []
    }

    var body: some View {
        Button {
            entry = ""
            validationMessage = nil
            showingEditor.toggle()
        } label: {
            Label(savedDomains.isEmpty ? "검사 도메인 · 전체" : "검사 도메인 · \(savedDomains.count)개",
                  systemImage: "line.3.horizontal.decrease.circle")
        }
        .popover(isPresented: $showingEditor, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 12) {
                Text("검사 도메인").font(.headline)
                Text(capturing
                     ? "변경하면 목록이 즉시 갱신되고 캡처가 자동으로 다시 시작됩니다."
                     : "목록이 비어 있으면 모든 도메인을 검사합니다.")
                    .foregroundStyle(.secondary)

                if !savedDomains.isEmpty {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(savedDomains, id: \.self) { domain in
                                HStack {
                                    Text(domain).font(.body.monospaced()).textSelection(.enabled)
                                    Spacer()
                                    Button {
                                        domains = savedDomains.filter { $0 != domain }.joined(separator: ", ")
                                        validationMessage = nil
                                    } label: {
                                        Label("\(domain) 삭제", systemImage: "minus.circle")
                                            .labelStyle(.iconOnly)
                                    }
                                    .buttonStyle(.borderless)
                                }
                            }
                        }
                    }
                    .frame(height: min(CGFloat(savedDomains.count) * 28, 168))
                }

                Text("추가할 도메인").font(.subheadline.weight(.medium))
                HStack {
                    TextField("example.com, *.example.org", text: $entry)
                        .accessibilityLabel("추가할 도메인")
                        .focused($entryFocused)
                        .onSubmit(addDomains)
                    Button("추가", action: addDomains)
                        .disabled(entry.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                if let validationMessage {
                    Text(validationMessage).foregroundStyle(.red)
                }
                Text("쉼표로 여러 도메인을 입력할 수 있습니다. *.example.com은 하위 도메인에 적용됩니다.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .padding(16)
            .frame(width: 370)
            .onAppear { entryFocused = true }
        }
    }

    private func addDomains() {
        guard let entries = AppModel.parseCaptureDomains(entry), !entries.isEmpty else {
            validationMessage = "도메인 이름 또는 *.example.com 형식을 입력하세요."
            return
        }
        let combined = Set(savedDomains).union(entries)
        guard combined.count <= 100 else {
            validationMessage = "도메인은 최대 100개까지 추가할 수 있습니다."
            return
        }
        domains = combined.sorted().joined(separator: ", ")
        entry = ""
        validationMessage = nil
        entryFocused = true
    }
}
