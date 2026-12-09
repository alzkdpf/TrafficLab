import Testing
import Foundation
@testable import TrafficLab

struct InspectorTests {
    let sample: [String: Any] = [
        "id": "flow-1", "url": "https://api.example.test/orders?q=한글", "method": "POST",
        "status": 503, "timestamp": 1700000000.0, "durationMs": 123.0,
        "httpVersion": "HTTP/2.0", "requestHeaders": [["Content-Type", "application/json"]],
        "responseHeaders": [["Content-Type", "application/json"]],
        "requestBody": "{}", "responseBody": "{\"error\":\"retry\"}",
        "requestBodyTruncated": false, "responseBodyTruncated": false,
        "requestBodyUnavailable": false, "responseBodyUnavailable": false,
        "size": 17, "error": ""
    ]

    @MainActor func isolatedModel() -> AppModel {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        return AppModel(storageDirectory: directory)
    }

    @MainActor func fixture() throws -> AppModel {
        let model = isolatedModel()
        model.flows = [try JSONDecoder().decode(CapturedFlow.self, from: JSONSerialization.data(withJSONObject: sample))]
        return model
    }

    @Test @MainActor func testResponseBodySearchCombinesWithStatusFilter() throws {
        let model = try fixture()
        model.query = "RETRY"
        #expect(model.filtered.map(\.id) == ["flow-1"])
        model.statusFilter = "2xx"
        #expect(model.filtered.isEmpty)
        model.statusFilter = "5xx"
        #expect(model.filtered.map(\.id) == ["flow-1"])
        model.query = "missing-answer"
        #expect(model.filtered.isEmpty)
    }

    @Test func testAssistantDraftLinksPreservePromptAndProjectPath() throws {
        let prompt = "TrafficLab 연결 확인: https://example.test/?a=1&b=2 + 한글"
        let project = "/tmp/Traffic Lab"
        let claudeURL = try #require(AssistantClient.claude.desktopURL(prompt: prompt, projectPath: project))
        let claude = try #require(URLComponents(url: claudeURL, resolvingAgainstBaseURL: false))
        #expect(claude.scheme == "claude")
        #expect(claude.host == "claude.ai")
        #expect(claude.path == "/new")
        #expect(claude.queryItems == [URLQueryItem(name: "q", value: prompt)])
        let codexURL = try #require(AssistantClient.codex.desktopURL(prompt: prompt, projectPath: project))
        let codex = try #require(URLComponents(url: codexURL, resolvingAgainstBaseURL: false))
        #expect(codex.scheme == "codex")
        #expect(codex.host == "threads")
        #expect(codex.path == "/new")
        #expect(codex.queryItems == [URLQueryItem(name: "prompt", value: prompt),
                                    URLQueryItem(name: "path", value: project)])
        #expect(!codexURL.absoluteString.contains("+"))
    }

    @Test func testSystemHostsSwapsOnlyManagedProfileMappings() throws {
        let baseline = "# existing hosts\n127.0.0.1 localhost\n::1 localhost\n192.0.2.1 pinned.example.test\n"
        let first = try SystemHosts.replacingManagedBlock(
            in: baseline, with: "127.0.0.1 localhost\n::1 localhost\n127.0.0.1:3000 app.example.test")
        #expect(first.hasPrefix(baseline))
        #expect(first.contains("127.0.0.1\tapp.example.test"))
        #expect(!first.contains(":3000"))
        let second = try SystemHosts.replacingManagedBlock(
            in: first, with: "192.0.2.2 staging.example.test")
        #expect(second.hasPrefix(baseline))
        #expect(second.contains("192.0.2.2\tstaging.example.test"))
        #expect(!second.contains("app.example.test"))
        #expect(try SystemHosts.replacingManagedBlock(in: second, with: nil) == baseline)
        #expect(throws: (any Error).self) {
            try SystemHosts.replacingManagedBlock(in: baseline, with: "127.0.0.1 pinned.example.test")
        }
    }

    @Test func hostsSwitchUsesVerifiedOnAndOffStatesWithDirectWrites() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let baseline = "127.0.0.1 localhost\n"
        let first = "127.0.0.1 first.example.test"
        let second = "127.0.0.1 second.example.test"
        try Data(baseline.utf8).write(to: file)

        func apply(_ profile: String?) async throws -> String {
            _ = try await SystemHosts.apply(profile: profile, to: file) { original, updated in
                let written = try SystemHosts.writeIfAccessible(to: file, original: original, updated: updated)
                #expect(written)
            }
            return try String(contentsOf: file, encoding: .utf8)
        }

        let firstApplied = try await apply(first)
        #expect(SystemHosts.profileIsApplied(first, in: firstApplied))
        let secondApplied = try await apply(second)
        #expect(!SystemHosts.profileIsApplied(first, in: secondApplied))
        #expect(SystemHosts.profileIsApplied(second, in: secondApplied))
        #expect(!SystemHosts.profileIsApplied(second, in: baseline))
        #expect(try await apply(nil) == baseline)

        #expect(throws: (any Error).self) {
            try SystemHosts.writeIfAccessible(to: file, original: Data(), updated: Data("unexpected".utf8))
        }
        #expect(try String(contentsOf: file, encoding: .utf8) == baseline)
    }

    @Test func systemHostsVerifiesTheFileAfterTheWriterReportsSuccess() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let baseline = Data("127.0.0.1 localhost\n".utf8)
        try baseline.write(to: file)
        let profile = "127.0.0.1 local.example.test"

        await #expect(throws: (any Error).self) {
            try await SystemHosts.apply(profile: profile, to: file) { _, _ in }
        }
        #expect(try Data(contentsOf: file) == baseline)

        let result = try await SystemHosts.apply(profile: profile, to: file) { original, updated in
            #expect(original == baseline)
            try updated.write(to: file, options: .atomic)
        }
        #expect(result == .updated)
        #expect(try String(contentsOf: file, encoding: .utf8).contains("127.0.0.1\tlocal.example.test"))
        let repeated = try await SystemHosts.apply(profile: profile, to: file) { _, _ in
            Issue.record("An already-applied profile should not invoke the writer")
        }
        #expect(repeated == .alreadyApplied)

        try await SystemHosts.apply(profile: nil, to: file) { _, updated in
            try updated.write(to: file, options: .atomic)
        }
        #expect(try Data(contentsOf: file) == baseline)
    }

    @Test func hostsProfileReportsTheInvalidAliasAndAppliesCorrectedAliases() throws {
        let baseline = "127.0.0.1 localhost\n"
        let invalid = "# profile\n\n127.0.0.1 api.example.test alias.example$"
        do {
            _ = try SystemHosts.replacingManagedBlock(in: baseline, with: invalid)
            Issue.record("Expected malformed alias to fail validation")
        } catch {
            #expect(error.localizedDescription.contains("alias.example$"))
            #expect(error.localizedDescription.contains("3"))
        }

        let corrected = "# profile\n\n127.0.0.1 api.example.test ALIAS.example.test."
        let result = try SystemHosts.replacingManagedBlock(in: baseline, with: corrected)
        #expect(result.hasPrefix(baseline))
        #expect(result.contains("127.0.0.1\tapi.example.test"))
        #expect(result.contains("127.0.0.1\talias.example.test"))
        let profile = HostsProfile(name: "Development", contents: corrected)
        #expect(profile.routes["alias.example.test"]?.host == "127.0.0.1")
    }

    @Test func testHostsProfileUsesLocalRoutesAndKeepsItsBrowserURL() {
        let profile = HostsProfile(name: "Development", contents: """
            127.0.0.1:3000 APP.example.test api.example.test # comment
            [::1]:4000 ipv6.example.test
            192.0.2.1 outside.example.test
            127.0.0.1:65536 invalid.example.test
            127.0.0.1 blocked.local
            """, testHost: "api.example.test")
        #expect(Set(profile.routes.keys) == ["app.example.test", "api.example.test", "ipv6.example.test"])
        #expect(profile.routes["app.example.test"]?.port == 3000)
        #expect(profile.routes["ipv6.example.test"]?.host == "::1")
        #expect(profile.testURL?.absoluteString == "https://api.example.test")
    }

    @Test func curlNegotiatesDecodableCompressionAndPreservesRequestData() throws {
        let args = try #require(CapturedFlow.requestArguments(
            url: "https://example.test/?item=1&view=full", method: "POST",
            headers: [["AcCePt-EnCoDiNg", "gzip, deflate, br, zstd"],
                      ["Content-Type", "application/json"], ["Cookie", "[redacted]"],
                      ["@invalid", "ignored"]], body: "{\"note\":\"it's valid\"}"))
        #expect(args.first == "-q")
        #expect(args.contains("--compressed"))
        #expect(!args.contains { $0.lowercased().hasPrefix("accept-encoding:") })
        #expect(args.contains("Content-Type: application/json"))
        #expect(!args.contains { $0.hasPrefix("@") || $0.hasPrefix("Cookie:") })
        #expect(args.suffix(2) == ["--data-raw", "{\"note\":\"it's valid\"}"])
        let head = try #require(CapturedFlow.requestArguments(
            url: "https://example.test/", method: "HEAD", headers: [], body: ""))
        #expect(head.contains("--head"))
        #expect(!head.contains("--request"))
    }

    @Test func testSimulatorSelectsAnAvailableBootedPhone() throws {
        let devices = Data("""
        {"devices":{
            "com.apple.CoreSimulator.SimRuntime.iOS-26-2":[
                {"udid":"new-phone","name":"iPhone","state":"Shutdown","isAvailable":true},
                {"udid":"unavailable","name":"iPhone","state":"Booted","isAvailable":false}
            ],
            "com.apple.CoreSimulator.SimRuntime.iOS-26-1":[
                {"udid":"booted-phone","name":"iPhone","state":"Booted","isAvailable":true}
            ],
            "com.apple.CoreSimulator.SimRuntime.tvOS-26-2":[
                {"udid":"tv","name":"Apple TV","state":"Booted","isAvailable":true}
            ]
        }}
        """.utf8)
        #expect(try SimulatorDevice.preferred(from: devices)?.udid == "booted-phone")
        #expect(try SimulatorDevice.preferred(from: Data(#"{"devices":{}}"#.utf8)) == nil)
    }

    @Test @MainActor func testFragmentedNDJSONAndDeduplication() throws {
        let model = isolatedModel()
        var bytes = Data("TLFLOW ".utf8)
        bytes.append(try JSONSerialization.data(withJSONObject: sample))
        bytes.append(10)
        // Include fragmented UTF-8; decoding must wait for a complete line.
        for b in bytes { model.receive(Data([b])) }
        #expect(model.flows.count == 1)
        #expect(model.flows.first?.status == 503)
        model.receive(bytes)
        #expect(model.flows.count == 1)
    }

    @Test @MainActor func protocolMetadataArrivesThroughCaptureStream() throws {
        let model = isolatedModel()
        func send(_ prefix: String, _ event: [String: Any]) throws {
            var bytes = Data(prefix.utf8)
            bytes.append(try JSONSerialization.data(withJSONObject: event))
            bytes.append(10)
            model.receive(bytes)
        }
        var operation = sample
        operation["graphQLOperations"] = ["FixtureStatus"]
        try send("TLFLOW ", operation)
        model.query = "fixturestatus"
        #expect(model.filtered.map(\.id) == ["flow-1"])

        var handshake = sample
        handshake["id"] = "socket-1"
        handshake["method"] = "GET"
        handshake["status"] = 101
        try send("TLFLOW ", handshake)
        try send("TLWS ", [
            "flowID": "socket-1", "sequence": 1, "timestamp": 1700000000.0,
            "sent": false, "isText": false, "length": 3, "preview": "00 2a ff",
            "truncated": false
        ])
        #expect(model.webSocketFrames.map(\.preview) == ["00 2a ff"])
        #expect(model.webSocketFrames.first?.flowID == "socket-1")
        model.clearCaptureHistory()
        #expect(model.webSocketFrames.isEmpty)
    }

    @Test @MainActor func diskHistoryLoadsDetailsAndPreservesBodySearch() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let model = AppModel(storageDirectory: folder, storeCaptureOnDisk: true)
        let rule = UUID()
        func send(_ event: [String: Any]) throws {
            var bytes = Data("TLFLOW ".utf8)
            bytes.append(try JSONSerialization.data(withJSONObject: event))
            bytes.append(10)
            model.receive(bytes)
        }

        var event = sample
        event["responseBody"] = "테스트 전용 응답"
        event["responseOverrideID"] = rule.uuidString
        try send(event)
        #expect(model.flows.count == 1)
        #expect(model.flows.first?.responseBody == "")
        #expect(model.capturedFlow("flow-1")?.responseBody == "테스트 전용 응답")
        model.query = "전용"
        for _ in 0..<50 {
            if model.filtered.count == 1 { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(model.filtered.map(\.id) == ["flow-1"])
        model.showsOverriddenCalls = true
        model.responseOverrideFilter = rule
        model.selection = "flow-1"
        #expect(model.selectedFlow?.responseBody == "테스트 전용 응답")

        model.query = ""
        event["responseBody"] = "교체된 응답"
        try send(event)
        #expect(model.flows.count == 1)
        #expect(model.selectedFlow?.responseBody == "교체된 응답")
        for format in ["json", "har", "csv"] {
            let url = folder.appendingPathComponent("capture." + format)
            try FlowExporter.write(model.filtered, format: format, to: url, load: model.capturedFlow)
            let saved = try Data(contentsOf: url)
            let expected = try model.exportData(format)
            if format == "csv" {
                #expect(saved == expected)
            } else {
                let actual = try JSONSerialization.jsonObject(with: saved) as? NSObject
                let original = try JSONSerialization.jsonObject(with: expected) as? NSObject
                #expect(actual == original)
            }
        }

        model.clearCaptureHistory()
        #expect(model.flows.isEmpty)
        #expect(model.capturedFlow("flow-1") == nil)
    }

    @Test @MainActor func testCombinedMethodStatusAndSearchFilters() throws {
        let model = try fixture()
        model.query = "API.EXAMPLE"
        model.methodFilter = "POST"; model.statusFilter = "Errors"
        #expect(model.filtered.count == 1)
        model.statusFilter = "2xx"
        #expect(model.filtered.isEmpty)
        model.selectedStatuses = ["2xx", "503"]
        #expect(model.filtered.map(\.status) == [503])
        model.selectedStatuses.remove("503")
        #expect(model.filtered.isEmpty)
        model.statusFilter = "All"; model.methodFilter = "GET"
        #expect(model.filtered.isEmpty)
        model.selection = "flow-1"
        #expect(model.selectedFlow == nil)
    }

    @Test @MainActor func testJSONAndHARExportUseVisibleRows() throws {
        let model = try fixture()
        let json = try JSONSerialization.jsonObject(with: model.exportData("json")) as! [[String: Any]]
        #expect(json.count == 1)
        let har = try JSONSerialization.jsonObject(with: model.exportData("har")) as! [String: Any]
        let log = har["log"] as! [String: Any]
        #expect(log["version"] as? String == "1.2")
        #expect((log["entries"] as! [[String: Any]]).count == 1)
        model.query = "no-match"
        let empty = try JSONSerialization.jsonObject(with: model.exportData("json")) as! [Any]
        #expect(empty.isEmpty)
    }

    @Test @MainActor func testCSVQuotesAndFormulaProtection() throws {
        let model = try fixture()
        let csv = String(decoding: try model.exportData("csv"), as: UTF8.self)
        #expect(csv.hasPrefix("method,url,status,duration_ms,size\r\n"))
        #expect(csv.contains("\"POST\""))
        #expect(csv.contains("\"503\""))
        var unusual = sample
        unusual["method"] = "+1"
        unusual["url"] = "https://example.test/?q=\"quoted\",value"
        model.flows = [try JSONDecoder().decode(CapturedFlow.self, from: JSONSerialization.data(withJSONObject: unusual))]
        let guarded = String(decoding: try model.exportData("csv"), as: UTF8.self)
        #expect(guarded.contains("\"'+1\""))
        #expect(guarded.contains("\"\"quoted\"\""))
    }

    @Test @MainActor func testEngineReadinessIsSeparateFromProcessStart() {
        let model = isolatedModel()
        #expect(!model.engineReady)
        model.receive(Data("engine starting\n".utf8))
        #expect(!model.engineReady)
        model.receive(Data("TLREADY\n".utf8))
        #expect(model.engineReady)
    }
    @Test @MainActor func testMultipleMethodsAndReplayBody() throws {
        let model = try fixture()
        let flow = try #require(model.flows.first)
        model.selectedMethods = ["GET", "POST"]
        #expect(model.filtered.count == 1)
        model.selectedMethods.remove("POST")
        #expect(model.filtered.isEmpty)
        #expect(flow.curlArguments?.suffix(2) == ["--data-raw", "{}"])
        #expect(CapturedFlow.displayBody("{\"a\":1}", pretty: false) == "{\"a\":1}")
        #expect(CapturedFlow.displayBody("{\"a\":1}", pretty: true).contains("\n"))
        #expect(CapturedFlow.displayBody("plain text", pretty: true) == "plain text")
    }

    @Test func replayShowsExactPathAndQuotesProxyArguments() throws {
        var request = sample
        request["url"] = "https://example.test/api%2Fitems/?q=a%20b"
        let flow = try JSONDecoder().decode(CapturedFlow.self, from: JSONSerialization.data(withJSONObject: request))
        #expect(flow.path == "/api%2Fitems/?q=a%20b")
        let command = CapturedFlow.curlCommand(for: [
            "--noproxy", "", "--cacert", "/tmp/TrafficLab's CA.pem"
        ])
        #expect(command == #"curl '--noproxy' '' '--cacert' '/tmp/TrafficLab'\''s CA.pem'"#)
    }
    @Test @MainActor func testCaptureDomainParsing() {
        #expect(AppModel.parseCaptureDomains("WWW.ALPHA.TEST, localhost, www.alpha.test") == ["localhost", "www.alpha.test"])
        #expect(AppModel.parseCaptureDomains("*.alpha.test") == ["*.alpha.test"]
        )
        #expect(AppModel.parseCaptureDomains("www.*.alpha.test") == nil)
        #expect(AppModel.parseCaptureDomains("https://www.alpha.test") == nil)
        #expect(AppModel.parseCaptureDomains("   ") == [])
    }
    @Test @MainActor func testCaptureScopeUpdatesRowsAndSidebarWithoutDiscardingHistory() throws {
        let model = try fixture()
        let hosts = ["www.alpha.test", "www.beta.test", "beta.test", "fakebeta.test"]
        model.flows = try hosts.map { host in
            var entry = sample
            entry["id"] = host
            entry["url"] = "https://\(host)/"
            return try JSONDecoder().decode(CapturedFlow.self, from: JSONSerialization.data(withJSONObject: entry))
        }
        model.captureDomains = "*.alpha.test"
        model.selectDomain("www.alpha.test")
        model.selection = "www.alpha.test"

        model.captureDomains = "beta.test, *.beta.test"

        #expect(model.selectedDomain.isEmpty)
        #expect(model.selection == nil)
        #expect(model.filtered.map(\.host) == ["www.beta.test", "beta.test"])
        #expect(model.domainGroups.map(\.domain) == ["beta.test"])
        #expect(model.flows.count == hosts.count)

        model.captureDomains = ""
        #expect(model.filtered.map(\.host) == hosts)
    }

    @Test @MainActor func testDomainNavigationClearsFiltersAndScopesRows() throws {
        let model = try fixture()
        let original = try #require(model.flows.first)
        var other = sample
        other["id"] = "other"
        other["url"] = "https://www.naver.com/"
        model.flows.append(try JSONDecoder().decode(CapturedFlow.self, from: JSONSerialization.data(withJSONObject: other)))
        model.query = "no match"
        model.selectDomain("www.naver.com")
        #expect(model.filtered.map(\.id) == ["other"])
        model.statusFilter = "3xx"
        #expect(model.filtered.isEmpty)
        model.selectDomain("www.naver.com")
        #expect(model.filtered.map(\.id) == ["other"])
        #expect(model.domainCounts.map(\.host).contains("www.naver.com"))
        model.selectDomain("")
        #expect(model.filtered.map(\.id) == [original.id, "other"])
    }
    @Test @MainActor func testResourceTypesPreferMIMEAndFilterMultipleSelections() throws {
        let model = try fixture()
        func flow(_ id: String, _ url: String, _ mime: String) throws -> CapturedFlow {
            var entry = sample
            entry["id"] = id
            entry["url"] = url
            entry["responseHeaders"] = [["content-type", mime]]
            return try JSONDecoder().decode(CapturedFlow.self, from: JSONSerialization.data(withJSONObject: entry))
        }
        model.flows = try [
            flow("webp", "https://assets.test/a.jpg", "image/webp; charset=utf-8"),
            flow("jpg", "https://assets.test/a.JPEG?rev=2", "application/octet-stream"),
            flow("png", "https://assets.test/dynamic", "image/png"),
            flow("error", "https://assets.test/missing.jpg", "text/html")
        ]
        #expect(model.flows.map(\.resourceType) == ["WEBP", "JPG", "PNG", "HTML"])
        model.selectedTypes = ["WEBP", "JPG"]
        #expect(model.filtered.map(\.id) == ["webp", "jpg"])
        model.selectDomain("assets.test")
        #expect(model.filtered.count == 4)
    }
    @Test @MainActor func testHTTPStatusGroupsAndExactCodes() {
        #expect(AppModel.statusMatches(103, filter: "1xx"))
        #expect(AppModel.statusMatches(304, filter: "304"))
        #expect(!AppModel.statusMatches(302, filter: "304"))
        #expect(AppModel.statusMatches(404, filter: "4xx"))
        #expect(AppModel.statusMatches(503, filter: "5xx"))
        #expect(!AppModel.statusMatches(0, filter: "5xx"))
        #expect(AppModel.statusMatches(0, filter: "0"))
        #expect(!AppModel.validStatusFilter("4xxfoo"))
    }
    @Test @MainActor func testDomainGroupIncludesNestedHosts() throws {
        let model = try fixture()
        model.flows = try ["naver.com", "www.naver.com", "img.news.naver.com", "example.com"].map { host in
            var entry = sample
            entry["id"] = host
            entry["url"] = "https://" + host + "/"
            return try JSONDecoder().decode(CapturedFlow.self, from: JSONSerialization.data(withJSONObject: entry))
        }
        model.selectDomain("naver.com", includeSubdomains: true)
        #expect(model.filtered.count == 3)
        model.selectDomain("www.naver.com")
        #expect(model.filtered.count == 1)
        #expect(DomainGrouping.group(for: "a.example.co.uk") == "example.co.uk")
        #expect(DomainGrouping.group(for: "127.0.0.1") == "127.0.0.1")
    }
    @Test func testCDNCacheEvidenceDoesNotInferHitsFromAge() {
        let evidence = CacheEvidence.read([
            ["cf-cache-status", "DYNAMIC"],
            ["X-Cache", "Hit from cloudfront"],
            ["X-Cache-Remote", "TCP_REFRESH_HIT from edge"],
            ["Age", "120"]
        ])
        #expect(evidence.map(\.provider) == ["Cloudflare", "CloudFront", "Akamai"])
        #expect(evidence.map(\.status) == ["DYNAMIC", "HIT", "REFRESH_HIT"])
        #expect(CacheEvidence.read([["Age", "360"]]).isEmpty)
        #expect(CacheEvidence.read([["X-Cache", "MISS"]]).first?.provider == "CDN")
    }
}

@Test func prettyHTMLIndentsTagsAndPreservesVerbatimContent() {
    let html = #"<html><head><script>const x = '<!--';</script></head><body><img alt="a>b"><pre>  a"# + "\n  b" + "</pre><p>hello &amp; 안녕</p></body></html>"
    let expected = """
    <html>
      <head>
        <script>const x = '<!--';</script>
      </head>
      <body>
        <img alt="a>b">
        <pre>  a
      b</pre>
        <p>hello &amp; 안녕</p>
      </body>
    </html>
    """
    #expect(HTMLBodyFormatter.format(html) == expected)
}

@Test func prettyHTMLPreservesUnclosedVerbatimContent() {
    let html = "<body><script>const x = '<p>';\n"
    #expect(HTMLBodyFormatter.format(html) == "<body>\n  <script>const x = '<p>';\n")
}

@Test func htmlPreviewKeepsCapturedMarkupInsideSandbox() {
    let html = #"</iframe><script>alert("a&b")</script>"#
    let preview = HTMLBodyPreview.document(html)
    #expect(preview.contains("sandbox referrerpolicy"))
    #expect(preview.contains("default-src 'none'"))
    #expect(preview.contains("&lt;/iframe&gt;&lt;script&gt;alert(&quot;a&amp;b&quot;)&lt;/script&gt;"))
    #expect(!preview.contains("<script>"))
}

@Test func assistantConnectionPromptIncludesRegisteredToolNames() {
    let prompt = AssistantClient.connectionPrompt("Check my capture.")
    #expect(prompt.contains("trafficlab's app_status"))
    #expect(prompt.contains("trafficlab-chrome's list_pages"))
    #expect(prompt.hasSuffix("Check my capture."))
}

@Test func githubUpdaterOnlySelectsNewStableReleaseWithTrustedAsset() throws {
    let digest = "sha256:" + String(repeating: "a", count: 64)
    let name = "TrafficLab-0.1.10-macOS-arm64.dmg"
    let url = try #require(URL(string: "https://github.com/alzkdpf/TrafficLab/releases/download/v0.1.10/" + name))
    let asset = GitHubUpdate.Asset(name: name, browser_download_url: url, digest: digest, size: 1000)
    let latest = GitHubUpdate(tag_name: "v0.1.10", draft: false, prerelease: false, assets: [asset])
    #expect(try latest.installer(newerThan: "0.1.9")?.name == name)
    #expect(try latest.installer(newerThan: "0.1.10") == nil)
    #expect(try latest.installer(newerThan: "0.2.0") == nil)

    let preview = GitHubUpdate(tag_name: "v0.1.10", draft: false, prerelease: true, assets: [asset])
    #expect(try preview.installer(newerThan: "0.1.9") == nil)

    let unsigned = GitHubUpdate.Asset(name: name, browser_download_url: url, digest: nil, size: 1000)
    let incomplete = GitHubUpdate(tag_name: "v0.1.10", draft: false, prerelease: false, assets: [unsigned])
    #expect(throws: UpdateError.self) { try incomplete.installer(newerThan: "0.1.9") }
}

extension InspectorTests {
    @Test @MainActor func responseOverrideSeedsEscapedPathWithoutCapturedQueryOrBody() throws {
        var event = sample
        event["url"] = "http://127.0.0.1:3000/items.v1?q=private-fixture"
        let flow = try JSONDecoder().decode(CapturedFlow.self, from: JSONSerialization.data(withJSONObject: event))
        let rule = try #require(ResponseOverride(flow: flow))

        #expect(rule.valid)
        #expect(rule.host == "127.0.0.1")
        #expect(rule.method == "POST")
        #expect(rule.body.isEmpty)
        #expect(!rule.pattern.contains("private-fixture"))
        #expect("/items.v1?q=another".range(of: rule.pattern, options: .regularExpression) != nil)
        #expect("/itemsZv1".range(of: rule.pattern, options: .regularExpression) == nil)
    }
}

@Test func codexDiscoveryPrefersBundleWithExecutableWhenIdentifierIsShared() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }

    func bundle(_ name: String, cliPath: String? = nil) throws -> URL {
        let app = directory.appendingPathComponent(name)
        let resources = app.appendingPathComponent("Contents/Resources")
        try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
        let info = ["CFBundleIdentifier": "com.openai.codex", "CFBundlePackageType": "APPL"]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            .write(to: app.appendingPathComponent("Contents/Info.plist"))
        if let cliPath {
            let binary = resources.appendingPathComponent(cliPath)
            try FileManager.default.createDirectory(at: binary.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("#!/bin/sh\nexit 0\n".utf8).write(to: binary)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: binary.path)
        }
        return app
    }

    let chat = try bundle("ChatGPT.app", cliPath: "codex-cli/bin/codex")
    let codex = try bundle("Codex.app", cliPath: "codex")
    let legacy = try bundle("Legacy.app")
    #expect(AssistantClient.codexDesktop(in: [legacy, codex]) == codex)
    #expect(AssistantClient.codexDesktop(in: [chat, codex]) == chat)
    #expect(AssistantClient.codexDesktop(in: [legacy]) == nil)
}

@Test func appStringsResolveInBothLanguagesAndPreserveArguments() throws {
    let englishURL = try #require(Bundle.module.url(forResource: "en", withExtension: "lproj"))
    let koreanURL = try #require(Bundle.module.url(forResource: "ko", withExtension: "lproj"))
    let english = try #require(Bundle(url: englishURL))
    let korean = try #require(Bundle(url: koreanURL))
    #expect(L10n.text("Start Capture", bundle: english) == "Start Capture")
    #expect(L10n.text("Start Capture", bundle: korean) == "캡처 시작")
    #expect(L10n.text("Exported {0} requests · {1}", 3, "sample", bundle: korean) == "3건 내보냄 · sample")
    #expect(L10n.text("{0} / {1} requests", "{1}", 2, bundle: english) == "{1} / 2 requests")
}

extension InspectorTests {
    @Test @MainActor func mcpResponseOverridesAreLocalAndCanBeDisabled() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = AppModel(storageDirectory: directory)
        var event = sample
        event["url"] = "http://127.0.0.1:3000/test"
        let local = try JSONDecoder().decode(CapturedFlow.self, from: JSONSerialization.data(withJSONObject: event))
        let remote = try JSONDecoder().decode(CapturedFlow.self, from: JSONSerialization.data(withJSONObject: sample))
        model.flows = [remote]
        let args: [String: Any] = [
            "flow_id": local.id, "status": 429, "body": "test response", "content_type": "text/plain",
        ]
        let call: [String: Any] = ["version": 1, "method": "response_override_create", "arguments": args]
        #expect((model.handleBridge(call)["error"] as? [String: String])?["code"] == "TARGET_NOT_LOCAL")

        model.flows = [local]
        let created = try #require(model.handleBridge(call)["result"] as? [String: Any])
        let id = try #require(created["rule_id"] as? String)
        #expect(created["body"] == nil)
        #expect(created["enabled"] as? Bool == true)
        let changed = model.handleBridge([
            "version": 1, "method": "response_override_set_enabled",
            "arguments": ["rule_id": id, "enabled": false],
        ])
        #expect((changed["result"] as? [String: Any])?["enabled"] as? Bool == false)
        let result = model.handleBridge(["version": 1, "method": "response_overrides_list", "arguments": [:]])
        #expect((result["result"] as? [[String: Any]])?.count == 1)
    }
}

extension InspectorTests {
    @Test @MainActor func overrideFilterCombinesWithDomainAndStatusWithoutChangingThem() throws {
        let model = isolatedModel()
        let rule = UUID()
        let otherRule = UUID()

        func flow(_ id: String, host: String, status: Int, rule: UUID?) throws -> CapturedFlow {
            var event = sample
            event["id"] = id
            event["url"] = "https://" + host + "/orders"
            event["status"] = status
            event["responseOverrideID"] = rule?.uuidString
            return try JSONDecoder().decode(CapturedFlow.self, from: JSONSerialization.data(withJSONObject: event))
        }

        model.flows = try [
            flow("original", host: "api.example.test", status: 503, rule: nil),
            flow("first", host: "api.example.test", status: 503, rule: rule),
            flow("second", host: "api.example.test", status: 503, rule: otherRule),
            flow("different-status", host: "api.example.test", status: 200, rule: rule),
            flow("different-domain", host: "other.example.test", status: 503, rule: rule),
        ]
        model.selectDomain("api.example.test")
        model.statusFilter = "503"
        model.query = "orders"
        model.showsOverriddenCalls = true

        #expect(model.filtered.map(\.id) == ["first", "second"])
        #expect(model.filteredWithoutResponseOverrides.map(\.id) == ["original", "first", "second"])
        model.responseOverrideFilter = rule
        #expect(model.filtered.map(\.id) == ["first"])
        model.showsOverriddenCalls = false
        #expect(model.filtered.map(\.id) == ["original", "first", "second"])
        #expect(model.selectedDomain == "api.example.test")
        #expect(model.statusFilter == "503")
        #expect(model.query == "orders")
    }
}

extension InspectorTests {
    @Test func responseOverrideChoicesPreserveOldRulesAndKeepBodiesIndependent() throws {
        let flow = try JSONDecoder().decode(CapturedFlow.self, from: JSONSerialization.data(withJSONObject: sample))
        var rule = try #require(ResponseOverride(flow: flow))
        rule.body = "default body"
        let oldStyle = try JSONEncoder().encode(rule)
        rule = try JSONDecoder().decode(ResponseOverride.self, from: oldStyle)
        #expect(rule.selectedResponse.body == "default body")
        #expect(rule.selectedResponse.enabled)

        rule.addAlternative()
        let alternative = try #require(rule.selectedResponseID)
        rule.selectedResponse.status = 429
        rule.selectedResponse.body = "alternate body"
        rule.selectedResponse.enabled = false
        #expect(rule.valid)
        #expect(rule.body == "default body")

        let restored = try JSONDecoder().decode(ResponseOverride.self, from: JSONEncoder().encode(rule))
        #expect(restored.selectedResponseID == alternative)
        #expect(restored.selectedResponse.body == "alternate body")
        #expect(!restored.selectedResponse.enabled)

        rule.removeSelectedAlternative()
        #expect(rule.selectedResponseID == nil)
        #expect(rule.selectedResponse.body == "default body")
    }
}

extension InspectorTests {
    @Test func responseOverrideOnlySeedsCORSFromMatchingBrowserOrigin() throws {
        var event = sample
        let origin = "https://app.example.test:8443"
        event["requestHeaders"] = [["Origin", origin]]
        event["responseHeaders"] = [["Access-Control-Allow-Origin", origin],
                                    ["Access-Control-Allow-Credentials", "true"]]
        func draft() throws -> ResponseOverride {
            let flow = try JSONDecoder().decode(CapturedFlow.self, from: JSONSerialization.data(withJSONObject: event))
            return try #require(ResponseOverride(flow: flow, bindToOrigin: true))
        }
        let original = try draft()
        #expect(original.corsAllowedOrigin == origin)
        #expect(original.corsAllowsCredentials == true)
        event["responseHeaders"] = [["Access-Control-Allow-Origin", "*"],
                                    ["Access-Control-Allow-Credentials", "true"]]
        let wildcard = try draft()
        #expect(wildcard.corsAllowedOrigin == origin)
        #expect(wildcard.corsAllowsCredentials == false)
        event["responseHeaders"] = [["Access-Control-Allow-Origin", "https://different.example.test"]]
        #expect(try draft().corsAllowedOrigin == nil)
        #expect(!ResponseOverride.validCORSOrigin("*"))
        #expect(!ResponseOverride.validCORSOrigin(origin + "\n"))
        #expect(!ResponseOverride.validCORSOrigin(origin + "/path"))
    }

    @Test @MainActor func desktopOverrideKeepsCapturedHTTPSOriginWithoutHostsProfile() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let model = AppModel(storageDirectory: folder)
        var event = sample
        event["url"] = "https://api.dev.example.test:8443/orders"
        let flow = try JSONDecoder().decode(CapturedFlow.self, from: JSONSerialization.data(withJSONObject: event))
        let draft = try #require(ResponseOverride(flow: flow, bindToOrigin: true))
        #expect(!model.canOverrideResponse(draft.host))
        #expect(draft.capturedOrigin?.scheme == "https")
        #expect(draft.capturedOrigin?.port == 8443)
        model.captureDomains = "other.example.test"
        var disabled = draft
        disabled.enabled = false
        try model.saveDesktopResponseOverride(disabled)
        #expect(model.captureDomains == "other.example.test")

        try model.saveDesktopResponseOverride(draft)
        #expect(AppModel.parseCaptureDomains(model.captureDomains) == ["api.dev.example.test", "other.example.test"])
        #expect(model.responseOverrides.first?.host == "api.dev.example.test")

        model.captureDomains = "*.dev.example.test"
        try model.saveDesktopResponseOverride(draft)
        #expect(model.captureDomains == "*.dev.example.test")

        model.captureDomains = ""
        try model.saveDesktopResponseOverride(draft)
        #expect(model.captureDomains.isEmpty)
        #expect(ResponseOverride(flow: flow)?.capturedOrigin == nil)
    }
}
