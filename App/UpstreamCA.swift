import Foundation
import Security

enum UpstreamCA {
    static func validate(_ url: URL) throws {
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values.isRegularFile == true, let size = values.fileSize, (1...1_048_576).contains(size) else {
            throw failure()
        }

        let pem = try String(contentsOf: url, encoding: .utf8)
        let begin = "-----BEGIN CERTIFICATE-----"
        let end = "-----END CERTIFICATE-----"
        guard !pem.contains("PRIVATE KEY") else { throw failure() }

        let sections = pem.components(separatedBy: begin).dropFirst()
        guard !sections.isEmpty else { throw failure() }
        for section in sections {
            guard let boundary = section.range(of: end),
                  let der = Data(base64Encoded: String(section[..<boundary.lowerBound].filter { !$0.isWhitespace })),
                  SecCertificateCreateWithData(nil, der as CFData) != nil else { throw failure() }
        }
    }

    private static func failure() -> NSError {
        NSError(domain: "TrafficLab.UpstreamCA", code: 1,
                userInfo: [NSLocalizedDescriptionKey: L10n.text("Choose a public CA certificate in PEM format. It cannot contain a private key.")])
    }
}
