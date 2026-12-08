import AppKit
import CryptoKit
import SwiftUI

struct GitHubUpdate: Decodable {
    let tag_name: String
    let draft: Bool
    let prerelease: Bool
    let assets: [Asset]

    struct Asset: Decodable {
        let name: String
        let browser_download_url: URL
        let digest: String?
        let size: Int

        var sha256: String? {
            guard let digest, digest.hasPrefix("sha256:") else { return nil }
            let hash = String(digest.dropFirst(7))
            return hash.utf8.count == 64 && hash.utf8.allSatisfy {
                (48...57).contains($0) || (97...102).contains($0)
            } ? hash : nil
        }
    }

    func installer(newerThan installedVersion: String) throws -> Asset? {
        guard !draft, !prerelease else { return nil }
        let version = String(tag_name.dropFirst())
        let components = version.split(separator: ".", omittingEmptySubsequences: false)
        guard tag_name.hasPrefix("v"), components.count == 3,
              components.allSatisfy({ !$0.isEmpty && $0.utf8.allSatisfy { (48...57).contains($0) } }) else {
            throw UpdateError.invalidRelease
        }
        guard version.compare(installedVersion, options: .numeric) == .orderedDescending else { return nil }
        let name = "TrafficLab-\(version)-macOS-arm64.dmg"
        let expected = "https://github.com/alzkdpf/TrafficLab/releases/download/\(tag_name)/\(name)"
        guard let asset = assets.first(where: { $0.name == name }),
              asset.browser_download_url.absoluteString == expected,
              asset.sha256 != nil, (1...250_000_000).contains(asset.size) else {
            throw UpdateError.invalidRelease
        }
        return asset
    }
}

enum UpdateError: LocalizedError {
    case invalidRelease, downloadFailed, checksumMismatch

    var errorDescription: String? {
        switch self {
        case .invalidRelease: return L10n.text("No verifiable installer was found in the GitHub release.")
        case .downloadFailed: return L10n.text("Could not download the GitHub update.")
        case .checksumMismatch: return L10n.text("The downloaded DMG did not match the expected size or SHA-256.")
        }
    }
}

@MainActor
final class AppUpdates: ObservableObject {
    @Published var status = ""
    @Published var readyInstaller: URL?
    @Published var showInstallerPrompt = false
    @Published private(set) var busy = false
    private var checkedOnLaunch = false
    private var readyDigest: String?

    func checkOnLaunch() async {
        guard !checkedOnLaunch else { return }
        checkedOnLaunch = true
        await check()
    }

    func check(showResult: Bool = false) async {
        guard !busy else { return }
        busy = true
        defer {
            busy = false
            if showResult { showInstallerPrompt = true }
        }
        status = L10n.text("Checking GitHub for updates…")
        do {
            guard let installed = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String else {
                throw UpdateError.invalidRelease
            }
            let endpoint = URL(string: "https://api.github.com/repos/alzkdpf/TrafficLab/releases/latest")!
            let (data, response) = try await URLSession.shared.data(from: endpoint)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw UpdateError.downloadFailed }
            let release = try JSONDecoder().decode(GitHubUpdate.self, from: data)
            guard let asset = try release.installer(newerThan: installed) else {
                status = L10n.text("You’re up to date · {0}", installed)
                return
            }
            if readyDigest != asset.sha256 || readyInstaller.map({ FileManager.default.fileExists(atPath: $0.path) }) != true {
                status = L10n.text("Downloading the {0} DMG…", release.tag_name)
                readyInstaller = try await Self.download(asset)
                readyDigest = asset.sha256
            }
            status = L10n.text("Update {0} is ready to install.", release.tag_name)
            showInstallerPrompt = true
        } catch {
            status = error.localizedDescription
        }
    }

    func openInstaller() {
        guard let readyInstaller, NSWorkspace.shared.open(readyInstaller) else {
            status = L10n.text("Could not open the update DMG.")
            return
        }
    }

    private nonisolated static func download(_ asset: GitHubUpdate.Asset) async throws -> URL {
        let (temporary, response) = try await URLSession.shared.download(from: asset.browser_download_url)
        defer { try? FileManager.default.removeItem(at: temporary) }
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              response.url?.scheme == "https" else { throw UpdateError.downloadFailed }
        guard try temporary.resourceValues(forKeys: [.fileSizeKey]).fileSize == asset.size else {
            throw UpdateError.checksumMismatch
        }
        let handle = try FileHandle(forReadingFrom: temporary)
        defer { try? handle.close() }
        var hash = SHA256()
        while let block = try handle.read(upToCount: 1_048_576), !block.isEmpty { hash.update(data: block) }
        let hex = hash.finalize().map { String(format: "%02x", $0) }.joined()
        guard hex == asset.sha256 else { throw UpdateError.checksumMismatch }

        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("TrafficLab-Update-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700]
        )
        let installer = directory.appendingPathComponent(asset.name)
        do {
            try FileManager.default.moveItem(at: temporary, to: installer)
            try (installer as NSURL).setResourceValue([
                "LSQuarantineType": "LSQuarantineTypeWebDownload",
                "LSQuarantineAgentName": "TrafficLab",
                "LSQuarantineOriginURL": asset.browser_download_url.absoluteString,
            ], forKey: .quarantinePropertiesKey)
            return installer
        } catch {
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
    }
}
