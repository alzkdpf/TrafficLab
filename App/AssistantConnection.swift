import AppKit
import CFNetwork
import Foundation

enum AssistantClient: String {
    static let defaultPrompt = "Check the TrafficLab connection and report which tools respond."

    static func connectionPrompt(_ prompt: String) -> String {
        """
        The local MCP servers registered for this session are trafficlab and trafficlab-chrome.
        For a connection check, call trafficlab's app_status and trafficlab-chrome's list_pages.
        If a tool is missing or fails, report its server and tool name. Do not substitute another browser tool.

        \(prompt)
        """
    }

    case claude = "Claude"
    case codex = "Codex"

    var bundleID: String {
        self == .claude ? "com.anthropic.claudefordesktop" : "com.openai.codex"
    }

    static func embeddedCodex(in app: URL) -> URL? {
        ["Contents/Resources/codex-cli/bin/codex", "Contents/Resources/codex"]
            .map { app.appendingPathComponent($0) }
            .first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    static func codexDesktop(in applications: [URL]) -> URL? {
        let matching = applications.filter { Bundle(url: $0)?.bundleIdentifier == Self.codex.bundleID }
        return matching.first { embeddedCodex(in: $0) != nil }
            ?? matching.first { $0.lastPathComponent == "Codex.app" }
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
    func connectAssistant(
        _ client: AssistantClient, desktop: Bool, prompt: String,
        progress: (String) -> Void = { _ in }
    ) async throws -> String {
        guard mcpEnabled else { throw connectionError(L10n.text("Turn on Allow Local MCP Connections.")) }
        startMCP()
        guard mcpIsListening else { throw connectionError(mcpStatus) }
        let workspace = NSWorkspace.shared
        let app: URL?
        if client == .codex {
            let running = NSRunningApplication.runningApplications(withBundleIdentifier: client.bundleID).compactMap(\.bundleURL)
            let standard = FileManager.default.urls(for: .applicationDirectory, in: [.userDomainMask, .localDomainMask])
                .flatMap { directory in ["ChatGPT.app", "Codex.app"].map { directory.appendingPathComponent($0) } }
            app = AssistantClient.codexDesktop(in: running + standard + workspace.urlsForApplications(withBundleIdentifier: client.bundleID))
        } else {
            app = workspace.urlForApplication(withBundleIdentifier: client.bundleID)
        }
        if desktop && app == nil { throw connectionError(L10n.text("Could not find {0} Desktop.", client.rawValue)) }
        let embeddedCodex = app.flatMap { AssistantClient.embeddedCodex(in: $0) }
        let standaloneCodex = executable("codex")
        let codexCLI = desktop ? embeddedCodex ?? standaloneCodex : standaloneCodex ?? embeddedCodex
        if client == .codex && codexCLI == nil {
            throw connectionError(L10n.text("Could not find the Codex executable. Check your Codex Desktop or CLI installation."))
        }
        guard let npx = executable("npx") else {
            throw connectionError(L10n.text("Chrome DevTools MCP requires Node.js and npx."))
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
        let configuration = URLSessionConfiguration.ephemeral
        // DevTools is bound to loopback. A capture or system proxy must not receive its probe.
        configuration.connectionProxyDictionary = [
            kCFNetworkProxiesHTTPEnable as String: 0,
            kCFNetworkProxiesHTTPSEnable as String: 0,
            kCFNetworkProxiesSOCKSEnable as String: 0,
            kCFNetworkProxiesProxyAutoConfigEnable as String: 0,
            kCFNetworkProxiesProxyAutoDiscoveryEnable as String: 0,
        ]
        let loopback = URLSession(configuration: configuration)
        defer { loopback.invalidateAndCancel() }
        progress(L10n.text("Connecting to Capture Chrome…"))
        if !(await captureChromeIsReady(using: loopback)) {
            guard await prepareProxyCapture() else {
                throw connectionError(L10n.text("Start an HTTP proxy capture to connect Chrome."))
            }
            openCaptureBrowser()
            let clock = ContinuousClock()
            let deadline = clock.now + .seconds(20)
            while !(await captureChromeIsReady(using: loopback)) {
                guard clock.now < deadline else {
                    throw connectionError(L10n.text("Could not connect to DevTools in Capture Chrome."))
                }
                try await Task.sleep(for: .milliseconds(250))
            }
        }
        progress(L10n.text("Checking TrafficLab and Chrome DevTools MCP…"))
        let check = try await runProcess(URL(fileURLWithPath: pythonPath),
                                         arguments: [resource("mcp_pair_check.py").path, config.path])
        guard check.code == 0 else {
            throw connectionError(L10n.text("MCP check failed · ") + check.output.trimmingCharacters(in: .whitespacesAndNewlines))
        }

        let prompt = AssistantClient.connectionPrompt(prompt)
        if let cli = codexCLI, client == .codex {
            progress(L10n.text("Registering and verifying Codex MCP servers…"))
            for name in servers.keys.sorted() {
                guard let launch = servers[name] else { continue }
                let result = try await runProcess(cli, arguments: ["mcp", "add", name, "--"] + launch)
                guard result.code == 0 else {
                    throw connectionError(L10n.text("Codex MCP registration failed · {0} (exit code {1})", name, result.code))
                }
                let verification = try await runProcess(cli, arguments: ["mcp", "get", name, "--json"])
                guard verification.code == 0,
                      let configuration = try? JSONDecoder().decode(CodexMCPRegistration.self, from: Data(verification.output.utf8)),
                      configuration.enabled,
                      configuration.transport.command == launch[0],
                      configuration.transport.args == Array(launch.dropFirst()) else {
                    throw connectionError(L10n.text("Could not verify Codex MCP registration · {0}", name))
                }
            }
            if let app, desktop {
                progress(L10n.text("Opening Codex Desktop…"))
                do {
                    try await openAssistantDraft(client, app: app, prompt: prompt)
                } catch {
                    throw connectionError(L10n.text("Codex MCP servers were registered, but macOS could not open the prompt: {0}", error.localizedDescription))
                }
            } else {
                try openTerminal([cli.path, "--", prompt], in: directory, client: client)
            }
        } else if let app, desktop {
            let url = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("Claude/claude_desktop_config.json")
            try writeMCPConfig(servers, to: url)
            try await reloadClaudeIfNeeded(config: url)
            try await openAssistantDraft(client, app: app, prompt: prompt)
        } else {
            guard let cli = executable("claude") else { throw connectionError(L10n.text("Could not find the Claude Code CLI.")) }
            try openTerminal([cli.path, "--mcp-config", config.path, "--", prompt], in: directory, client: client)
        }

        return desktop
            ? L10n.text("Both MCP servers responded · Opened the {0} prompt draft", client.rawValue)
            : L10n.text("Both MCP servers responded · Passed the prompt to the {0} CLI", client.rawValue)
    }

    private func reloadClaudeIfNeeded(config: URL) async throws {
        let modified = try config.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: AssistantClient.claude.bundleID)
        let stale = running.filter { application in
            guard let launched = application.launchDate, let modified else { return true }
            return launched < modified
        }
        guard !stale.isEmpty else { return }

        status = L10n.text("Loading the new MCP settings in Claude Desktop…")
        for application in stale where !application.terminate() {
            throw connectionError(L10n.text("Could not quit Claude Desktop. Save your work and try connecting again."))
        }
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(15)
        while stale.contains(where: { !$0.isTerminated }) {
            guard clock.now < deadline else {
                throw connectionError(L10n.text("Claude Desktop is still running. Quit Claude and connect again."))
            }
            try await Task.sleep(for: .milliseconds(150))
        }
    }

    private func openAssistantDraft(_ client: AssistantClient, app: URL, prompt: String) async throws {
        guard let url = client.desktopURL(prompt: prompt, projectPath: project?.directory) else {
            throw connectionError(L10n.text("Could not create the prompt link."))
        }
        let workspace = NSWorkspace.shared
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: client.bundleID)
        let target = app.resolvingSymlinksInPath().standardizedFileURL
        if !running.contains(where: { $0.bundleURL?.resolvingSymlinksInPath().standardizedFileURL == target }) {
            _ = try await workspace.openApplication(at: app, configuration: .init())
        }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            workspace.open([url], withApplicationAt: app, configuration: .init()) { _, error in
                if let error { continuation.resume(throwing: error) }
                else { continuation.resume() }
            }
        }
    }

    private func captureChromeIsReady(using session: URLSession) async -> Bool {
        let file = captureChromeProfile.appendingPathComponent("DevToolsActivePort")
        guard let lines = (try? String(contentsOf: file, encoding: .utf8))?.split(whereSeparator: \.isNewline),
              lines.count >= 2, let port = UInt16(lines[0]), port != 0,
              let probe = URL(string: "http://127.0.0.1:\(port)/json/version") else { return false }
        var request = URLRequest(url: probe, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 1)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        guard let (data, response) = try? await session.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200, response.url == probe,
              let info = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let endpoint = info["webSocketDebuggerUrl"] as? String,
              URL(string: endpoint)?.path == String(lines[1]) else { return false }
        return true
    }

    private var executablePaths: [String] {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return ["\(home)/.local/bin", "\(home)/.volta/bin", "/opt/homebrew/bin", "/usr/local/bin"]
            + (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map(String.init)
    }

    private func executable(_ name: String) -> URL? {
        executablePaths.map { URL(fileURLWithPath: $0).appendingPathComponent(name) }.first {
            FileManager.default.isExecutableFile(atPath: $0.path)
        }
    }

    private func writeMCPConfig(_ servers: [String: [String]], to url: URL) throws {
        var config: [String: Any] = [:]
        if FileManager.default.fileExists(atPath: url.path) {
            guard let saved = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any],
                  saved["mcpServers"] == nil || saved["mcpServers"] is [String: Any] else {
                throw connectionError(L10n.text("Check the JSON structure of the existing MCP settings."))
            }
            config = saved
        }
        var existing = config["mcpServers"] as? [String: Any] ?? [:]
        var changed = false
        for (name, launch) in servers {
            let entry = existing[name] as? [String: Any]
            let args = Array(launch.dropFirst())
            if entry?["command"] as? String == launch[0], entry?["args"] as? [String] == args { continue }
            existing[name] = ["command": launch[0], "args": args]
            changed = true
        }
        guard changed else { return }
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
        guard NSWorkspace.shared.open(url) else { throw connectionError(L10n.text("Could not open Terminal.")) }
    }

    private func runProcess(_ executable: URL, arguments: [String]) async throws -> (code: Int32, output: String) {
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = ([executable.deletingLastPathComponent().path] + executablePaths + ["/usr/bin", "/bin"])
            .joined(separator: ":")
        return try await withCheckedThrowingContinuation { [environment] continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                let output = Pipe()
                process.executableURL = executable
                process.arguments = arguments
                process.environment = environment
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
    func perform(using model: AppModel, progress: (String) -> Void) async throws -> String {
        try await model.connectAssistant(client, desktop: destination == .desktop, prompt: prompt, progress: progress)
    }
}

private struct CodexMCPRegistration: Decodable {
    struct Transport: Decodable {
        let command: String?
        let args: [String]?
    }

    let enabled: Bool
    let transport: Transport
}
