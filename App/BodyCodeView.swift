import AppKit
import CoreFoundation
import SwiftUI

struct BodyCodeView: View {
    let bodyText: String
    let pretty: Bool
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Spacer()
                Button {
                    let clipboard = NSPasteboard.general
                    clipboard.clearContents()
                    copied = clipboard.setString(CapturedFlow.displayBody(bodyText, pretty: pretty), forType: .string)
                } label: {
                    Label(copied ? "복사됨" : "본문 복사", systemImage: copied ? "checkmark" : "doc.on.doc")
                }
                .help(pretty ? "전체 본문을 현재 형식으로 복사합니다." : "수집한 원문을 복사합니다.")
            }
            if pretty, let root = JSONCodeNode.parse(bodyText) {
                JSONCodeView(root: root)
            } else {
                ScrollView(.horizontal) {
                    Text(bodyText)
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(10)
                }
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
            }
        }
        .onChange(of: pretty) { _, _ in copied = false }
    }
}

private struct JSONCodeNode {
    enum Kind { case object, array, string, number, literal }
    let key: String?
    let kind: Kind
    let value: String
    var children: [JSONCodeNode] = []

    var isContainer: Bool { kind == .object || kind == .array }
    var close: String { kind == .object ? "}" : "]" }

    static func parse(_ text: String) -> JSONCodeNode? {
        guard let value = try? JSONSerialization.jsonObject(with: Data(text.utf8), options: .fragmentsAllowed) else { return nil }
        return node(value)
    }

    private static func node(_ value: Any, key: String? = nil) -> Self {
        if let object = value as? [String: Any] {
            return Self(key: key, kind: .object, value: "{", children: object.keys.sorted().map {
                node(object[$0] ?? NSNull(), key: literal($0))
            })
        }
        if let array = value as? [Any] {
            return Self(key: key, kind: .array, value: "[", children: array.map { node($0) })
        }
        let kind: Kind
        if value is String {
            kind = .string
        } else if let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() {
            kind = .number
        } else {
            kind = .literal
        }
        return Self(key: key, kind: kind, value: literal(value))
    }

    private static func literal(_ value: Any) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed, .withoutEscapingSlashes]) else {
            return String(describing: value)
        }
        return String(decoding: data, as: UTF8.self)
    }
}

private struct JSONCodeView: View {
    let root: JSONCodeNode
    @State private var expandByDefault = true
    @State private var overrides: Set<[Int]> = []

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if root.isContainer && !root.children.isEmpty {
                HStack(spacing: 8) {
                    Button("모두 접기") { setAll(expanded: false) }
                    Button("모두 펼치기") { setAll(expanded: true) }
                }.font(.caption)
            }
            ScrollView(.horizontal) {
                JSONCodeBranch(node: root, path: [], comma: false,
                               expandByDefault: expandByDefault, overrides: $overrides)
                    .font(.caption.monospaced())
                    .padding(10)
            }
            .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
        }
    }

    private func setAll(expanded: Bool) {
        expandByDefault = expanded
        overrides.removeAll()
    }
}

private struct JSONCodeBranch: View {
    let node: JSONCodeNode
    let path: [Int]
    let comma: Bool
    let expandByDefault: Bool
    @Binding var overrides: Set<[Int]>

    private var expanded: Bool { expandByDefault != overrides.contains(path) }
    private var trailingComma: String { comma ? "," : "" }

    private var token: some View {
        HStack(spacing: 0) {
            if let key = node.key {
                Text(key).foregroundStyle(.primary)
                Text(": ").foregroundStyle(.secondary)
            }
            Text(node.value).foregroundStyle(valueColor)
            if node.isContainer && node.children.isEmpty {
                Text(node.close + trailingComma)
            } else if !node.isContainer {
                Text(trailingComma)
            }
        }
        .fixedSize(horizontal: true, vertical: false)
        .textSelection(.enabled)
    }

    private var valueColor: Color {
        switch node.kind {
        case .string: return .teal
        case .number: return .blue
        case .literal: return .purple
        case .array, .object: return .primary
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                if node.isContainer && !node.children.isEmpty {
                    Button {
                        if overrides.contains(path) { overrides.remove(path) }
                        else { overrides.insert(path) }
                    } label: {
                        Image(systemName: expanded ? "chevron.down" : "chevron.right")
                            .foregroundStyle(.secondary)
                            .frame(width: 13, height: 16)
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel((node.key ?? (node.kind == .object ? "JSON 객체" : "JSON 배열")) + (expanded ? " 접기" : " 펼치기"))
                    .accessibilityValue(expanded ? "펼쳐짐" : "접힘")
                } else {
                    Color.clear.frame(width: 13, height: 1).accessibilityHidden(true)
                }
                token
                if node.isContainer && !node.children.isEmpty && !expanded {
                    Text("… \(node.children.count)개 " + node.close + trailingComma)
                        .foregroundStyle(.secondary)
                }
            }
            if node.isContainer && expanded && !node.children.isEmpty {
                ForEach(node.children.indices, id: \.self) { index in
                    JSONCodeBranch(node: node.children[index], path: path + [index],
                                   comma: index < node.children.count - 1, expandByDefault: expandByDefault,
                                   overrides: $overrides)
                }.padding(.leading, 17)
                Text(node.close + trailingComma)
                    .padding(.leading, 17)
                    .textSelection(.enabled)
            }
        }
    }
}
