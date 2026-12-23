import Foundation
import Testing
@testable import PulseCore

/// Claude Code data-source discovery, status classification and dedup.
/// All fixtures are synthetic and live under the package's own `.build/` folder
/// (git-ignored), never in the real home directory or the system temp dir.
@Suite("Claude Code data sources")
struct ClaudeDataSourceTests {

    // MARK: - Fixtures

    private struct Fixture {
        let root: URL
        var home: URL { root.appendingPathComponent("home", isDirectory: true) }
        var noApps: [URL] { [root.appendingPathComponent("no-such/Claude.app")] }

        init() throws {
            let packageRoot = URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent()   // PulseCoreTests
                .deletingLastPathComponent()   // Tests
                .deletingLastPathComponent()   // package root
            root = packageRoot.appendingPathComponent(".build/claude-fixtures/\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: root.appendingPathComponent("home"), withIntermediateDirectories: true)
        }

        func write(_ relative: String, _ text: String) throws {
            let url = root.appendingPathComponent(relative)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.data(using: .utf8)!.write(to: url)
        }

        func mkdir(_ relative: String) throws {
            try FileManager.default.createDirectory(at: root.appendingPathComponent(relative), withIntermediateDirectories: true)
        }

        func cleanUp() { try? FileManager.default.removeItem(at: root) }
    }

    private static func assistantLine(id: String, request: String? = "req_1", ts: String = "2026-12-19T08:00:00Z",
                                      output: Int = 10, sidechain: Bool = false, session: String = "s1") -> String {
        let req = request.map { #","requestId":"\#($0)""# } ?? ""
        return #"{"type":"assistant","timestamp":"\#(ts)","sessionId":"\#(session)","isSidechain":\#(sidechain)\#(req),"cwd":"/proj","message":{"id":"\#(id)","model":"claude-opus-5-5","usage":{"input_tokens":100,"cache_read_input_tokens":50,"cache_creation_input_tokens":30,"cache_creation":{"ephemeral_5m_input_tokens":10,"ephemeral_1h_input_tokens":20},"output_tokens":\#(output)}}}"#
    }

    // MARK: - Discovery & classification

    @Test("Nothing installed: notInstalled, and the hint points to the Desktop opt-in")
    func notInstalled() throws {
        let fx = try Fixture(); defer { fx.cleanUp() }
        let probe = ClaudeSourceDiscovery.probe(env: [:], options: .init(), home: fx.home, desktopApps: fx.noApps)
        #expect(probe.state == .notInstalled)
        let resolved = ClaudeStatusResolver.unavailable(probe: probe, quota: .disabled, options: .init())
        #expect(resolved.status == .disconnected)
        #expect(resolved.message.contains("开启桌面版检测"))
    }

    @Test("CLI config dir without transcripts: noLogs carries the quota reason")
    func noLogs() throws {
        let fx = try Fixture(); defer { fx.cleanUp() }
        try fx.mkdir("home/.claude")
        let probe = ClaudeSourceDiscovery.probe(env: [:], options: .init(), home: fx.home, desktopApps: fx.noApps)
        #expect(probe.state == .noLogs)
        let resolved = ClaudeStatusResolver.unavailable(probe: probe, quota: .httpError(status: 500), options: .init())
        #expect(resolved.status == .disconnected)
        #expect(resolved.message.contains("HTTP 500"))
    }

    @Test("CLI transcripts are found under ~/.claude/projects")
    func cliReady() throws {
        let fx = try Fixture(); defer { fx.cleanUp() }
        try fx.write("home/.claude/projects/-proj/s1.jsonl", Self.assistantLine(id: "msg_1"))
        let probe = ClaudeSourceDiscovery.probe(env: [:], options: .init(), home: fx.home, desktopApps: fx.noApps)
        #expect(probe.state == .ready)
        #expect(probe.jsonlFiles.count == 1)
    }

    @Test("Desktop metadata is never read unless the user opts in")
    func desktopOptIn() throws {
        let fx = try Fixture(); defer { fx.cleanUp() }
        try fx.write("home/Library/Application Support/Claude/claude-code-sessions/acct/org/local_d1.json",
                     #"{"sessionId":"local_d1","cliSessionId":"cli-abc","model":"claude-opus-5-5"}"#)
        let off = ClaudeSourceDiscovery.probe(env: [:], options: .init(detectDesktop: false), home: fx.home, desktopApps: fx.noApps)
        #expect(off.desktopChecked == false)
        #expect(off.desktopSessionCount == 0)
        #expect(off.state == .notInstalled)

        let on = ClaudeSourceDiscovery.probe(env: [:], options: .init(detectDesktop: true), home: fx.home, desktopApps: fx.noApps)
        #expect(on.desktopChecked)
        #expect(on.desktopSessionCount == 1)
        #expect(on.state == .desktopTranscriptsNotFound)
        let resolved = ClaudeStatusResolver.unavailable(probe: on, quota: .noCredential, options: .init(detectDesktop: true))
        #expect(resolved.status == .unsupported)
        #expect(resolved.message.contains("添加日志目录"))
    }

    @Test("Desktop session without a CLI id yet counts as installed, not as missing logs")
    func desktopSessionWithoutCLIID() throws {
        let fx = try Fixture(); defer { fx.cleanUp() }
        try fx.write("home/Library/Application Support/Claude/claude-code-sessions/a/o/local_d2.json", #"{"sessionId":"local_d2"}"#)
        let probe = ClaudeSourceDiscovery.probe(env: [:], options: .init(detectDesktop: true), home: fx.home, desktopApps: fx.noApps)
        #expect(probe.state == .noLogs)
    }

    @Test("A user-added config dir is scanned and matches the Desktop session")
    func extraRootMatchesDesktop() throws {
        let fx = try Fixture(); defer { fx.cleanUp() }
        try fx.write("home/Library/Application Support/Claude/claude-code-sessions/a/o/local_d1.json", #"{"cliSessionId":"cli-abc"}"#)
        try fx.write("desktop-config/projects/-proj/cli-abc.jsonl", Self.assistantLine(id: "msg_9"))
        let options = ClaudeSourceOptions(detectDesktop: true, extraRoots: [fx.root.appendingPathComponent("desktop-config").path])
        let probe = ClaudeSourceDiscovery.probe(env: [:], options: options, home: fx.home, desktopApps: fx.noApps)
        #expect(probe.state == .ready)
        #expect(probe.desktopSessionsWithoutTranscript == 0)
    }

    @Test("CLAUDE_CONFIG_DIR, a symlinked root and an extra root that overlap are scanned once")
    func overlappingRootsScannedOnce() throws {
        let fx = try Fixture(); defer { fx.cleanUp() }
        try fx.write("shared/projects/-proj/s1.jsonl", Self.assistantLine(id: "msg_1"))
        try fx.mkdir("home/.claude")
        try FileManager.default.createSymbolicLink(
            at: fx.home.appendingPathComponent(".claude/projects"),
            withDestinationURL: fx.root.appendingPathComponent("shared/projects"))
        let shared = fx.root.appendingPathComponent("shared").path
        let probe = ClaudeSourceDiscovery.probe(env: ["CLAUDE_CONFIG_DIR": shared], options: .init(extraRoots: [shared]),
                                                home: fx.home, desktopApps: fx.noApps)
        #expect(probe.jsonlFiles.count == 1)
    }

    // MARK: - Usage accounting

    @Test("Resumed-session copies share event ids; sidechain loses; 5m/1h cache writes kept")
    func dedupAcrossFiles() throws {
        let parser = ClaudeJSONLParser()
        let original = [
            Self.assistantLine(id: "msg_1", output: 5),
            Self.assistantLine(id: "msg_1", output: 40),                      // streamed update: largest wins
            Self.assistantLine(id: "msg_2", request: "req_2", sidechain: true)
        ].joined(separator: "\n").data(using: .utf8)!
        let resumed = [
            Self.assistantLine(id: "msg_1", output: 40, session: "s2"),       // history copied into the new session
            Self.assistantLine(id: "msg_2", request: "req_2", sidechain: false, session: "s2")
        ].joined(separator: "\n").data(using: .utf8)!
        let a = parser.parse(data: original, sessionId: "s1")
        let b = parser.parse(data: resumed, sessionId: "s2")
        #expect(a.count == 2)
        #expect(Set(a.map(\.eventId)) == Set(b.map(\.eventId)))   // INSERT OR REPLACE ⇒ counted once
        let first = try #require(a.first { $0.turnId == "msg_1" })
        #expect(first.outputTokens == 40)
        #expect(first.inputTokens == 180)          // 100 + 50 read + 30 write
        #expect(first.cachedInputTokens == 50)
        #expect(first.cacheWriteTokens == 30)
        #expect(first.cacheWrite1hTokens == 20)
        #expect(first.modelId == "claude-opus-5-5")
    }

    // MARK: - Adapter end to end (no network, no credentials)

    private struct NoEnvRunner: CommandRunnerProtocol {
        let keychainValue: String?
        func findExecutable(named name: String, extraDirectories: [String]) -> String? { nil }
        func run(executable: String, arguments: [String], timeoutSeconds: TimeInterval) async throws -> CommandResult {
            CommandResult(exitCode: 1, stdout: Data())
        }
        func readExternalKeychainPassword(service: String, account: String) async -> String? { keychainValue }
        func environmentValue(_ key: String) -> String? { nil }
    }

    private struct FixedHTTP: HTTPClientProtocol {
        let status: Int
        let body: Data
        func send(_ request: PulseHTTPRequest) async throws -> PulseHTTPResponse {
            PulseHTTPResponse(statusCode: status, body: body)
        }
    }

    private func makeStore(_ fx: Fixture, name: String = "pulse") throws -> PulseSQLiteStore {
        try PulseSQLiteStore(databaseURL: fx.root.appendingPathComponent("\(name).sqlite"))
    }

    @Test("Local logs only: normal status, usage ingested, no quota windows invented")
    func adapterLocalOnly() async throws {
        let fx = try Fixture(); defer { fx.cleanUp() }
        try fx.write("home/.claude/projects/-proj/s1.jsonl", Self.assistantLine(id: "msg_1"))
        try fx.write("home/.claude/projects/-proj/s2.jsonl", Self.assistantLine(id: "msg_1", session: "s2"))
        let store = try makeStore(fx)
        let adapter = ClaudeProviderAdapter(store: store, http: FixedHTTP(status: 500, body: Data()),
                                            commandRunner: NoEnvRunner(keychainValue: nil),
                                            autoAuthEnabled: { false }, home: fx.home)
        let result = await adapter.fetchQuota(now: Date())
        #expect(result.status == .normal)
        #expect(result.windows.isEmpty)
        #expect(result.sourceLabel.contains("仅用量统计"))
        #expect(try await store.eventCount() == 1)   // same message in two files counted once
    }

    @Test("Installed, no logs, quota HTTP error: reason is surfaced instead of 'not detected'")
    func adapterHTTPError() async throws {
        let fx = try Fixture(); defer { fx.cleanUp() }
        try fx.mkdir("home/.claude")
        let adapter = ClaudeProviderAdapter(store: try makeStore(fx), http: FixedHTTP(status: 503, body: Data()),
                                            commandRunner: NoEnvRunner(keychainValue: #"{"claudeAiOauth":{"accessToken":"fixture-token"}}"#),
                                            autoAuthEnabled: { true }, home: fx.home)
        let result = await adapter.fetchQuota(now: Date())
        #expect(result.status == .disconnected)
        #expect(result.errorMessage?.contains("HTTP 503") == true)
    }

    @Test("Official quota success is labelled as official; 401 maps to permissionDenied")
    func adapterQuotaOutcomes() async throws {
        let fx = try Fixture(); defer { fx.cleanUp() }
        let body = #"{"five_hour":{"utilization":42,"resets_at":"2099-01-01T00:00:00Z"}}"#.data(using: .utf8)!
        let token = #"{"claudeAiOauth":{"accessToken":"fixture-token"}}"#
        let ok = ClaudeProviderAdapter(store: try makeStore(fx), http: FixedHTTP(status: 200, body: body),
                                       commandRunner: NoEnvRunner(keychainValue: token), autoAuthEnabled: { true }, home: fx.home)
        let r1 = await ok.fetchQuota(now: Date())
        #expect(r1.status == .normal)
        #expect(r1.sourceLabel == "Claude 官方额度")
        #expect(r1.windows.first?.sourceKind == "claude_oauth_api")

        let denied = ClaudeProviderAdapter(store: try makeStore(fx, name: "denied"), http: FixedHTTP(status: 401, body: Data()),
                                           commandRunner: NoEnvRunner(keychainValue: token), autoAuthEnabled: { true }, home: fx.home)
        let r2 = await denied.fetchQuota(now: Date())
        #expect(r2.status == .permissionDenied)
    }

    @Test("Old cached official quota is reported as stale, never as live")
    func adapterStaleCache() async throws {
        let fx = try Fixture(); defer { fx.cleanUp() }
        let store = try makeStore(fx)
        let now = Date()
        let old = AdditionalQuotaMappers.fromClaudeOAuthUsage(
            #"{"five_hour":{"utilization":10,"resets_at":"2099-01-01T00:00:00Z"}}"#.data(using: .utf8)!,
            capturedAt: now.addingTimeInterval(-2 * 3600))
        try await store.insertQuotaSnapshots(old)
        let adapter = ClaudeProviderAdapter(store: store, http: FixedHTTP(status: 500, body: Data()),
                                            commandRunner: NoEnvRunner(keychainValue: nil), autoAuthEnabled: { false }, home: fx.home)
        let result = await adapter.fetchQuota(now: now)
        #expect(result.status == .stale)
        #expect(result.errorMessage?.contains("非实时") == true)
    }

    @Test("Cached quota requires opt-in, matching profile, fresh timestamp and unexpired window")
    func localQuotaCache() async throws {
        let fx = try Fixture(); defer { fx.cleanUp() }
        let now = Date(timeIntervalSince1970: 1700000000)
        let json = #"{"oauthAccount":{"accountUuid":"a"},"cachedUsageUtilization":{"accountUuid":"a","fetchedAtMs":1700000000000,"utilization":{"five_hour":{"utilization":42,"resets_at":"2023-11-15T01:00:00Z"},"seven_day":{"utilization":71,"resets_at":"2023-11-10T00:00:00Z"}}}}"#
        try fx.write("home/.claude.json", json)
        let store = try makeStore(fx)
        func adapter(_ enabled: Bool) -> ClaudeProviderAdapter {
            ClaudeProviderAdapter(store: store, http: FixedHTTP(status: 500, body: Data()),
                commandRunner: NoEnvRunner(keychainValue: nil), autoAuthEnabled: { false },
                sourceOptions: { .init(readUsageCache: enabled) }, home: fx.home)
        }
        let off = await adapter(false).fetchQuota(now: now)
        #expect(off.windows.isEmpty)
        let result = await adapter(true).fetchQuota(now: now)
        #expect(result.windows.count == 1)
        #expect(result.windows.first?.usedPercent == 42)
        #expect(result.windows.first?.sourceKind == "claude_usage_cache")
        let mismatch = json.replacingOccurrences(of: #"{"oauthAccount":{"accountUuid":"a"}"#, with: #"{"oauthAccount":{"accountUuid":"b"}"#)
        #expect(ClaudeUsageCache.windows(data: Data(mismatch.utf8), now: now).isEmpty)
        let later = await adapter(true).fetchQuota(now: now.addingTimeInterval(1801))
        #expect(later.status == .stale && later.windows.first?.usedPercent == 42, "Old readings stay visible, but never as live")
        #expect(ClaudeUsageCache.windows(data: Data(json.utf8), now: now.addingTimeInterval(-1)).isEmpty)
    }

    @Test("StatusLine strips unrelated fields, expires windows and never fabricates missing quota")
    func statusLine() async throws {
        let fx = try Fixture(); defer { fx.cleanUp() }
        let now = Date(timeIntervalSince1970: 1700000000)
        let json = #"{"cwd":"private-path","rate_limits":{"five_hour":{"used_percentage":32.5,"resets_at":1700000060},"seven_day":{"used_percentage":0,"resets_at":1700200000}}}"#
        let text = try ClaudeStatusLine.capture(Data(json.utf8), home: fx.home, now: now)
        #expect(text.contains("67.5%"))
        let data = try Data(contentsOf: ClaudeStatusLine.directory(home: fx.home).appendingPathComponent("quota.json"))
        #expect(!String(decoding: data, as: UTF8.self).contains("private-path"))
        let adapter = ClaudeProviderAdapter(store: try makeStore(fx), http: FixedHTTP(status: 500, body: Data()),
            commandRunner: NoEnvRunner(keychainValue: nil), autoAuthEnabled: { false }, home: fx.home)
        let result = await adapter.fetchQuota(now: now)
        #expect(result.windows.map(\.usedPercent) == [32.5, 0])
        #expect(result.windows.first?.sourceKind == "claude_statusline")
        #expect(ClaudeStatusLine.windows(home: fx.home, now: now.addingTimeInterval(60)).count == 1)
        #expect(ClaudeStatusLine.windows(home: fx.home, now: now.addingTimeInterval(1801)).map(\.windowId) == ["weekly"])
        let invalid = json.replacingOccurrences(of: "32.5", with: "101")
        _ = try ClaudeStatusLine.capture(Data(invalid.utf8), home: fx.home, now: now)
        #expect(ClaudeStatusLine.windows(home: fx.home, now: now).map(\.windowId) == ["weekly"])
        _ = try ClaudeStatusLine.capture(Data("{}".utf8), home: fx.home, now: now)
        #expect(ClaudeStatusLine.windows(home: fx.home, now: now).isEmpty)
    }

    @Test("Desktop history is local, organization scoped and expires without invented resets")
    func desktopQuota() async throws {
        let fx = try Fixture(); defer { fx.cleanUp() }
        let now = Date(timeIntervalSince1970: 1700000000)
        try fx.write("home/.claude.json", #"{"oauthAccount":{"organizationUuid":"org"}}"#)
        try fx.write("home/Library/Application Support/Claude/plan-usage-history.json",
            #"{"version":2,"samples":[{"t":1699999999000,"org":"org","u":{"fh":0,"sd":12}},{"t":1700000000000,"org":"other","u":{"fh":70}}]}"#)
        let adapter = ClaudeProviderAdapter(store: try makeStore(fx), http: FixedHTTP(status: 401, body: Data()),
            commandRunner: NoEnvRunner(keychainValue: #"{"claudeAiOauth":{"accessToken":"fixture-token"}}"#),
            sourceOptions: { .init(readUsageCache: true) }, home: fx.home)
        let local = await adapter.fetchQuota(now: now)
        #expect(local.windows.map(\.usedPercent) == [0, 12])
        #expect(local.windows.allSatisfy { $0.resetsAt == nil && $0.sourceKind == "claude_desktop_history" })
        let old = await adapter.fetchQuota(now: now.addingTimeInterval(1801))
        #expect(old.status == .stale)
        #expect(old.windows.map(\.usedPercent) == [0, 12])
        #expect(old.errorMessage?.contains("非实时") == true)
        let nextWindow = await adapter.fetchQuota(now: now.addingTimeInterval(5 * 3600))
        #expect(nextWindow.windows.map(\.windowId) == ["weekly"], "Five hours on, that window has certainly reset")
    }

    private static func usage(_ fiveHour: Double, reset: String, week: Double, weekReset: String) -> Data {
        Data(#"{"five_hour":{"utilization":\#(fiveHour),"resets_at":"\#(reset)"},"seven_day":{"utilization":\#(week),"resets_at":"\#(weekReset)"}}"#.utf8)
    }

    @Test("A newer desktop record beats an older API snapshot and keeps the weekly reset time")
    func newestReadingWins() async throws {
        let fx = try Fixture(); defer { fx.cleanUp() }
        let now = PulseDateHelpers.parseISO8601("2026-12-23T01:00:00Z")!
        func desktop(_ hoursAgo: Double, _ session: Int, _ week: Int) throws {
            let t = Int(now.addingTimeInterval(-hoursAgo * 3600).timeIntervalSince1970 * 1000)
            try fx.write("home/.claude.json", #"{"oauthAccount":{"organizationUuid":"org"}}"#)
            try fx.write("home/Library/Application Support/Claude/plan-usage-history.json",
                         #"{"version":2,"samples":[{"t":\#(t),"org":"org","u":{"fh":\#(session),"sd":\#(week)}}]}"#)
        }
        let store = try makeStore(fx)
        try await store.insertQuotaSnapshots(AdditionalQuotaMappers.fromClaudeOAuthUsage(
            Self.usage(11, reset: "2026-12-21T17:00:00Z", week: 12, weekReset: "2026-12-23T14:00:00Z"), capturedAt: now.addingTimeInterval(-27 * 3600)))
        let adapter = ClaudeProviderAdapter(store: store, http: FixedHTTP(status: 500, body: Data()), commandRunner: NoEnvRunner(keychainValue: nil),
                                            autoAuthEnabled: { false }, sourceOptions: { .init(readUsageCache: true) }, home: fx.home)
        try desktop(0.9, 8, 30)
        let result = await adapter.fetchQuota(now: now)
        #expect(result.windows.map(\.usedPercent) == [8, 30])
        #expect(result.windows.first?.resetsAt == nil, "The earlier five-hour window is over, so its reset time says nothing")
        #expect(result.windows.last?.resetsAt == PulseDateHelpers.parseISO8601("2026-12-23T14:00:00Z"))
        #expect(result.status == .stale && result.pacesItself)

        // The view model keeps one account per tool, so mixed sources must not look like two accounts.
        _ = try ClaudeStatusLine.capture(Data(#"{"rate_limits":{"five_hour":{"used_percentage":9,"resets_at":\#(Int(now.timeIntervalSince1970) + 9000)}}}"#.utf8),
                                         home: fx.home, now: now.addingTimeInterval(-60))
        let mixed = await adapter.fetchQuota(now: now)
        #expect(Set(mixed.windows.map(\.sourceKind)) == ["claude_statusline", "claude_desktop_history"])
        let shown = ProviderQuotaState(provider: .claude, health: .init(provider: .claude, status: mixed.status, sourceLabel: mixed.sourceLabel), windows: mixed.windows)
        #expect(shown.displayWindows.map(\.usedPercent) == [9, 30])
        try FileManager.default.removeItem(at: ClaudeStatusLine.directory(home: fx.home))

        try desktop(0.9, 8, 3)
        let other = await adapter.fetchQuota(now: now)
        #expect(other.windows.last?.usedPercent == 3)
        #expect(other.windows.last?.resetsAt == nil, "Less used than before means it is not the same window")
    }

    private actor CountingHTTP: HTTPClientProtocol {
        private(set) var calls = 0
        private var replies: [(Int, Data)]
        init(_ replies: [(Int, Data)]) { self.replies = replies }
        func send(_ request: PulseHTTPRequest) async throws -> PulseHTTPResponse {
            calls += 1
            let reply = replies.count > 1 ? replies.removeFirst() : replies[0]
            return PulseHTTPResponse(statusCode: reply.0, body: reply.1)
        }
    }

    @Test("Online queries are not held back by local records, and a refused login is not asked twice")
    func onlineQueries() async throws {
        let fx = try Fixture(); defer { fx.cleanUp() }
        let now = PulseDateHelpers.parseISO8601("2026-12-23T01:00:00Z")!
        let line = #"{"rate_limits":{"five_hour":{"used_percentage":10,"resets_at":\#(Int(now.timeIntervalSince1970) + 9000)}}}"#
        _ = try ClaudeStatusLine.capture(Data(line.utf8), home: fx.home, now: now.addingTimeInterval(-600))
        let live = Self.usage(25, reset: "2026-12-23T03:30:00Z", week: 40, weekReset: "2026-12-27T00:00:00Z")
        let http = CountingHTTP([(200, live), (401, Data())])
        let token = #"{"claudeAiOauth":{"accessToken":"fixture-token","expiresAt":\#(Int(now.timeIntervalSince1970 + 7200) * 1000)}}"#
        let adapter = ClaudeProviderAdapter(store: try makeStore(fx), http: http, commandRunner: NoEnvRunner(keychainValue: token),
                                            autoAuthEnabled: { true }, home: fx.home)
        let first = await adapter.fetchQuota(now: now)
        #expect(first.windows.first?.usedPercent == 25, "A ten-minute-old local record must not hide the server's answer")
        _ = await adapter.fetchQuota(now: now.addingTimeInterval(30))
        #expect(await http.calls == 1, "At most one request a minute")

        let refused = await adapter.fetchQuota(now: now.addingTimeInterval(70))
        #expect(await http.calls == 2)
        #expect(refused.windows.first?.usedPercent == 10 && refused.status == .normal, "Falls back to what is known")
        _ = await adapter.fetchQuota(now: now.addingTimeInterval(200))
        #expect(await http.calls == 2)
        let expired = await adapter.fetchQuota(now: now.addingTimeInterval(7300))
        #expect(await http.calls == 2, "An expired login is never sent")
        #expect(expired.diagnosticsDetail?.contains("过期") == true)
    }

    @Test("Showing an old reading does not slow down the next local refresh")
    func staleReadingsKeepTheirPace() async {
        let coordinator = RefreshCoordinator()
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        var result = ProviderFetchResult(provider: .claude, status: .stale, sourceLabel: "")
        result.pacesItself = true
        for i in 0..<5 {
            let t = t0.addingTimeInterval(Double(i) * 60)
            #expect(await coordinator.claimRefresh(.claude, now: t, force: false))
            let health = await coordinator.completeRefresh(.claude, result: result, interval: 60, now: t)
            #expect(health.status == .stale)
        }
    }
}
