import CryptoKit
import Foundation
import Security

struct CaptureCertificateTrust: Identifiable {
    let id: String
    let certificateDER: Data

    init?(url: URL) {
        guard let pem = try? String(contentsOf: url, encoding: .utf8),
              !pem.contains("PRIVATE KEY"),
              let start = pem.range(of: "-----BEGIN CERTIFICATE-----"),
              let end = pem.range(of: "-----END CERTIFICATE-----", range: start.upperBound..<pem.endIndex),
              pem[end.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let der = Data(base64Encoded: pem[start.upperBound..<end.lowerBound].filter { !$0.isWhitespace }),
              SecCertificateCreateWithData(nil, der as CFData) != nil
        else { return nil }
        certificateDER = der
        id = SHA256.hash(data: der).map { String(format: "%02X", $0) }.joined(separator: ":")
    }

    func isTrustedForSSL() -> Bool {
        guard let certificate = SecCertificateCreateWithData(nil, certificateDER as CFData) else { return false }
        var trust: SecTrust?
        guard SecTrustCreateWithCertificates(certificate, SecPolicyCreateSSL(true, nil), &trust) == errSecSuccess,
              let trust else { return false }
        SecTrustSetNetworkFetchAllowed(trust, false)
        return SecTrustEvaluateWithError(trust, nil)
    }

    func install() throws {
        let files = FileManager.default
        let folder = files.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try files.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: folder) }
        let file = folder.appendingPathComponent("TrafficLab-CA.cer")
        try certificateDER.write(to: file, options: .atomic)

        var loginKeychain: SecKeychain?
        let code = SecKeychainCopyDomainDefault(.user, &loginKeychain)
        guard code == errSecSuccess, let keychain = loginKeychain else {
            throw failure(L10n.text("Could not open the user keychain ({0}).", code))
        }
        var path = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        var length = UInt32(path.count)
        let pathStatus = SecKeychainGetPath(keychain, &length, &path)
        guard pathStatus == errSecSuccess else { throw failure(L10n.text("Could not locate the user keychain.")) }

        try run(["add-trusted-cert", "-r", "trustRoot", "-p", "ssl", "-k",
                 String(cString: path), file.path])
        try run(["verify-cert", "-p", "ssl", "-c", file.path])
    }

    private func run(_ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        process.arguments = arguments
        let output = Pipe()
        process.standardOutput = output
        process.standardError = output
        process.standardInput = FileHandle.nullDevice
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        if process.terminationStatus != 0 {
            let detail = String(decoding: data.prefix(4096), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            throw failure(detail.isEmpty ? L10n.text("macOS certificate tool exit code {0}", process.terminationStatus) : detail)
        }
    }

    private func failure(_ description: String) -> NSError {
        NSError(domain: "TrafficLab.CertificateTrust", code: 1,
                userInfo: [NSLocalizedDescriptionKey: description])
    }
}
