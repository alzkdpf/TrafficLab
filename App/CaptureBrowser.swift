import AppKit
import Foundation

extension AppModel {
    var captureChromeProfile: URL {
        dataDirectory.appendingPathComponent("capture-chrome-devtools", isDirectory: true)
    }

    func openCaptureBrowser(at url: URL? = nil) {
        guard replayAvailable else { return }
        guard let chrome = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.google.Chrome") else {
            alert = "Google Chrome을 찾을 수 없습니다."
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
                    self?.alert = "캡처용 Chrome을 열 수 없습니다. " + error.localizedDescription
                } else if app != nil {
                    self?.status = "캡처용 Chrome을 열었습니다. 이 창에서 새 요청을 보내세요."
                }
            }
        }
    }
}
