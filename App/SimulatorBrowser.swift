import AppKit
import Foundation
import CFNetwork
import SystemConfiguration

struct SimulatorDevice: Decodable {
    let udid: String
    let name: String
    let state: String
    let isAvailable: Bool
    let deviceTypeIdentifier: String?

    static func preferred(from data: Data) throws -> SimulatorDevice? {
        struct DeviceList: Decodable {
            let devices: [String: [SimulatorDevice]]
        }
        let runtimes = try JSONDecoder().decode(DeviceList.self, from: data).devices
        let devices = runtimes.keys
            .filter { $0.hasPrefix("com.apple.CoreSimulator.SimRuntime.iOS-") }
            .sorted { $0.compare($1, options: .numeric) == .orderedDescending }
            .flatMap { runtimes[$0] ?? [] }
            .filter(\.isAvailable)
        func isPhone(_ device: SimulatorDevice) -> Bool {
            device.deviceTypeIdentifier?.hasPrefix("com.apple.CoreSimulator.SimDeviceType.iPhone-")
                ?? device.name.hasPrefix("iPhone")
        }
        return devices.first { $0.state == "Booted" && isPhone($0) }
            ?? devices.first { $0.state == "Booted" }
            ?? devices.first(where: isPhone)
            ?? devices.first
    }
}

enum SimulatorBrowser {
    static func canUseSystemProxy(for url: URL, port: Int) -> Bool {
        guard let settings = SCDynamicStoreCopyProxies(nil),
              let proxies = CFNetworkCopyProxiesForURL(url as CFURL, settings).takeRetainedValue() as? [[String: Any]],
              let proxy = proxies.first else { return false }
        let type = proxy[kCFProxyTypeKey as String] as? String
        // PAC is evaluated by Safari. The capture check confirms where it actually routed this URL.
        if type == (kCFProxyTypeAutoConfigurationURL as String) ||
            type == (kCFProxyTypeAutoConfigurationJavaScript as String) { return true }
        return ["127.0.0.1", "localhost"].contains(proxy[kCFProxyHostNameKey as String] as? String ?? "")
            && proxy[kCFProxyPortNumberKey as String] as? Int == port
    }

    struct Viewer {
        let url: URL
        let usesLegacyDeviceArgument: Bool
    }

    static func viewer(in developer: URL, fileManager: FileManager = .default) -> Viewer? {
        let apps = [
            Viewer(url: developer.deletingLastPathComponent().appendingPathComponent("Applications/DeviceHub.app"),
                   usesLegacyDeviceArgument: false),
            Viewer(url: developer.appendingPathComponent("Applications/Simulator.app"),
                   usesLegacyDeviceArgument: true)
        ]
        return apps.first { viewer in
            guard let executable = Bundle(url: viewer.url)?.executableURL else { return false }
            return fileManager.isExecutableFile(atPath: executable.path)
        }
    }

    @MainActor
    static func open(_ url: URL? = nil) async throws -> String {
        let workspace = NSWorkspace.shared
        let selectedDirectory = try? await run("/usr/bin/xcode-select", ["-p"])
        let selectedPath = selectedDirectory.map {
            String(decoding: $0, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let candidates = [
            selectedPath.map { URL(fileURLWithPath: $0, isDirectory: true) },
            workspace.urlForApplication(withBundleIdentifier: "com.apple.dt.Xcode")?
                .appendingPathComponent("Contents/Developer", isDirectory: true),
        ].compactMap { $0 }
        guard let developer = candidates.first(where: {
            FileManager.default.isExecutableFile(atPath: $0.appendingPathComponent("usr/bin/simctl").path)
        }) else {
            throw failure(L10n.text("Install and open the full Xcode app, then add an iOS Simulator runtime."))
        }
        guard let viewer = viewer(in: developer) else {
            throw failure(L10n.text("Could not find Device Hub or Simulator in the selected Xcode. Check Xcode’s developer tools."))
        }
        func simctl(_ arguments: [String]) async throws -> Data {
            try await run("/usr/bin/xcrun", ["simctl"] + arguments, developer: developer.path)
        }
        let list = try await simctl(["list", "devices", "available", "--json"])
        guard let device = try SimulatorDevice.preferred(from: list) else {
            throw failure(L10n.text("No iOS Simulator is available. Add an iOS runtime and device in Xcode."))
        }
        if device.state == "Shutdown" {
            _ = try await simctl(["boot", device.udid])
        }
        let config = NSWorkspace.OpenConfiguration()
        if viewer.usesLegacyDeviceArgument {
            config.arguments = ["-CurrentDeviceUDID", device.udid]
        }
        _ = try await workspace.openApplication(at: viewer.url, configuration: config)
        _ = try await simctl(["bootstatus", device.udid])
        if let url { _ = try await simctl(["openurl", device.udid, url.absoluteString]) }
        return device.name
    }

    private static func run(_ path: String, _ arguments: [String], developer: String? = nil) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                let output = Pipe()
                process.executableURL = URL(fileURLWithPath: path)
                process.arguments = arguments
                if let developer {
                    var environment = ProcessInfo.processInfo.environment
                    environment["DEVELOPER_DIR"] = developer
                    process.environment = environment
                }
                process.standardOutput = output
                process.standardError = FileHandle.nullDevice
                do {
                    try process.run()
                    let timeout = DispatchWorkItem { if process.isRunning { process.terminate() } }
                    DispatchQueue.global().asyncAfter(deadline: .now() + 120, execute: timeout)
                    let data = output.fileHandleForReading.readDataToEndOfFile()
                    process.waitUntilExit()
                    timeout.cancel()
                    guard process.terminationStatus == 0 else {
                        throw failure(L10n.text("The Simulator command failed. Check Xcode setup and whether the iOS device has booted."))
                    }
                    continuation.resume(returning: data)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private static func failure(_ message: String) -> NSError {
        NSError(domain: "TrafficLab.Simulator", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }
}
