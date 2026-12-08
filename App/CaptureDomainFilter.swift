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
            Label(savedDomains.isEmpty ? L10n.text("Inspect Domains · All") : L10n.text("Inspect Domains · {0}", savedDomains.count),
                  systemImage: "line.3.horizontal.decrease.circle")
        }
        .popover(isPresented: $showingEditor, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 12) {
                Text(L10n.text("Inspect Domains")).font(.headline)
                Text(capturing
                     ? L10n.text("Changes update the list immediately and restart capture.")
                     : L10n.text("An empty list inspects all domains."))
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
                                        Label(L10n.text("Remove {0}", domain), systemImage: "minus.circle")
                                            .labelStyle(.iconOnly)
                                    }
                                    .buttonStyle(.borderless)
                                }
                            }
                        }
                    }
                    .frame(height: min(CGFloat(savedDomains.count) * 28, 168))
                }

                Text(L10n.text("Domain to Add")).font(.subheadline.weight(.medium))
                HStack {
                    TextField("example.com, *.example.org", text: $entry)
                        .accessibilityLabel(L10n.text("Domain to Add"))
                        .focused($entryFocused)
                        .onSubmit(addDomains)
                    Button(L10n.text("Add"), action: addDomains)
                        .disabled(entry.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                if let validationMessage {
                    Text(validationMessage).foregroundStyle(.red)
                }
                Text(L10n.text("Separate domains with commas. *.example.com matches subdomains."))
                    .font(.caption).foregroundStyle(.secondary)
            }
            .padding(16)
            .frame(width: 370)
            .onAppear { entryFocused = true }
        }
    }

    private func addDomains() {
        guard let entries = AppModel.parseCaptureDomains(entry), !entries.isEmpty else {
            validationMessage = L10n.text("Enter a domain name or a pattern such as *.example.com.")
            return
        }
        let combined = Set(savedDomains).union(entries)
        guard combined.count <= 100 else {
            validationMessage = L10n.text("You can add up to 100 domains.")
            return
        }
        domains = combined.sorted().joined(separator: ", ")
        entry = ""
        validationMessage = nil
        entryFocused = true
    }
}
