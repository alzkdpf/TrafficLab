import AppKit
import Foundation

enum AssistantClient: String {
    case claude = "Claude"
    case codex = "Codex"

    var bundleID: String {
        self == .claude ? "com.anthropic.claudefordesktop" : "com.openai.codex"
    }
}

extension AppModel {
    func connectAssistant(_ client: AssistantClient, desktop: Bool) async throws -> String {
        let workspace = NSWorkspace.shared
        let app = workspace.urlForApplication(withBundleIdentifier: client.bundleID)
        if desktop && app == nil { throw connectionError("\(client.rawValue) Desktop을 찾을 수 없습니다.") }
        guard let npx = executable("npx") else {
            throw connectionError("Chrome DevTools MCP에 필요한 Node.js와 npx를 찾을 수 없습니다.")
        }
        let servers = [
            "trafficlab": [pythonPath, resource("mcp_server.py").path, "--socket", socketPath],
            "trafficlab-chrome": [pythonPath, resource("chrome_mcp.py").path, captureChromeProfile.path, npx.path],
        ]
        let directory = dataDirectory.appendingPathComponent("assistant", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                               attributes: [.posixPermissions: 0o700])
        let config = directory.appendingPathComponent("mcp.json")

        if client == .codex {
            let embedded = app?.appendingPathComponent("Contents/Resources/codex")
            guard let cli = (desktop ? embedded : executable("codex")) ?? embedded,
                  FileManager.default.isExecutableFile(atPath: cli.path) else {
                throw connectionError("Codex CLI를 찾을 수 없습니다.")
            }
            for name in servers.keys.sorted() {
                try await runRegistration(cli, arguments: ["mcp", "add", name, "--"] + servers[name]!)
            }
            if let app, desktop {
                _ = try await workspace.openApplication(at: app, configuration: .init())
            } else {
                try openTerminal([cli.path], in: directory)
            }
        } else if let app, desktop {
            let url = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("Claude/claude_desktop_config.json")
            try writeMCPConfig(servers, to: url)
            _ = try await workspace.openApplication(at: app, configuration: .init())
        } else {
            guard let cli = executable("claude") else { throw connectionError("Claude Code CLI를 찾을 수 없습니다.") }
            try writeMCPConfig(servers, to: config)
            try openTerminal([cli.path, "--mcp-config", config.path], in: directory)
        }

        return desktop
            ? "\(client.rawValue) 연결 등록 완료 · 실행 중이던 앱은 재시작하면 반영됩니다."
            : "\(client.rawValue) CLI 실행 요청 완료"
    }

    private func executable(_ name: String) -> URL? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let paths = ["\(home)/.local/bin", "\(home)/.volta/bin", "/opt/homebrew/bin", "/usr/local/bin"]
            + (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map(String.init)
        return paths.map { URL(fileURLWithPath: $0).appendingPathComponent(name) }.first {
            FileManager.default.isExecutableFile(atPath: $0.path)
        }
    }

    private func writeMCPConfig(_ servers: [String: [String]], to url: URL) throws {
        var config: [String: Any] = [:]
        if FileManager.default.fileExists(atPath: url.path) {
            guard let saved = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any],
                  saved["mcpServers"] == nil || saved["mcpServers"] is [String: Any] else {
                throw connectionError("기존 MCP 설정의 JSON 구조를 확인하세요.")
            }
            config = saved
        }
        var existing = config["mcpServers"] as? [String: Any] ?? [:]
        for (name, launch) in servers {
            existing[name] = ["command": launch[0], "args": Array(launch.dropFirst())]
        }
        config["mcpServers"] = existing
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: config, options: [.prettyPrinted, .sortedKeys]).write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    private func openTerminal(_ command: [String], in directory: URL) throws {
        func quote(_ value: String) -> String {
            "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
        }
        let work = project?.directory ?? FileManager.default.homeDirectoryForCurrentUser.path
        let script = "#!/bin/sh\ncd \(quote(work)) || exit 1\nexec \(command.map(quote).joined(separator: " "))\n"
        let url = directory.appendingPathComponent("Connect Assistant.command")
        try Data(script.utf8).write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
        guard NSWorkspace.shared.open(url) else { throw connectionError("터미널을 열 수 없습니다.") }
    }

    private func runRegistration(_ executable: URL, arguments: [String]) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let process = Process()
            process.executableURL = executable
            process.arguments = arguments
            process.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            process.terminationHandler = { result in
                if result.terminationStatus == 0 {
                    continuation.resume()
                } else {
                    continuation.resume(throwing: NSError(domain: "TrafficLab.Assistant", code: Int(result.terminationStatus),
                        userInfo: [NSLocalizedDescriptionKey: "Codex MCP 등록에 실패했습니다 (종료 코드 \(result.terminationStatus))."]))
                }
            }
            do { try process.run() } catch { continuation.resume(throwing: error) }
        }
    }

    private func connectionError(_ message: String) -> NSError {
        NSError(domain: "TrafficLab.Assistant", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }
}

enum AssistantDestination {
    case desktop
    case cli
}

struct AssistantConnectionIntent {
    let client: AssistantClient
    let destination: AssistantDestination

    @MainActor
    func perform(using model: AppModel) async throws -> String {
        try await model.connectAssistant(client, desktop: destination == .desktop)
    }
}
