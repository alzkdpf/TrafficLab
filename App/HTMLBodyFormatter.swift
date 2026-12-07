import Foundation

enum HTMLBodyFormatter {
    // Tokenize source without loading a document or executing its contents.
    private static let tokens = try! NSRegularExpression(
        pattern: #"<(?:!--[\s\S]*?(?:-->|$)|(/?)([a-z][\w:-]*)(?=[\s/>])(?:[^"'<>]|"[^"]*"|'[^']*')*>|![^>]*>)"#,
        options: .caseInsensitive
    )
    private static let voidTags: Set<String> = [
        "area", "base", "br", "col", "embed", "hr", "img", "input", "link", "meta", "param", "source", "track", "wbr"
    ]
    private static let verbatimTags: Set<String> = ["script", "style", "pre", "textarea", "title", "xmp", "iframe", "plaintext"]

    static func format(_ text: String) -> String {
        let end = text.utf16.count
        var offset = 0
        var output = ""
        var cursor = text.startIndex
        var stack: [String] = []

        while let match = tokens.firstMatch(in: text, range: NSRange(location: offset, length: end - offset)) {
            offset = NSMaxRange(match.range)
            guard let range = Range(match.range, in: text) else { continue }
            let name = Range(match.range(at: 2), in: text).map { text[$0].lowercased() }
            let closing = match.range(at: 1).length == 1
            let prefix = text[cursor..<range.lowerBound]

            if closing, let name, let index = stack.lastIndex(of: name) {
                stack.removeSubrange(index...)
            }
            if prefix.allSatisfy(\.isWhitespace) {
                if !output.isEmpty { output += "\n" }
                output += String(repeating: "  ", count: min(stack.count, 40))
            } else {
                output += prefix
            }
            output += text[range]
            cursor = range.upperBound

            if !closing, let name, !voidTags.contains(name), !text[range].hasSuffix("/>") {
                if verbatimTags.contains(name) {
                    guard name != "plaintext", let close = text.range(
                        of: #"</"# + name + #"[\t\n\f\r ]*>"#,
                        options: [.regularExpression, .caseInsensitive],
                        range: cursor..<text.endIndex
                    ) else { break }
                    output += text[cursor..<close.upperBound]
                    cursor = close.upperBound
                    offset = NSRange(close, in: text).upperBound
                } else {
                    stack.append(name)
                }
            }
        }
        return output + text[cursor...]
    }
}
