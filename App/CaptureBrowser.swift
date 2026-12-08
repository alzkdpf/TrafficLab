import AppKit
import Foundation

extension AppModel {
    var captureChromeProfile: URL {
        dataDirectory.appendingPathComponent("capture-chrome-devtools", isDirectory: true)
    }

    func openCaptureBrowser(at url: URL? = nil) {
        guard replayAvailable else { return }
        guard let chrome = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.google.Chrome") else {
            alert = L10n.text("Could not find Google Chrome.")
            return
        }
        let profile = captureChromeProfile
        do {
            try FileManager.default.createDirectory(at: profile, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
        } catch {
            alert = error.localizedDescription
            return
        }
        let config = NSWorkspace.OpenConfiguration()
        config.createsNewApplicationInstance = true
        config.arguments = [
            "--user-data-dir=" + profile.path,
            "--remote-debugging-address=127.0.0.1",
            "--remote-debugging-port=0",
            "--proxy-server=http://127.0.0.1:" + String(port),
            "--proxy-bypass-list=<-loopback>",
            "--no-first-run",
            "--no-default-browser-check",
            url?.absoluteString ?? "about:blank"
        ]
        NSWorkspace.shared.openApplication(at: chrome, configuration: config) { [weak self] app, error in
            DispatchQueue.main.async {
                if let error {
                    self?.alert = L10n.text("Could not open Capture Chrome. ") + error.localizedDescription
                } else if app != nil {
                    self?.status = L10n.text("Capture Chrome is open. Send a new request from that window.")
                }
            }
        }
    }
}
