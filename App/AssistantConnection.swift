import AppKit
import Foundation

enum AssistantClient: String {
    static let defaultPrompt = "Verify my TrafficLab MCP connection. Use TrafficLab app_status and Chrome DevTools list_pages. Report which tools are connected."

    case claude = "Claude"
    case codex = "Codex"

    var bundleID: String {
        self == .claude ? "com.anthropic.claudefordesktop" : "com.openai.codex"
    }

    func desktopURL(prompt: String, projectPath: String?) -> URL? {
        var url = URLComponents()
        switch self {
        case .claude:
            url.scheme = "claude"
            url.host = "claude.ai"
            url.path = "/new"
            url.queryItems = [URLQueryItem(name: "q", value: prompt)]
        case .codex:
            url.scheme = "codex"
            url.host = "threads"
            url.path = "/new"
            url.queryItems = [URLQueryItem(name: "prompt", value: prompt)]
            if let projectPath { url.queryItems?.append(URLQueryItem(name: "path", value: projectPath)) }
        }
        // Desktop handlers may parse query strings as form data, where a bare "+" becomes a space.
        url.percentEncodedQuery = url.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return url.url
    }

}

extension AppModel {
    func connectAssistant(_ client: AssistantClient, desktop: Bool, prompt: String) async throws -> String {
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

        try writeMCPConfig(servers, to: config)
        status = "TrafficLab·Chrome DevTools MCP 응답 확인 중"
        if !(await captureChromeIsReady()) {
            guard await prepareProxyCapture() else {
                throw connectionError("Chrome을 연결하려면 HTTP 프록시 캡처를 시작하세요.")
            }
            openCaptureBrowser()
            for _ in 0..<30 {
                if await captureChromeIsReady() { break }
                try await Task.sleep(for: .milliseconds(250))
            }
            guard await captureChromeIsReady() else {
                throw connectionError("캡처용 Chrome의 DevTools 연결을 찾지 못했습니다.")
            }
        }
        let check = try await runProcess(URL(fileURLWithPath: pythonPath),
                                         arguments: [resource("mcp_pair_check.py").path, config.path])
        guard check.code == 0 else {
            throw connectionError("MCP 응답 확인 실패 · " + check.output.trimmingCharacters(in: .whitespacesAndNewlines))
        }

        if client == .codex {
            let embedded = app?.appendingPathComponent("Contents/Resources/codex")
            guard let cli = (desktop ? embedded : executable("codex")) ?? embedded,
                  FileManager.default.isExecutableFile(atPath: cli.path) else {
                throw connectionError("Codex CLI를 찾을 수 없습니다.")
            }
            for name in servers.keys.sorted() {
                guard let launch = servers[name] else { continue }
                let result = try await runProcess(cli, arguments: ["mcp", "add", name, "--"] + launch)
                guard result.code == 0 else {
                    throw connectionError("Codex MCP 등록 실패 · \(name) (종료 코드 \(result.code))")
                }
            }
            if let app, desktop {
                try await openAssistantDraft(client, app: app, prompt: prompt)
            } else {
                try openTerminal([cli.path, "--", prompt], in: directory, client: client)
            }
        } else if let app, desktop {
            let url = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("Claude/claude_desktop_config.json")
            try writeMCPConfig(servers, to: url)
            try await openAssistantDraft(client, app: app, prompt: prompt)
        } else {
            guard let cli = executable("claude") else { throw connectionError("Claude Code CLI를 찾을 수 없습니다.") }
            try openTerminal([cli.path, "--mcp-config", config.path, "--", prompt], in: directory, client: client)
        }

        return desktop
            ? "MCP 2개 응답 확인 · \(client.rawValue) 프롬프트 열림. 도구가 표시되지 않으면 Desktop을 재시작하세요."
            : "MCP 2개 응답 확인 · \(client.rawValue) CLI에 프롬프트 전달"
    }

    private func openAssistantDraft(_ client: AssistantClient, app: URL, prompt: String) async throws {
        guard let url = client.desktopURL(prompt: prompt, projectPath: project?.directory) else {
            throw connectionError("프롬프트 링크를 만들 수 없습니다.")
        }
        let workspace = NSWorkspace.shared
        if NSRunningApplication.runningApplications(withBundleIdentifier: client.bundleID).isEmpty {
            _ = try await workspace.openApplication(at: app, configuration: .init())
        }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            workspace.open([url], withApplicationAt: app, configuration: .init()) { _, error in
                if let error { continuation.resume(throwing: error) }
                else { continuation.resume() }
            }
        }
    }

    private func captureChromeIsReady() async -> Bool {
        let file = captureChromeProfile.appendingPathComponent("DevToolsActivePort")
        guard let lines = (try? String(contentsOf: file, encoding: .utf8))?.split(whereSeparator: \.isNewline),
              lines.count >= 2, let port = UInt16(lines[0]), port != 0,
              let probe = URL(string: "http://127.0.0.1:\(port)/json/version") else { return false }
        var request = URLRequest(url: probe, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 1)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        guard let (data, _) = try? await URLSession.shared.data(for: request),
              let info = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let endpoint = info["webSocketDebuggerUrl"] as? String,
              URL(string: endpoint)?.path == String(lines[1]) else { return false }
        return true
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

    private func openTerminal(_ command: [String], in directory: URL, client: AssistantClient) throws {
        func quote(_ value: String) -> String {
            "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
        }
        let work = project?.directory ?? FileManager.default.homeDirectoryForCurrentUser.path
        let script = "#!/bin/sh\ncd \(quote(work)) || exit 1\nexec \(command.map(quote).joined(separator: " "))\n"
        let url = directory.appendingPathComponent("Connect \(client.rawValue).command")
        try Data(script.utf8).write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
        guard NSWorkspace.shared.open(url) else { throw connectionError("터미널을 열 수 없습니다.") }
    }

    private func runProcess(_ executable: URL, arguments: [String]) async throws -> (code: Int32, output: String) {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                let output = Pipe()
                process.executableURL = executable
                process.arguments = arguments
                process.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
                process.standardOutput = output
                process.standardError = FileHandle.nullDevice
                do {
                    try process.run()
                    let timer = DispatchWorkItem { if process.isRunning { process.terminate() } }
                    DispatchQueue.global().asyncAfter(deadline: .now() + 90, execute: timer)
                    let bytes = output.fileHandleForReading.readDataToEndOfFile()
                    process.waitUntilExit()
                    timer.cancel()
                    continuation.resume(returning: (process.terminationStatus, String(decoding: bytes, as: UTF8.self)))
                } catch {
                    continuation.resume(throwing: error)
                }
            }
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
    let prompt: String

    @MainActor
    func perform(using model: AppModel) async throws -> String {
        try await model.connectAssistant(client, desktop: destination == .desktop, prompt: prompt)
    }
}
