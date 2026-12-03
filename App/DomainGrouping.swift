import Darwin
import Foundation

enum DomainGrouping {
    private static let suffixRules: Set<String> = {
        let bundle = Bundle.main.resourceURL
            .flatMap { Bundle(url: $0.appendingPathComponent("TrafficLab_TrafficLab.bundle")) }
            ?? Bundle.module
        guard let file = bundle.url(forResource: "public_suffix_list", withExtension: "dat"),
              let data = try? String(contentsOf: file, encoding: .utf8) else { return [] }
        return Set(data.split(whereSeparator: \.isNewline).compactMap { line in
            guard !line.hasPrefix("//") else { return nil }
            return line.split(whereSeparator: \.isWhitespace).first.map(String.init)
        })
    }()

    static func group(for value: String) -> String {
        let host = value.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        var ipv4 = in_addr()
        guard !host.contains(":"), inet_pton(AF_INET, host, &ipv4) != 1 else { return host }
        let labels = host.split(separator: ".")
        guard labels.count > 1 else { return host }

        var publicSuffixLength = 1
        for i in labels.indices {
            let suffix = labels[i...].joined(separator: ".")
            if suffixRules.contains("!" + suffix) {
                publicSuffixLength = labels.count - i - 1
                break
            }
            if suffixRules.contains(suffix) {
                publicSuffixLength = max(publicSuffixLength, labels.count - i)
            }
            if i > 0, suffixRules.contains("*." + suffix) {
                publicSuffixLength = max(publicSuffixLength, labels.count - i + 1)
            }
        }
        return labels.suffix(publicSuffixLength + 1).joined(separator: ".")
    }
}
