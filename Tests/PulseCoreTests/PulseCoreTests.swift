import Foundation
import SQLite3
import Testing
@testable import PulseCore
@testable import PulseWidgetShared

/// Holds the databases of one test run. They stay open until the end, so the folder is removed when the run exits.
let testFolder: URL = {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("pulse-tests-\(UUID().uuidString)")
    try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    atexit { try? FileManager.default.removeItem(at: testFolder) }
    return url
}()

@Suite("PulseCore Verification Suite")
struct PulseCoreTests {
    @Test("Filtering totals, all sessions, series, provider heatmap and selected exports agree")
    func regression250Scope() async throws {
        let store = try PulseSQLiteStore(databaseURL: makeTempDBURL())
        let now = Date()
        let key = PulseDateHelpers.localDayString(from: now)
        var events = [UsageEvent]()
        for i in 0...180 {
            events.append(UsageEvent(eventId: "u\(i)", provider: i == 180 ? .deepseek : .codex, accountHash: "x", sourceKind: "test",
                sessionId: "s\(i)", projectPath: i == 180 ? "/b/same" : "/a/same", modelId: "m\(i % 9)", timestamp: now, localDay: key, localHour: 12,
                inputTokens: 100, cachedInputTokens: 0, outputTokens: 1, totalTokens: 101))
        }
        let lo = now.addingTimeInterval(-60), hi = now.addingTimeInterval(60)
        try await store.upsertUsageEvents(events)
        let engine = AnalyticsEngine(pricing: PricingEngine.loadDefault())
        let report = try await engine.buildReport(store: store, startDate: lo, endDate: hi, isHourly: false, projectGroups: [], subscriptions: [], projectID: "path:/a/same")
        #expect(report.sessions.count == 180)
        #expect(report.buckets.first?.totalTokens == 18180)
        #expect(report.stackedByModel.reduce(0) { $0 + $1.tokens } == report.cost.totalTokens)
        #expect(report.stackedByModel.count == 6)
        let days = try await store.fetchDailyTotals(since: lo, provider: .deepseek)
        #expect(days.first?.eventCount == 1)
        let match = UsageSelection(provider: .codex, bucketID: key + " 12:00", query: "same", projectID: "path:/a/same", sessionIDs: ["codex:s2"])
        let csv = try await store.exportCSV(from: lo, to: hi, selection: match)
        let lines = String(decoding: csv, as: UTF8.self).split(separator: "\n")
        #expect(lines.count == 2)
        #expect(lines.last?.hasPrefix("u2,codex,") == true)
        let json = try await store.exportJSON(from: lo, to: hi, selection: match)
        #expect(!String(decoding: json, as: UTF8.self).contains("/b/same"))
    }

    @Test("Old accounts never flag the latest quota as expired")
    func regression250Accounts() {
        let now = Date()
        func snap(_ account: String, _ secs: Double) -> QuotaWindowSnapshot {
            QuotaWindowSnapshot(provider: .codex, accountHash: account, poolId: "codex", poolName: "Codex",
                windowId: "session", windowLabel: "5h", remainingPercent: 20, resetsAt: now.addingTimeInterval(secs+10),
                sourceKind: "test", capturedAt: now.addingTimeInterval(secs))
        }
        let status = ProviderQuotaState(provider: .codex, health: .init(provider: .codex, status: .normal, sourceLabel: "test"),
                                        windows: [snap("old",-40),snap("new",0),snap("new",-30)])
        #expect(status.windows.count == 1)
        #expect(status.windows.first?.accountHash == "new")
        #expect(!status.requiresConfirmation(at: now))
        #expect(status.requiresConfirmation(at: now.addingTimeInterval(11)))
        #expect(PulseDateHelpers.percentNumber(0.3) == "<1")
        #expect(PulseDateHelpers.percentNumber(0) == "0")
    }


    @Test("Codex cards are account-wide, not duplicated in periods, and expire independently")
    func resetCardsAcrossPeriods() async throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let usage = Data(#"{"rate_limit_reset_credits":{"available_count":"4"},"rate_limit":{"primary_window":{"used_percent":25},"secondary_window":{"used_percent":7}},"additional_rate_limits":[{"limit_name":"Spark","rate_limit":{"primary_window":{"used_percent":95}}}]}"#.utf8)
        let detail = Data(#"{"available_count":4,"credits":[{"status":"redeemed","expires_at":1800000011},{"expires_at":"2027-01-15T08:01:30.000Z"},{"expires_at":1800000060000},{"status":"available","expires_at":1800000030},{"status":"available"}]}"#.utf8)
        let windows = CodexQuotaMapper.fromWhamUsage(usageData: usage, resetCreditsData: detail, headers: [:], accountHash: "a", capturedAt: now)
        #expect(windows.count == 3)
        #expect(windows.last?.resetsAvailableCount == nil)
        let store = try PulseSQLiteStore(databaseURL: makeTempDBURL())
        try await store.insertQuotaSnapshots(windows)
        let restored = try await store.fetchLatestQuotaSnapshots(for: .codex)
        let state = ProviderQuotaState(provider: .codex, health: .init(provider: .codex, status: .normal, sourceLabel: ""), windows: restored)
        let cards = try #require(state.resetCardWindow)
        #expect(cards.resetsAvailableCount == 4)
        #expect(cards.resetExpirations == [30.0,60,90].map { now.addingTimeInterval($0) })
        #expect(cards.activeResets(at: now.addingTimeInterval(30)).availableCount == 3)
        #expect(cards.activeResets(at: now.addingTimeInterval(30)).nextExpiration == now.addingTimeInterval(60))
        #expect(cards.activeResets(at: now.addingTimeInterval(91)).availableCount == 1)
        #expect(cards.activeResets(at: now.addingTimeInterval(91)).nextExpiration == nil)
        #expect(try await store.fetchLatestQuotaSnapshots(for: .codex, sourceKind: "codex_local_log").isEmpty)
        #expect(try await store.fetchLatestQuotaSnapshots(for: .codex, sourceKind: "codex_wham_api").count == 3)
    }

    @Test("Explicit zero is distinct from unavailable and stale lists don't supply dates")
    func resetCardCountsAndMismatches() throws {
        for invalid in ["null","-1","true","0.7","2147483648"] {
            let data = Data("{\"available_count\":\(invalid)}".utf8)
            #expect(CodexResetCards.parse(data) == nil)
        }
        let detail = Data(#"{"available_count":1,"credits":[{"expires_at":1800000060}]}"#.utf8)
        for n in [0,2] {
            let usage = Data(#"{"rate_limit_reset_credits":{"available_count":\#(n)},"rate_limit":{"primary_window":{"used_percent":25}}}"#.utf8)
            let window = try #require(CodexQuotaMapper.fromWhamUsage(usageData: usage, resetCreditsData: detail, headers: [:], accountHash: "a", capturedAt: Date()).first)
            #expect(window.resetsAvailableCount == n)
            #expect(window.resetExpirations.isEmpty)
            #expect(window.nextResetExpiry == nil)
        }
        let usage = Data(#"{"rate_limit":{"primary_window":{"used_percent":25}}}"#.utf8)
        let missing = CodexQuotaMapper.fromWhamUsage(usageData: usage, resetCreditsData: nil, headers: [:], accountHash: "a", capturedAt: Date())
        #expect(missing.first?.resetsAvailableCount == nil)
        #expect(CompactCountdown.text(until: Date(timeIntervalSince1970: 3600), from: Date(timeIntervalSince1970: 0)) == "1h")
    }

    @Test("Only read card details when useful, back off after failure, and invalidate on balance changes")
    func readOnlyCardQueries() async throws {
        struct Credentials: CredentialStoreProtocol {
            func readSecret(account: String) -> String? { "fixture" }
            func writeSecret(_ value: String, account: String) -> Bool { Issue.record("Unexpected credential change"); return false }
            func deleteSecret(account: String) -> Bool { Issue.record("Unexpected credential deletion"); return false }
        }
        actor Web: HTTPClientProtocol {
            var balance = 0
            var requests = 0
            var details = 0
            var fail = false
            func configure(_ n: Int, fail: Bool = false) { balance = n; self.fail = fail }
            func send(_ request: PulseHTTPRequest) async throws -> PulseHTTPResponse {
                requests += 1
                #expect(request.method == "GET")
                #expect(request.body == nil)
                #expect(request.url.host == "chatgpt.com")
                if request.url.path == "/backend-api/wham/usage" {
                    return .init(statusCode: 200, body: Data(#"{"rate_limit":{"primary_window":{"used_percent":20}},"rate_limit_reset_credits":{"available_count":\#(balance)}}"#.utf8))
                }
                #expect(request.url.path == "/backend-api/wham/rate-limit-reset-credits")
                details += 1
                if fail { return .init(statusCode: 503) }
                let dates = Array(repeating: ["expires_at": 1800050000], count: balance)
                return .init(statusCode: 200, body: try JSONSerialization.data(withJSONObject: ["available_count":balance, "credits":dates]))
            }
        }
        let web = Web()
        let store = try PulseSQLiteStore(databaseURL: makeTempDBURL())
        let offline = CodexProviderAdapter(store: store, sessionRoots: [], http: web, credentials: Credentials(), onlineEnabled: { false })
        let now = Date(timeIntervalSince1970: 1800000000)
        _ = await offline.fetchQuota(now: now)
        #expect(await web.requests == 0)
        let adapter = CodexProviderAdapter(store: store, sessionRoots: [], http: web, credentials: Credentials())
        let zero = await adapter.fetchQuota(now: now)
        #expect(zero.windows.first?.resetsAvailableCount == 0)
        #expect(await web.details == 0)
        await web.configure(1)
        let first = await adapter.fetchQuota(now: now.addingTimeInterval(60))
        #expect(first.windows.first?.resetExpirations.count == 1)
        _ = await adapter.fetchQuota(now: now.addingTimeInterval(120))
        #expect(await web.details == 1)
        await web.configure(2, fail: true)
        let changed = await adapter.fetchQuota(now: now.addingTimeInterval(180))
        #expect(changed.windows.first?.resetsAvailableCount == 2)
        #expect(changed.windows.first?.nextResetExpiry == nil)
        _ = await adapter.fetchQuota(now: now.addingTimeInterval(240))
        #expect(await web.details == 2)
        await web.configure(2)
        let restored = await adapter.fetchQuota(now: now.addingTimeInterval(481))
        #expect(restored.windows.first?.resetExpirations.count == 2)
        #expect(await web.details == 3)
        await web.configure(2, fail: true)
        let outage = await adapter.fetchQuota(now: now.addingTimeInterval(4090))
        #expect(outage.windows.first?.resetExpirations.count == 2)
        #expect(await web.details == 4)
        await web.configure(0)
        let cleared = await adapter.fetchQuota(now: now.addingTimeInterval(4160))
        #expect(cleared.windows.first?.resetsAvailableCount == 0)
        #expect(cleared.windows.first?.nextResetExpiry == nil)
        #expect(await web.details == 4)
    }

    private func makeTempDBURL() -> URL {
        let dir = testFolder.appendingPathComponent(UUID().uuidString)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("pulse.sqlite")
    }

    private func makeLocalCalendar() -> Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
        return cal
    }

    @Test("Codex TUR deduplication, nested tokens, and empty pool filtering")
    func codexTURDedupAndNestedTokensAndRateLimits() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("codex-tur-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let file = dir.appendingPathComponent("rollout-2026-12-19T10-00-00-11111111-1111-1111-1111-111111111111.jsonl")
        let lines = [
            #"{"timestamp":"2026-12-19T02:00:00Z","type":"session_meta","payload":{"session_id":"s1","cwd":"/proj/apex44-v44","creator_account_id":"acct-abc"}}"#,
            #"{"timestamp":"2026-12-19T02:00:01Z","type":"turn_context","payload":{"model":"gpt-6.3-astra","cwd":"/proj/apex44-v44"}}"#,
            #"{"timestamp":"2026-12-19T02:00:02Z","ordinal":1,"type":"token_usage_record","payload":{"session_id":"s1","response_id":"resp_1","model":"gpt-6.3-astra","usage":{"input_tokens":1000,"cached_input_tokens":600,"cache_write_input_tokens":0,"output_tokens":200,"reasoning_output_tokens":50,"total_tokens":1200}}}"#,
            #"{"timestamp":"2026-12-19T02:00:02Z","ordinal":2,"type":"token_usage_record","payload":{"session_id":"s1","response_id":"resp_1","model":"gpt-6.3-astra","usage":{"input_tokens":1000,"cached_input_tokens":600,"cache_write_input_tokens":0,"output_tokens":200,"reasoning_output_tokens":50,"total_tokens":1200}}}"#,
            #"{"timestamp":"2026-12-19T02:00:03Z","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":999999,"cached_input_tokens":0,"output_tokens":9999,"total_tokens":1009998},"last_token_usage":{"input_tokens":999999,"cached_input_tokens":0,"output_tokens":9999,"total_tokens":1009998}},"rate_limits":{"limit_id":"codex","plan_type":"plus","primary":{"used_percent":45,"window_minutes":300,"resets_at":1797692297},"secondary":{"used_percent":35,"window_minutes":10080,"resets_at":1798176535},"credits":{"has_credits":false,"balance":"0"}}}}"#,
            #"{"timestamp":"2026-12-19T02:00:04Z","type":"event_msg","payload":{"type":"token_count","rate_limits":{"limit_id":"premium","plan_type":"plus"}}}"#
        ].joined(separator: "\n") + "\n"
        try lines.write(to: file, atomically: true, encoding: .utf8)

        let store = try PulseSQLiteStore(databaseURL: makeTempDBURL())
        let parser = CodexJSONLParser(calendar: makeLocalCalendar())
        let batch = try #require(try parser.parseFile(at: file, previousCursor: nil))
        #expect(batch.foundTUR)
        #expect(batch.events.count == 2)
        #expect(batch.quotaSnapshots.count == 2)

        try await store.upsertUsageEvents(batch.events)
        let count = try await store.eventCount()
        #expect(count == 1)
        let evs = try await store.fetchUsageEvents(from: Date(timeIntervalSince1970: 0), to: Date(timeIntervalSince1970: 2_000_000_000))
        #expect(evs.first?.totalTokens == 1200)
        #expect(evs.first?.freshInputTokens == 400)
        #expect(evs.first?.reasoningOutputTokens == 50)
        #expect(evs.first?.accountHash != "acct-abc")
    }

    @Test("Codex interleaved token_count fallback ignores total_token_usage counter jumps")
    func codexInterleavedTokenCountFallback() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("codex-tc-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let file = dir.appendingPathComponent("rollout-2026-12-14T13-39-46-22222222-2222-2222-2222-222222222222.jsonl")
        let lines = [
            #"{"timestamp":"2026-12-14T05:00:00Z","type":"session_meta","payload":{"session_id":"s2","cwd":"/proj/test"}}"#,
            #"{"timestamp":"2026-12-14T05:00:01Z","type":"turn_context","payload":{"model":"gpt-6.2-sol"}}"#,
            #"{"timestamp":"2026-12-14T05:00:02Z","ordinal":1,"type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":77000000,"cached_input_tokens":0,"output_tokens":0,"total_tokens":77000000},"last_token_usage":{"input_tokens":900,"cached_input_tokens":500,"output_tokens":100,"total_tokens":1000}}}}"#,
            #"{"timestamp":"2026-12-14T05:00:03Z","ordinal":2,"type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":46000000,"cached_input_tokens":0,"output_tokens":0,"total_tokens":46000000},"last_token_usage":{"input_tokens":1800,"cached_input_tokens":1000,"output_tokens":200,"total_tokens":2000}}}}"#,
            #"{"timestamp":"2026-12-14T05:00:04Z","ordinal":3,"type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":77003000,"cached_input_tokens":0,"output_tokens":0,"total_tokens":77003000},"last_token_usage":{"input_tokens":2700,"cached_input_tokens":2000,"output_tokens":300,"total_tokens":3000}}}}"#
        ].joined(separator: "\n") + "\n"
        try lines.write(to: file, atomically: true, encoding: .utf8)

        let parser = CodexJSONLParser(calendar: makeLocalCalendar())
        let batch = try #require(try parser.parseFile(at: file, previousCursor: nil))
        #expect(!batch.foundTUR)
        #expect(batch.events.reduce(0) { $0 + $1.totalTokens } == 6000)
    }

    @Test("Codex incremental partial line, truncation reset, and .jsonl vs .zst dedup")
    func codexIncrementalPartialLineAndTruncationAndLogicalDedup() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("codex-inc-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let file = dir.appendingPathComponent("rollout-2026-12-19T11-00-00-33333333-3333-3333-3333-333333333333.jsonl")
        let part1 = #"{"timestamp":"2026-12-19T03:00:00Z","type":"session_meta","payload":{"session_id":"s3","cwd":"/proj/a"}}"# + "\n"
            + #"{"timestamp":"2026-12-19T03:00:01Z","type":"token_usage_record","payload":{"session_id":"s3","response_id":"r1","model":"gpt-6.3-astra","usage":{"input_tokens":100,"cached_input_tokens":0,"output_tokens":50,"total_tokens":150}}}"# + "\n"
            + #"{"timestamp":"2026-12-19T03:00:02Z","type":"token_usage_record","payload":{"session_id":"s3","response_id":"r2""#
        try part1.write(to: file, atomically: true, encoding: .utf8)

        let parser = CodexJSONLParser(calendar: makeLocalCalendar())
        let b1 = try #require(try parser.parseFile(at: file, previousCursor: nil))
        #expect(b1.events.count == 1)
        #expect(b1.events[0].totalTokens == 150)

        // Append in-place via FileHandle to preserve inode (matching real Codex rollout writes)
        let tail = Data((#","model":"gpt-6.3-astra","usage":{"input_tokens":200,"cached_input_tokens":0,"output_tokens":100,"total_tokens":300}}}"# + "\n").utf8)
        let fh = try FileHandle(forWritingTo: file)
        try fh.seekToEnd()
        try fh.write(contentsOf: tail)
        try fh.close()
        let b2 = try #require(try parser.parseFile(at: file, previousCursor: b1.updatedCursor))
        #expect(b2.events.count == 1)
        #expect(b2.events[0].totalTokens == 300)
        #expect(!b2.didResetFile)

        // Truncate in-place via FileHandle -> parser detects size < byteOffset & resets to 0
        let truncated = Data((#"{"timestamp":"2026-12-19T03:05:00Z","type":"token_usage_record","payload":{"session_id":"s3","response_id":"r_new","model":"gpt-6.3-astra","usage":{"input_tokens":50,"cached_input_tokens":0,"output_tokens":10,"total_tokens":60}}}"# + "\n").utf8)
        let fh2 = try FileHandle(forWritingTo: file)
        try fh2.truncate(atOffset: 0)
        try fh2.write(contentsOf: truncated)
        try fh2.close()
        let b3 = try #require(try parser.parseFile(at: file, previousCursor: b2.updatedCursor))
        #expect(b3.didResetFile)
        #expect(b3.events.count == 1)
        #expect(b3.events[0].eventId == "codex:resp:r_new")

        // Atomic replace (new inode) -> parser detects file rotation & re-parses from 0
        let rotated = #"{"timestamp":"2026-12-19T03:06:00Z","type":"token_usage_record","payload":{"session_id":"s3","response_id":"r_rot","model":"gpt-6.3-astra","usage":{"input_tokens":80,"cached_input_tokens":0,"output_tokens":20,"total_tokens":100}}}"# + "\n"
        try rotated.write(to: file, atomically: true, encoding: .utf8)
        let b4 = try #require(try parser.parseFile(at: file, previousCursor: b3.updatedCursor))
        #expect(b4.didResetFile)
        #expect(b4.events.count == 1)
        #expect(b4.events[0].eventId == "codex:resp:r_rot")

        let zstSibling = dir.appendingPathComponent("rollout-2026-12-19T11-00-00-33333333-3333-3333-3333-333333333333.jsonl.zst")
        try Data([0x28, 0xB5, 0x2F, 0xFD]).write(to: zstSibling)
        let discovered = CodexJSONLParser.discoverRolloutFiles(in: [dir])
        #expect(discovered.count == 1)
        #expect(discovered[0].pathExtension == "jsonl")
    }

    @Test("Pricing resolves Helium aliases, effective dates, long context, peak/off-peak, and custom overrides")
    func pricingMatrix() {
        let engine = PricingEngine.loadDefault()

        for model in ["gemini-helium", "gemini-4-helium", "gemini-4-helium-xhigh", "google/gemini-helium-minimal"] {
            let ev = UsageEvent(
                eventId: "t-\(model)", provider: .antigravity, accountHash: "h", sourceKind: "agy", sessionId: "s",
                modelId: model, timestamp: PulseDateHelpers.parseISO8601("2026-12-19T10:00:00Z")!,
                localDay: "2026-12-19", localHour: 18, inputTokens: 1_000_000, cachedInputTokens: 0,
                outputTokens: 1_000_000, totalTokens: 2_000_000, reasoningIncludedInOutput: false
            )
            let priced = engine.estimateCost(for: ev)
            #expect(priced.isPriced)
            #expect(abs(priced.estimatedUSD - 9.0) < 0.0001)
        }

        let carbonNov = UsageEvent(
            eventId: "c1", provider: .gemini, accountHash: "h", sourceKind: "g", sessionId: "s",
            modelId: "gemini-4-carbon", timestamp: PulseDateHelpers.parseISO8601("2026-11-30T12:00:00Z")!,
            localDay: "2026-11-30", localHour: 20, inputTokens: 1_000_000, cachedInputTokens: 0,
            outputTokens: 1_000_000, totalTokens: 2_000_000, reasoningIncludedInOutput: false
        )
        let carbonDec = UsageEvent(
            eventId: "c2", provider: .gemini, accountHash: "h", sourceKind: "g", sessionId: "s",
            modelId: "gemini-4-carbon", timestamp: PulseDateHelpers.parseISO8601("2026-12-01T12:00:00Z")!,
            localDay: "2026-12-01", localHour: 20, inputTokens: 1_000_000, cachedInputTokens: 0,
            outputTokens: 1_000_000, totalTokens: 2_000_000, reasoningIncludedInOutput: false
        )
        #expect(abs(engine.estimateCost(for: carbonNov).estimatedUSD - 12.0) < 0.0001)
        #expect(abs(engine.estimateCost(for: carbonDec).estimatedUSD - 24.0) < 0.0001)

        let astraLong = UsageEvent(
            eventId: "a1", provider: .codex, accountHash: "h", sourceKind: "codex_tur", sessionId: "s",
            modelId: "gpt-6.3-astra", timestamp: PulseDateHelpers.parseISO8601("2026-12-19T10:00:00Z")!,
            localDay: "2026-12-19", localHour: 18, inputTokens: 300_000, cachedInputTokens: 0,
            outputTokens: 100_000, reasoningOutputTokens: 50_000, totalTokens: 400_000, reasoningIncludedInOutput: true
        )
        let astraRes = engine.estimateCost(for: astraLong)
        #expect(astraRes.usedLongContextTier)
        #expect(abs(astraRes.estimatedUSD - 10.8) < 0.0001)

        #expect(!PricingEngine.isDeepSeekOffPeak(at: PulseDateHelpers.parseISO8601("2026-12-14T02:00:00Z")!))
        #expect(PricingEngine.isDeepSeekOffPeak(at: PulseDateHelpers.parseISO8601("2026-12-14T12:00:00Z")!))
        #expect(PricingEngine.isDeepSeekOffPeak(at: PulseDateHelpers.parseISO8601("2026-12-19T02:00:00Z")!))

        let reviewEv = UsageEvent(
            eventId: "r1", provider: .codex, accountHash: "h", sourceKind: "codex_tur", sessionId: "s",
            modelId: "codex-auto-review", timestamp: PulseDateHelpers.parseISO8601("2026-12-19T02:00:00Z")!,
            localDay: "2026-12-19", localHour: 10, inputTokens: 1_000_000, cachedInputTokens: 0,
            outputTokens: 0, totalTokens: 1_000_000, reasoningIncludedInOutput: true
        )
        #expect(!engine.estimateCost(for: reviewEv).isPriced)

        var customEngine = engine
        customEngine.customRules = [
            CustomPricingRecord(modelPattern: "codex-auto-review", inputPerMTok: 1.0, outputPerMTok: 5.0, cacheReadPerMTok: 0.1, effectiveDate: "2026-12-01", sourceNote: "测试自定义")
        ]
        let customRes = customEngine.estimateCost(for: reviewEv)
        #expect(customRes.isPriced)
        #expect(abs(customRes.estimatedUSD - 1.0) < 0.0001)
    }

    @Test("Cross-midnight natural day, APEX44 grouping, unclassified bucket, and cost separation")
    func aggregationAndGrouping() {
        let cal = makeLocalCalendar()
        let pricing = PricingEngine.loadDefault()
        let analytics = AnalyticsEngine(pricing: pricing, calendar: cal)

        let tBeforeMidnight = PulseDateHelpers.parseISO8601("2026-12-18T15:59:50Z")!
        let tAfterMidnight = PulseDateHelpers.parseISO8601("2026-12-18T16:00:10Z")!

        let events = [
            UsageEvent(eventId: "e1", provider: .codex, accountHash: "h", sourceKind: "codex_tur", sessionId: "s1",
                       projectPath: "/Users/x/apex44-rc20", modelId: "gpt-6.3-astra", timestamp: tBeforeMidnight,
                       localDay: PulseDateHelpers.localDayString(from: tBeforeMidnight, calendar: cal),
                       localHour: PulseDateHelpers.localHour(from: tBeforeMidnight, calendar: cal),
                       inputTokens: 1000, cachedInputTokens: 0, outputTokens: 0, totalTokens: 1000),
            UsageEvent(eventId: "e2", provider: .codex, accountHash: "h", sourceKind: "codex_tur", sessionId: "s2",
                       projectPath: "/Users/x/apex44-v44", modelId: "gpt-6.3-astra", timestamp: tAfterMidnight,
                       localDay: PulseDateHelpers.localDayString(from: tAfterMidnight, calendar: cal),
                       localHour: PulseDateHelpers.localHour(from: tAfterMidnight, calendar: cal),
                       inputTokens: 2000, cachedInputTokens: 0, outputTokens: 0, totalTokens: 2000),
            UsageEvent(eventId: "e3", provider: .codex, accountHash: "h", sourceKind: "codex_tur", sessionId: "s3",
                       projectPath: nil, modelId: "codex-auto-review", timestamp: tAfterMidnight,
                       localDay: PulseDateHelpers.localDayString(from: tAfterMidnight, calendar: cal),
                       localHour: PulseDateHelpers.localHour(from: tAfterMidnight, calendar: cal),
                       inputTokens: 500, cachedInputTokens: 0, outputTokens: 0, totalTokens: 500),
            UsageEvent(eventId: "e4", provider: .deepseek, accountHash: "h", sourceKind: "api", sessionId: "s4",
                       projectPath: "/Users/x/other", modelId: "deepseek-v4.1-flash", timestamp: tAfterMidnight,
                       localDay: PulseDateHelpers.localDayString(from: tAfterMidnight, calendar: cal),
                       localHour: PulseDateHelpers.localHour(from: tAfterMidnight, calendar: cal),
                       inputTokens: 1000, cachedInputTokens: 0, outputTokens: 0, totalTokens: 1000, actualCostUSD: 0.25, isAPIBilled: true)
        ]

        let groups = [ProjectGroup(id: "g-apex", displayName: "APEX44", paths: ["/Users/x/apex44-rc20", "/Users/x/apex44-v44"])]
        let subs = [SubscriptionConfig(provider: .codex, planName: "Plus", monthlyAmount: 20, currency: .USD, enabled: true)]
        let report = analytics.buildReport(events: events, startDate: tBeforeMidnight, endDate: tAfterMidnight.addingTimeInterval(60), isHourly: false, projectGroups: groups, subscriptions: subs)

        #expect(report.buckets.count == 2)
        #expect(report.projects.first { $0.displayName == "APEX44" }?.totalTokens == 3000)
        #expect(report.projects.first { $0.isUnclassified }?.totalTokens == 500)
        #expect(abs(report.cost.actualAPIBillUSD - 0.25) < 0.0001)
        #expect(abs(report.cost.fixedSubscriptionMonthlyUSD - 20.0) < 0.0001)
        #expect(report.cost.unpricedModels == ["codex-auto-review"])
        #expect(report.cost.unpricedTokens == 500)

        let drilled = analytics.buildReport(events: events, startDate: tBeforeMidnight, endDate: tAfterMidnight.addingTimeInterval(60), isHourly: false, projectGroups: groups, subscriptions: subs, selectedBucketId: "2026-12-19")
        #expect(drilled.cost.totalTokens == 3500)
    }

    @Test("Antigravity non-averaged pools, missing reset time, alert dedup, and recovery guard")
    func antigravityAndAlerts() async throws {
        let json = """
        {
          "command": {
            "name": "usage",
            "data": {
              "groups": [
                {
                  "id": "gemini",
                  "displayName": "Gemini",
                  "buckets": [
                    {"id": "gemini-5h", "remaining_fraction": 0.42, "reset_time": "2026-12-19T16:00:00Z"},
                    {"id": "gemini-weekly", "remaining_fraction": 1.0, "reset_time": "1970-01-01T00:00:00Z"}
                  ]
                },
                {
                  "id": "3p",
                  "displayName": "Claude Pool",
                  "buckets": [
                    {"id": "3p-5h", "remaining_fraction": 0.0, "reset_time": "2026-12-19T15:00:00Z"},
                    {"id": "invalid-bucket"}
                  ]
                }
              ]
            }
          }
        }
        """.data(using: .utf8)!

        let now = PulseDateHelpers.parseISO8601("2026-12-19T10:00:00Z")!
        let windows = AntigravityQuotaMapper.fromOfficialCLIJSON(json, capturedAt: now)
        #expect(windows.count == 3)
        #expect(windows.first { $0.poolId == "gemini" && $0.windowId == "session" }?.remainingPercent == 42.0)
        #expect(windows.first { $0.poolId == "gemini" && $0.windowId == "weekly" }?.resetsAt == nil)
        #expect(windows.first { $0.poolId == "3p" && $0.windowId == "session" }?.remainingPercent == 0.0)

        let store = try PulseSQLiteStore(databaseURL: makeTempDBURL())
        let engine = QuotaAlertEngine()

        let offAlerts = await engine.evaluate(snapshots: windows, config: .defaultOff, isOnline: true, isStale: false, store: store, now: now)
        #expect(offAlerts.isEmpty)

        let cfg = AlertsConfig(enabled: true, low20Enabled: true, low5Enabled: true, resetRecoveryEnabled: true)
        #expect(await engine.evaluate(snapshots: windows, config: cfg, isOnline: false, isStale: false, store: store, now: now).isEmpty)
        #expect(await engine.evaluate(snapshots: windows, config: cfg, isOnline: true, isStale: true, store: store, now: now).isEmpty)

        let first = await engine.evaluate(snapshots: windows, config: cfg, isOnline: true, isStale: false, store: store, now: now)
        #expect(first.count == 1)
        #expect(first[0].kind == "low5")

        let second = await engine.evaluate(snapshots: windows, config: cfg, isOnline: true, isStale: false, store: store, now: now)
        #expect(second.isEmpty)

        let recoveredSnap = QuotaWindowSnapshot(
            provider: .antigravity, accountHash: "default", poolId: "3p", poolName: "Claude / 第三方池",
            windowId: "session", windowLabel: "5 小时窗口", remainingPercent: 100.0,
            resetsAt: now.addingTimeInterval(5 * 3600 + 3600), sourceKind: "antigravity_official_cli",
            capturedAt: now.addingTimeInterval(600)
        )
        let recAlerts = await engine.evaluate(snapshots: [recoveredSnap], config: cfg, isOnline: true, isStale: false, store: store, now: now.addingTimeInterval(600))
        #expect(recAlerts.count == 1)
        #expect(recAlerts[0].kind == "recovery")
    }

    @Test("RefreshCoordinator marks stale after 2 missed refreshes, honors Retry-After, handles 401")
    func refreshCoordinatorPolicy() async {
        let coord = RefreshCoordinator()
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)

        await coord.beginRefresh(.codex, now: t0)
        let ok = await coord.completeRefresh(.codex, result: ProviderFetchResult(provider: .codex, status: .normal, sourceLabel: "test"), interval: 60, now: t0)
        #expect(ok.status == .normal)

        let t1 = t0.addingTimeInterval(60)
        await coord.beginRefresh(.codex, now: t1)
        let miss1 = await coord.completeRefresh(.codex, result: ProviderFetchResult(provider: .codex, status: .stale, sourceLabel: "test", retryAfter: t1.addingTimeInterval(180)), interval: 60, now: t1)
        #expect(miss1.missedRefreshes == 1)
        #expect(miss1.status == .normal)
        #expect(!(await coord.canRefresh(.codex, now: t1.addingTimeInterval(60), force: false)))

        let t2 = t1.addingTimeInterval(180)
        await coord.beginRefresh(.codex, now: t2)
        let miss2 = await coord.completeRefresh(.codex, result: ProviderFetchResult(provider: .codex, status: .stale, sourceLabel: "test"), interval: 60, now: t2)
        #expect(miss2.missedRefreshes == 2)
        #expect(miss2.status == .stale)

        await coord.beginRefresh(.commandCode, now: t2)
        let revoked = await coord.completeRefresh(.commandCode, result: ProviderFetchResult(provider: .commandCode, status: .permissionDenied, sourceLabel: "api", errorMessage: "401"), interval: 60, now: t2)
        #expect(revoked.status == .permissionDenied)
    }

    @Test("Live read-only Codex ingestion matches baseline and never doubles on replay")
    func liveCodexReadOnlyIngestionAndIdempotency() async throws {
        let roots = CodexJSONLParser.defaultSessionRoots()
        let discovered = CodexJSONLParser.discoverRolloutFiles(in: roots)
        guard !discovered.isEmpty else { return }

        // Another process can append to a rollout between the two passes. Freeze the
        // input in a private temporary directory so a real append is not a replay failure.
        let fm = FileManager.default
        let frozen = fm.temporaryDirectory.appendingPathComponent("PulseReplay-" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: frozen, withIntermediateDirectories: false,
                               attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: frozen) }
        for (index, url) in discovered.enumerated() {
            let dir = frozen.appendingPathComponent(String(index), isDirectory: true)
            try fm.createDirectory(at: dir, withIntermediateDirectories: false)
            try fm.copyItem(at: url, to: dir.appendingPathComponent(url.lastPathComponent))
        }
        let store = try PulseSQLiteStore(databaseURL: frozen.appendingPathComponent("replay.sqlite"))
        let adapter = CodexProviderAdapter(store: store, sessionRoots: [frozen])

        let run1 = await adapter.syncLocalSessions()
        let count1 = try await store.eventCount()
        let range = PulseDateHelpers.dateRange(for: .days30)
        let evs1 = try await store.fetchUsageEvents(from: range.start, to: range.end)
        let sum1 = evs1.reduce(Int64(0)) { $0 + $1.totalTokens }

        let run2 = await adapter.syncLocalSessions()
        let count2 = try await store.eventCount()
        let evs2 = try await store.fetchUsageEvents(from: range.start, to: range.end)
        let sum2 = evs2.reduce(Int64(0)) { $0 + $1.totalTokens }

        #expect(run1.filesDiscovered > 0)
        #expect(run2.filesParsed == 0)
        #expect(count1 == count2)
        #expect(sum1 == sum2)
        #expect(sum1 > 100_000_000)
    }

    @Test("Antigravity inclusive input and Claude partial/final message-ID deduplication")
    func antigravityTranscriptAndClaudeDedup() {
        let agyJSONL = [
            #"{"timestamp":"2026-12-19T08:00:00Z","type":"PLANNER_RESPONSE","step_id":"s1","model":"gemini-4-helium","usage":{"input_tokens":1000,"cache_read_tokens":500,"output_tokens":200}}"#,
            #"{"timestamp":"2026-12-19T08:01:00Z","type":"CHECKPOINT","step_id":"s2","model":"gemini-4-neon","usage":{"input_tokens":400,"cache_read_tokens":100,"output_tokens":50}}"#
        ].joined(separator: "\n").data(using: .utf8)!
        let agyEvents = AntigravityTranscriptParser(calendar: makeLocalCalendar()).parseTranscript(data: agyJSONL, sessionId: "agy-1")
        #expect(agyEvents.count == 2)
        #expect(agyEvents[0].inputTokens == 1500) // inclusive = 1000 + 500
        #expect(agyEvents[0].cachedInputTokens == 500)
        #expect(agyEvents[0].totalTokens == 1700)

        let claudeJSONL = [
            #"{"timestamp":"2026-12-19T08:00:00Z","type":"assistant","cwd":"/proj/c","message":{"id":"msg_1","model":"claude-opus-5-5","usage":{"input_tokens":100,"cache_read_input_tokens":50,"cache_creation_input_tokens":20,"output_tokens":10}}}"#,
            #"{"timestamp":"2026-12-19T08:00:02Z","type":"assistant","cwd":"/proj/c","message":{"id":"msg_1","model":"claude-opus-5-5","usage":{"input_tokens":100,"cache_read_input_tokens":50,"cache_creation_input_tokens":20,"output_tokens":80}}}"#
        ].joined(separator: "\n").data(using: .utf8)!
        let claudeEvents = ClaudeJSONLParser(calendar: makeLocalCalendar()).parse(data: claudeJSONL, sessionId: "cl-1")
        #expect(claudeEvents.count == 1)
        #expect(claudeEvents[0].outputTokens == 80) // final largest snapshot wins!
        #expect(claudeEvents[0].inputTokens == 170) // 100 + 50 + 20
        #expect(claudeEvents[0].totalTokens == 250)
    }

    @Test("APIKeyQuotaAdapter handles HTTP 200, 401/403 revocation, and 429 Retry-After")
    func apiKeyAdapterHTTPStatuses() async {
        struct MockCreds: CredentialStoreProtocol {
            let key: String?
            func readSecret(account: String) -> String? { key }
            func writeSecret(_ value: String, account: String) -> Bool { true }
            func deleteSecret(account: String) -> Bool { true }
        }
        struct MockHTTP: HTTPClientProtocol {
            let response: PulseHTTPResponse
            func send(_ request: PulseHTTPRequest) async throws -> PulseHTTPResponse { response }
        }

        let now = Date(timeIntervalSince1970: 1_800_000_000)

        // DeepSeek 200
        let dsBody = #"{"balance_infos":[{"currency":"CNY","total_balance":"72.00"}]}"#.data(using: .utf8)!
        let dsOk = APIKeyQuotaAdapter(
            providerID: .deepseek, credentialAccount: "ds",
            url: URL(string: "https://api.deepseek.com/user/balance")!,
            sourceLabel: "DeepSeek", http: MockHTTP(response: PulseHTTPResponse(statusCode: 200, body: dsBody)),
            credentials: MockCreds(key: "mock-key"), mapper: AdditionalQuotaMappers.fromDeepSeekBalance
        )
        let r1 = await dsOk.fetchQuota(now: now)
        #expect(r1.status == .normal)
        #expect(r1.windows.first?.creditsRemaining == 72.0)

        // Token Harbor 200
        let thBody = #"{"remaining_percent":64,"reset_at":"2026-12-20T00:00:00Z"}"#.data(using: .utf8)!
        let thOk = APIKeyQuotaAdapter(
            providerID: .tokenHarbor, credentialAccount: "th",
            url: URL(string: "https://tokenharbor.ai/api/cli/free-tier")!,
            sourceLabel: "Token Harbor", http: MockHTTP(response: PulseHTTPResponse(statusCode: 200, body: thBody)),
            credentials: MockCreds(key: "mock-key"), mapper: AdditionalQuotaMappers.fromTokenHarborFreeTier
        )
        let r2 = await thOk.fetchQuota(now: now)
        #expect(r2.status == .normal)
        #expect(r2.windows.first?.remainingPercent == 64.0)

        // CommandCode 401 -> permissionDenied
        let cc401 = APIKeyQuotaAdapter(
            providerID: .commandCode, credentialAccount: "cc",
            url: URL(string: "https://api.commandcode.ai/alpha/billing/credits")!,
            sourceLabel: "Command Code", http: MockHTTP(response: PulseHTTPResponse(statusCode: 401)),
            credentials: MockCreds(key: "mock-key"), mapper: AdditionalQuotaMappers.fromCommandCodeCredits
        )
        #expect((await cc401.fetchQuota(now: now)).status == .permissionDenied)

        // 429 with Retry-After -> stale + parsed retryAfter
        let cc429 = APIKeyQuotaAdapter(
            providerID: .commandCode, credentialAccount: "cc",
            url: URL(string: "https://api.commandcode.ai/alpha/billing/credits")!,
            sourceLabel: "Command Code", http: MockHTTP(response: PulseHTTPResponse(statusCode: 429, headers: ["Retry-After": "120"])),
            credentials: MockCreds(key: "mock-key"), mapper: AdditionalQuotaMappers.fromCommandCodeCredits
        )
        let r429 = await cc429.fetchQuota(now: now)
        #expect(r429.status == .stale)
        #expect(r429.retryAfter == now.addingTimeInterval(120))
    }

    @Test("Store exports JSON/CSV and clears all Pulse data cleanly")
    func storeExportAndClearData() async throws {
        let store = try PulseSQLiteStore(databaseURL: makeTempDBURL())
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        try await store.upsertUsageEvents([
            UsageEvent(eventId: "exp-1", provider: .codex, accountHash: "h1", sourceKind: "codex_tur",
                       sessionId: "s1", projectPath: "/proj/p1", modelId: "gpt-6.3-astra", timestamp: now,
                       localDay: "2027-01-15", localHour: 12, inputTokens: 100, cachedInputTokens: 20,
                       outputTokens: 30, totalTokens: 130)
        ])
        let json = try await store.exportJSON(from: now.addingTimeInterval(-60), to: now.addingTimeInterval(60))
        let csv = try await store.exportCSV(from: now.addingTimeInterval(-60), to: now.addingTimeInterval(60))
        #expect(String(data: json, encoding: .utf8)?.contains("exp-1") == true)
        #expect(String(data: csv, encoding: .utf8)?.contains("exp-1,codex") == true)

        try await store.clearAllPulseData()
        #expect(try await store.eventCount() == 0)
        #expect(try await store.cursorCount() == 0)
    }

    @Test("Streaming parser skips multi-MB irrelevant lines and handles chunked zst streams")
    func streamingParserOversizedSkipAndChunkedZst() throws {
        struct ChunkedMockZstd: ZstdDecompressing {
            let data: Data
            let chunkSize: Int
            func streamChunks(url: URL, onChunk: (UnsafeBufferPointer<UInt8>) -> Void) throws {
                data.withUnsafeBytes { raw in
                    guard let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
                    var offset = 0
                    while offset < raw.count {
                        let len = min(chunkSize, raw.count - offset)
                        onChunk(UnsafeBufferPointer(start: base.advanced(by: offset), count: len))
                        offset += len
                    }
                }
            }
        }

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("codex-stream-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let hugePadding = String(repeating: "A", count: 3 * 1024 * 1024)
        let content = [
            #"{"timestamp":"2026-12-19T05:00:00Z","type":"session_meta","payload":{"session_id":"s-big","cwd":"/proj/big"}}"#,
            #"{"timestamp":"2026-12-19T05:00:01Z","type":"response_item","payload":{"blob":""# + hugePadding + #""}}"#,
            #"{"timestamp":"2026-12-19T05:00:02Z","type":"token_usage_record","payload":{"session_id":"s-big","response_id":"rbig1","model":"gpt-6.3-astra","usage":{"input_tokens":500,"cached_input_tokens":100,"output_tokens":50,"total_tokens":550}}}"#
        ].joined(separator: "\n") + "\n"

        let plainURL = dir.appendingPathComponent("rollout-2026-12-19T13-00-00-44444444-4444-4444-4444-444444444444.jsonl")
        try content.write(to: plainURL, atomically: true, encoding: .utf8)
        let plainParser = CodexJSONLParser(calendar: makeLocalCalendar())
        let plainBatch = try #require(try plainParser.parseFile(at: plainURL, previousCursor: nil))
        #expect(plainBatch.events.count == 1)
        #expect(plainBatch.events[0].totalTokens == 550)

        let zstURL = dir.appendingPathComponent("rollout-2026-12-19T13-00-00-55555555-5555-5555-5555-555555555555.jsonl.zst")
        try Data([0x28, 0xB5, 0x2F, 0xFD]).write(to: zstURL)
        let zstParser = CodexJSONLParser(calendar: makeLocalCalendar(), zstd: ChunkedMockZstd(data: Data(content.utf8), chunkSize: 137))
        let zstBatch = try #require(try zstParser.parseFile(at: zstURL, previousCursor: nil))
        #expect(zstBatch.events.count == 1)
        #expect(zstBatch.events[0].eventId == "codex:resp:rbig1")
        #expect(zstBatch.events[0].totalTokens == 550)
    }

    @Test("Quota snapshots deduplicate via unique index and sort newest-first")
    func quotaSnapshotDedupAndOrdering() async throws {
        let store = try PulseSQLiteStore(databaseURL: makeTempDBURL())
        let tOld = PulseDateHelpers.parseISO8601("2026-11-12T05:00:00Z")!
        let tNew = PulseDateHelpers.parseISO8601("2026-12-19T10:00:00Z")!

        let oldSnap = QuotaWindowSnapshot(provider: .codex, accountHash: "acct1", poolId: "codex", poolName: "Codex", windowId: "session", windowLabel: "5 小时窗口", remainingPercent: 25, sourceKind: "local", capturedAt: tOld)
        let newSnap = QuotaWindowSnapshot(provider: .codex, accountHash: "acct2", poolId: "codex", poolName: "Codex", windowId: "session", windowLabel: "5 小时窗口", remainingPercent: 60, sourceKind: "local", capturedAt: tNew)

        try await store.insertQuotaSnapshots([oldSnap, newSnap])
        try await store.insertQuotaSnapshots([oldSnap, newSnap]) // duplicate replay

        #expect(try await store.quotaSnapshotCount() == 2)
        let latest = try await store.fetchLatestQuotaSnapshots(for: .codex)
        #expect(latest.count == 2)
        #expect(latest[0].accountHash == "acct2")
        #expect(latest[1].accountHash == "acct1")
    }

    @Test("SQLite migrates v1 schema to v2 with automatic online backup and preserves all data")
    func schemaV1ToV2MigrationWithBackup() async throws {
        let dbURL = makeTempDBURL()
        var handle: OpaquePointer?
        #expect(sqlite3_open_v2(dbURL.path, &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil) == SQLITE_OK)
        let v1SQL = """
        CREATE TABLE schema_meta (key TEXT PRIMARY KEY, value TEXT NOT NULL);
        INSERT INTO schema_meta (key, value) VALUES ('schema_version', '1');
        CREATE TABLE quota_snapshots (id INTEGER PRIMARY KEY AUTOINCREMENT, provider_id TEXT NOT NULL, account_hash TEXT NOT NULL, pool_id TEXT NOT NULL, pool_name TEXT NOT NULL, window_id TEXT NOT NULL, window_label TEXT NOT NULL, window_minutes INTEGER, remaining_percent REAL, used_percent REAL, resets_at_epoch REAL, plan_name TEXT, credits_remaining REAL, credits_usd REAL, resets_available_count INTEGER, next_reset_expiry_epoch REAL, source_kind TEXT NOT NULL, captured_at_epoch REAL NOT NULL);
        INSERT INTO quota_snapshots (provider_id, account_hash, pool_id, pool_name, window_id, window_label, remaining_percent, used_percent, source_kind, captured_at_epoch) VALUES ('codex', 'h1', 'codex', 'Codex', 'session', '5 小时窗口', 42, 58, 'local', 1797600000);
        INSERT INTO quota_snapshots (provider_id, account_hash, pool_id, pool_name, window_id, window_label, remaining_percent, used_percent, source_kind, captured_at_epoch) VALUES ('codex', 'h1', 'codex', 'Codex', 'session', '5 小时窗口', 42, 58, 'local', 1797600000);
        CREATE TABLE custom_pricing_rules (id TEXT PRIMARY KEY, provider_id TEXT, model_pattern TEXT NOT NULL, input_per_mtok REAL NOT NULL, output_per_mtok REAL NOT NULL, cache_read_per_mtok REAL NOT NULL, cache_write_per_mtok REAL NOT NULL DEFAULT 0, effective_date TEXT NOT NULL, source_note TEXT NOT NULL, updated_at_epoch REAL NOT NULL);
        INSERT INTO custom_pricing_rules (id, model_pattern, input_per_mtok, output_per_mtok, cache_read_per_mtok, cache_write_per_mtok, effective_date, source_note, updated_at_epoch) VALUES ('rule-1', 'my-model', 2.0, 8.0, 0.2, 0.0, '2026-12-01', 'keep-me', 1797600000);
        """
        #expect(sqlite3_exec(handle, v1SQL, nil, nil, nil) == SQLITE_OK)
        sqlite3_close(handle)

        let store = try PulseSQLiteStore(databaseURL: dbURL)
        #expect(await store.schemaVersion() == PulseSQLiteStore.targetSchemaVersion)
        #expect(try await store.quotaSnapshotCount() == 1) // deduped during migration!
        let rules = try await store.fetchCustomPricingRules()
        #expect(rules.count == 1)
        #expect(rules[0].modelPattern == "my-model")

        let backupsDir = dbURL.deletingLastPathComponent().appendingPathComponent("backups")
        let backups = try FileManager.default.contentsOfDirectory(at: backupsDir, includingPropertiesForKeys: nil)
        #expect(backups.contains { $0.lastPathComponent.hasPrefix("pulse-v1-") && $0.pathExtension == "sqlite" })
    }

    @Test("Streaming AnalyticsEngine and TodayMenuSummary match array-based aggregation")
    func streamingAnalyticsParity() async throws {
        let cal = makeLocalCalendar()
        let pricing = PricingEngine.loadDefault()
        let analytics = AnalyticsEngine(pricing: pricing, calendar: cal)
        let store = try PulseSQLiteStore(databaseURL: makeTempDBURL())

        let t1 = PulseDateHelpers.parseISO8601("2026-12-19T02:00:00Z")!
        let t2 = PulseDateHelpers.parseISO8601("2026-12-19T04:00:00Z")!
        let events = [
            UsageEvent(eventId: "st-1", provider: .codex, accountHash: "h", sourceKind: "codex_tur", sessionId: "s1",
                       projectPath: "/proj/a", modelId: "gpt-6.3-astra", timestamp: t1,
                       localDay: "2026-12-19", localHour: 10, inputTokens: 1000, cachedInputTokens: 200,
                       outputTokens: 300, totalTokens: 1300),
            UsageEvent(eventId: "st-2", provider: .codex, accountHash: "h", sourceKind: "codex_tur", sessionId: "s2",
                       projectPath: "/proj/b", modelId: "codex-auto-review", timestamp: t2,
                       localDay: "2026-12-19", localHour: 12, inputTokens: 500, cachedInputTokens: 0,
                       outputTokens: 100, totalTokens: 600)
        ]
        try await store.upsertUsageEvents(events)

        let arrReport = analytics.buildReport(events: events, startDate: t1.addingTimeInterval(-60), endDate: t2.addingTimeInterval(60), isHourly: true, projectGroups: [], subscriptions: [])
        let streamReport = try await analytics.buildReport(store: store, startDate: t1.addingTimeInterval(-60), endDate: t2.addingTimeInterval(60), isHourly: true, projectGroups: [], subscriptions: [])
        let summary = try await analytics.buildTodaySummary(store: store, startDate: t1.addingTimeInterval(-60), endDate: t2.addingTimeInterval(60))

        #expect(streamReport.cost.totalTokens == arrReport.cost.totalTokens)
        #expect(abs(streamReport.cost.estimatedAPIEquivalentUSD - arrReport.cost.estimatedAPIEquivalentUSD) < 0.0001)
        #expect(streamReport.models == arrReport.models)
        #expect(summary.totalTokens == arrReport.cost.totalTokens)
        #expect(abs(summary.estimatedAPIEquivalentUSD - arrReport.cost.estimatedAPIEquivalentUSD) < 0.0001)
        #expect(summary.hasUnpricedUsage)
        #expect(summary.unpricedModels == ["codex-auto-review"])
    }

    @Test("UsageEvent.freshInputTokens excludes cacheWriteTokens to prevent double-billing")
    func freshInputExcludesCacheWrite() {
        let ev = UsageEvent(
            eventId: "cw-1", provider: .claude, accountHash: "h", sourceKind: "claude_jsonl",
            sessionId: "s", modelId: "claude-opus-5-5", timestamp: Date(),
            localDay: "2026-12-19", localHour: 12,
            inputTokens: 170, cachedInputTokens: 50, cacheWriteTokens: 20, outputTokens: 80, totalTokens: 250
        )
        #expect(ev.freshInputTokens == 100)
        #expect(ev.cacheWrite5mTokens == 20)
        #expect(ev.cacheWrite1hTokens == 0)
    }

    @Test("QuotaWindowSnapshot burn-rate forecast flags at-risk 5h window accurately")
    func burnRateExhaustionForecast() {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let reset = start.addingTimeInterval(5 * 3600)
        let measured = start.addingTimeInterval(3600) // 20% elapsed
        let atRisk = QuotaWindowSnapshot(
            provider: .antigravity, accountHash: "h", poolId: "gemini", poolName: "Gemini",
            windowId: "session", windowLabel: "5 小时窗口", windowMinutes: 300,
            usedPercent: 55, resetsAt: reset, sourceKind: "test", capturedAt: measured, startsAt: start
        )
        #expect(atRisk.isAtRisk(measuredAt: measured, now: measured))
        let exhaust = atRisk.projectedExhaustion(measuredAt: measured)!
        #expect(exhaust < reset)

        let safe = QuotaWindowSnapshot(
            provider: .antigravity, accountHash: "h", poolId: "gemini", poolName: "Gemini",
            windowId: "session", windowLabel: "5 小时窗口", windowMinutes: 300,
            usedPercent: 10, resetsAt: reset, sourceKind: "test", capturedAt: measured, startsAt: start
        )
        #expect(!safe.isAtRisk(measuredAt: measured, now: measured))
    }

    @Test("AntigravityScanner parses real top-level schema and USER_INPUT turns")
    func antigravityRealSchemaParser() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("ag-real-\(UUID().uuidString).jsonl")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let content = [
            #"{"created_at":"2026-12-19T10:00:00Z","step_index":1,"type":"USER_INPUT","model":"gemini-4-neon"}"#,
            #"{"created_at":"2026-12-19T10:00:05Z","step_index":2,"input_tokens":1200,"cache_read_tokens":800,"output_tokens":300,"thought_tokens":100}"#,
            #"{"created_at":"2026-12-19T10:00:06Z","step_index":2,"input_tokens":1200,"cache_read_tokens":800,"output_tokens":450,"thought_tokens":120}"#
        ].joined(separator: "\n") + "\n"
        try content.write(to: tmp, atomically: true, encoding: .utf8)

        let batch = try #require(try AntigravityScanner(calendar: makeLocalCalendar()).parseFile(at: tmp, previousCursor: nil))
        #expect(batch.events.count == 1)
        #expect(batch.events[0].modelId == "gemini-4-neon")
        #expect(batch.events[0].inputTokens == 2000)
        #expect(batch.events[0].cachedInputTokens == 800)
        #expect(batch.events[0].outputTokens == 450)
        #expect(batch.events[0].reasoningOutputTokens == 120)
        #expect(batch.events[0].turnCount == 1)
    }

    @Test("AntigravityQuotaMapper Cloud Code maps Google AI Pro and all shared pools")
    func antigravityCloudCodeMapper() {
        let planJSON = #"{"paidTier":{"id":"g1-pro-tier","name":"Pro"},"cloudaicompanionProject":"proj-123"}"#.data(using: .utf8)!
        #expect(AntigravityQuotaMapper.planName(fromLoadCodeAssist: planJSON) == "Google AI Pro")
        #expect(AntigravityQuotaMapper.project(fromLoadCodeAssist: planJSON) == "proj-123")

        let summaryJSON = """
        {
          "groups": [
            {"displayName":"Gemini","buckets":[
              {"bucketId":"gemini-5h","remainingFraction":0.45,"resetTime":"2026-12-19T16:00:00Z"},
              {"bucketId":"gemini-weekly","remainingFraction":0.19,"resetTime":"2026-12-21T05:00:00Z"}
            ]},
            {"displayName":"Claude","buckets":[
              {"bucketId":"3p-5h","remainingFraction":1.0,"resetTime":"2026-12-19T16:00:00Z"},
              {"bucketId":"3p-weekly","remainingFraction":0.50,"resetTime":"2026-12-21T05:00:00Z"}
            ]}
          ]
        }
        """.data(using: .utf8)!
        #expect(AntigravityQuotaMapper.isCompleteCloudCodeSummary(summaryJSON))
        let windows = AntigravityQuotaMapper.fromCloudCodeSummaries([summaryJSON], planName: "Google AI Pro")
        #expect(windows.count == 4)
        #expect(windows[0].planName == "Google AI Pro")
        #expect(windows[0].remainingPercent == 45.0)
        #expect(windows[1].remainingPercent == 19.0)
    }

    @Test("DeepSeekHarnessParser handles disjoint tokens, end-seed replay guard, and user role filter")
    func dshParserSemantics() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("session.v4.jsonl")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let lines = [
            #"{"type":"session","id":"session-abc123","cwd":"/Users/test/myproj"}"#,
            #"{"type":"assistant/message","seq":1,"time":1797600001000,"data":{"message":{"id":"parent-msg"},"usage":{"inputTokens":500,"outputTokens":100,"cacheReadTokens":0,"cacheWriteTokens":0,"reasoningTokens":0}}}"#,
            #"{"type":"session/end-seed","data":{"inherited":true}}"#,
            #"{"type":"request/header","data":{"header":{"config":{"model":"deepseek/deepseek-v4-pro"}}}}"#,
            #"{"type":"user/message","data":{"role":"user","source":{"kind":"system"}}}"#,
            #"{"type":"user/message","data":{"role":"user","source":{"kind":"user"}}}"#,
            #"{"type":"assistant/message","seq":2,"time":1797600010000,"data":{"message":{"id":"child-msg"},"usage":{"inputTokens":100,"outputTokens":200,"cacheReadTokens":400,"cacheWriteTokens":50,"reasoningTokens":30}}}"#
        ].joined(separator: "\n") + "\n"
        try lines.write(to: tmp, atomically: true, encoding: .utf8)

        let batch = try #require(try DeepSeekHarnessParser(calendar: makeLocalCalendar()).parseFile(at: tmp, previousCursor: nil))
        #expect(batch.sessionId == "abc123")
        #expect(batch.events.count == 1) // parent-msg excluded by session/end-seed!
        let ev = batch.events[0]
        #expect(ev.modelId == "deepseek-v4-pro")
        #expect(ev.projectPath == "/Users/test/myproj")
        #expect(ev.turnCount == 1) // system user/message filtered out!
        #expect(ev.inputTokens == 550) // 100 + 400 + 50
        #expect(ev.freshInputTokens == 100)
        #expect(ev.cachedInputTokens == 400)
        #expect(ev.cacheWriteTokens == 50)
        #expect(ev.outputTokens == 200)
        #expect(ev.reasoningOutputTokens == 30)
        #expect(ev.totalTokens == 780)
        #expect(!ev.reasoningIncludedInOutput)
    }

    @Test("Fixed CommandCode windowLimits, TokenHarbor on_plan, and Claude OAuth mappers")
    func fixedQuotaMappers() {
        let ccJSON = #"{"credits":{"planId":"pro"},"windowLimits":{"fiveHour":{"used":30,"cap":100,"resetAt":1797700000000},"weekly":{"used":120,"cap":400,"resetAt":1797900000000}}}"#.data(using: .utf8)!
        let cc = AdditionalQuotaMappers.fromCommandCodeCredits(ccJSON, accountHash: "h")
        #expect(cc.count == 2)
        #expect(cc[0].usedPercent == 30.0)
        #expect(cc[0].planName == "Pro")

        let thJSON = #"{"on_plan":true,"plan_name":"Starter","plan_used_pct":42.5,"reset_at":"2026-12-25T00:00:00Z"}"#.data(using: .utf8)!
        let th = AdditionalQuotaMappers.fromTokenHarborFreeTier(thJSON, accountHash: "h")
        #expect(th.count == 1)
        #expect(th[0].usedPercent == 42.5)
        #expect(th[0].planName == "Starter")

        let clJSON = #"{"subscription_tier":"Max","five_hour":{"utilization":28,"resets_at":"2026-12-19T18:00:00Z"},"seven_day":{"utilization":61,"resets_at":"2026-12-24T00:00:00Z"},"extra_usage":{"is_enabled":true,"used_credits":1240,"monthly_limit":5000,"decimal_places":2,"currency":"USD"}}"#.data(using: .utf8)!
        let cl = AdditionalQuotaMappers.fromClaudeOAuthUsage(clJSON)
        #expect(cl.count == 2)
        #expect(cl[0].billingKind == "bounded_spend")
        #expect(cl[0].billingUsed == 12.40)
        #expect(cl[0].billingLimit == 50.00)
    }

    @Test("PricingEngine computes cache savings USD and Codex fast 2x multiplier")
    func pricingCacheSavingsAndFastTier() {
        let engine = PricingEngine.loadDefault()
        let ts = PulseDateHelpers.parseISO8601("2026-12-19T10:00:00Z")!
        let stdEv = UsageEvent(
            eventId: "p1", provider: .codex, accountHash: "h", sourceKind: "codex_tur",
            sessionId: "s", modelId: "gpt-6.3-astra", timestamp: ts,
            localDay: "2026-12-19", localHour: 18,
            inputTokens: 1_000_000, cachedInputTokens: 1_000_000, outputTokens: 0, totalTokens: 1_000_000
        )
        let fastEv = UsageEvent(
            eventId: "p2", provider: .codex, accountHash: "h", sourceKind: "codex_tur",
            sessionId: "s", modelId: "gpt-6.3-astra", timestamp: ts,
            localDay: "2026-12-19", localHour: 18,
            inputTokens: 1_000_000, cachedInputTokens: 1_000_000, outputTokens: 0, totalTokens: 1_000_000,
            serviceTier: "fast"
        )
        let rStd = engine.estimateCost(for: stdEv)
        let rFast = engine.estimateCost(for: fastEv)
        #expect(rStd.isPriced)
        #expect(rStd.cacheSavingsUSD > 0)
        #expect(abs(rFast.estimatedUSD - rStd.estimatedUSD * 2.0) < 0.001)
    }

    @Test("ModelCompany classifies cross-provider models accurately")
    func modelCompanyClassificationAndGrouping() {
        #expect(ModelCompany.resolve(modelId: "gpt-6.3-astra", fallbackProvider: .codex) == .openai)
        #expect(ModelCompany.resolve(modelId: "gemini-4-hydrogen-high", fallbackProvider: .antigravity) == .google)
        #expect(ModelCompany.resolve(modelId: "claude-opus-5-5-medium", fallbackProvider: .antigravity) == .anthropic)
        #expect(ModelCompany.resolve(modelId: "deepseek-flash", fallbackProvider: .deepseek) == .deepseek)

        let now = Date()
        let models = [
            ModelSummary(provider: .codex, modelId: "gpt-6.3-astra", totalTokens: 600, inputTokens: 500, cachedInputTokens: 400, outputTokens: 100, reasoningTokens: 0, eventCount: 5, isPriced: true, estimatedAPIEquivalentUSD: 2.0, priceSource: "test", sessionCount: 1),
            ModelSummary(provider: .antigravity, modelId: "gemini-4-hydrogen-high", totalTokens: 250, inputTokens: 200, cachedInputTokens: 100, outputTokens: 50, reasoningTokens: 0, eventCount: 3, isPriced: true, estimatedAPIEquivalentUSD: 1.0, priceSource: "test", sessionCount: 1),
            ModelSummary(provider: .antigravity, modelId: "claude-opus-5-5-medium", totalTokens: 150, inputTokens: 100, cachedInputTokens: 50, outputTokens: 50, reasoningTokens: 0, eventCount: 2, isPriced: true, estimatedAPIEquivalentUSD: 1.5, priceSource: "test", sessionCount: 1)
        ]
        let cost = CostBreakdown(
            actualAPIBillUSD: 0,
            estimatedAPIEquivalentUSD: 4.5,
            fixedSubscriptionMonthlyUSD: 0,
            totalTokens: 1000,
            pricedTokens: 1000,
            unpricedTokens: 0,
            unpricedModels: []
        )
        let report = AnalyticsReport(
            startDate: now, endDate: now, isHourly: false,
            buckets: [], models: models, projects: [], sessions: [],
            cost: cost, inputTokens: 800, cachedInputTokens: 550, outputTokens: 200, reasoningTokens: 0, eventCount: 10
        )
        let companies = report.companyShares()
        #expect(companies.count == 3)
        #expect(companies[0].company == .openai)
        #expect(companies[1].company == .google)
        #expect(companies[2].company == .anthropic)
        #expect(abs(companies.reduce(0.0) { $0 + $1.share } - 1.0) < 0.0001)
    }

    @Test("Codex subagent session isolation, mixed pre-TUR preservation, duplicate heartbeat skip, and currency grouping")
    func codexSubagentIsolationAndMixedPreTURPreservation() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("codex-subagent-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let parentID = "11111111-aaaa-bbbb-cccc-000000000001"
        let childID = "22222222-aaaa-bbbb-cccc-000000000002"
        let mixedID = "33333333-aaaa-bbbb-cccc-000000000003"

        let parentFile = dir.appendingPathComponent("rollout-2026-11-03T10-00-00-\(parentID).jsonl")
        let parentLines = [
            #"{"timestamp":"2026-11-03T02:00:00Z","type":"session_meta","payload":{"id":"\#(parentID)","session_id":"\#(parentID)","cwd":"/proj/p"}}"#,
            #"{"timestamp":"2026-11-03T02:00:01Z","type":"token_usage_record","payload":{"session_id":"\#(parentID)","response_id":"resp_p1","model":"gpt-6.1-sol","usage":{"input_tokens":1000,"cached_input_tokens":0,"output_tokens":100,"total_tokens":1100}}}"#,
            #"{"timestamp":"2026-11-03T02:00:02Z","type":"token_usage_record","payload":{"session_id":"\#(parentID)","response_id":"resp_p2","model":"gpt-6.1-sol","usage":{"input_tokens":2000,"cached_input_tokens":0,"output_tokens":200,"total_tokens":2200}}}"#
        ].joined(separator: "\n") + "\n"
        try parentLines.write(to: parentFile, atomically: true, encoding: .utf8)

        let childFile = dir.appendingPathComponent("rollout-2026-11-03T10-01-00-\(childID).jsonl")
        let childLines = [
            #"{"timestamp":"2026-11-03T02:01:00Z","type":"session_meta","payload":{"id":"\#(childID)","session_id":"\#(parentID)","parent_thread_id":"\#(parentID)","source":{"subagent":{"other":"guardian"}},"cwd":"/proj/p"}}"#,
            #"{"timestamp":"2026-11-03T02:01:01Z","type":"token_usage_record","payload":{"session_id":"\#(parentID)","response_id":"resp_c1","model":"gpt-6.1-terra","usage":{"input_tokens":500,"cached_input_tokens":0,"output_tokens":50,"total_tokens":550}}}"#
        ].joined(separator: "\n") + "\n"
        try childLines.write(to: childFile, atomically: true, encoding: .utf8)

        let store = try PulseSQLiteStore(databaseURL: makeTempDBURL())
        let adapter = CodexProviderAdapter(store: store, sessionRoots: [dir])
        let summary = await adapter.syncLocalSessions()
        #expect(summary.filesParsed == 2)
        #expect(try await store.eventCount() == 3)
        let synced = try await store.fetchUsageEvents(from: Date(timeIntervalSince1970: 0), to: Date(timeIntervalSince1970: 2_000_000_000))
        #expect(synced.filter { $0.sessionId == parentID }.count == 2)
        #expect(synced.filter { $0.sessionId == childID }.count == 1)

        // Mixed pre-TUR -> TUR file with duplicate heartbeat
        let mixedFile = dir.appendingPathComponent("rollout-2026-07-14T12-55-05-\(mixedID).jsonl")
        let mixedLines = [
            #"{"timestamp":"2026-07-14T04:55:00Z","type":"session_meta","payload":{"id":"\#(mixedID)","session_id":"\#(mixedID)","cwd":"/proj/m"}}"#,
            #"{"timestamp":"2026-07-14T04:55:01Z","type":"turn_context","payload":{"model":"gpt-5.6-sol"}}"#,
            #"{"timestamp":"2026-07-14T04:55:02Z","ordinal":1,"type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":1000,"cached_input_tokens":0,"output_tokens":100,"total_tokens":1100},"last_token_usage":{"input_tokens":1000,"cached_input_tokens":0,"output_tokens":100,"total_tokens":1100}}}}"#,
            #"{"timestamp":"2026-07-14T04:55:03Z","ordinal":2,"type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":1000,"cached_input_tokens":0,"output_tokens":100,"total_tokens":1100},"last_token_usage":{"input_tokens":1000,"cached_input_tokens":0,"output_tokens":100,"total_tokens":1100}}}}"#,
            #"{"timestamp":"2026-07-14T04:55:04Z","ordinal":3,"type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":3000,"cached_input_tokens":0,"output_tokens":300,"total_tokens":3300},"last_token_usage":{"input_tokens":2000,"cached_input_tokens":0,"output_tokens":200,"total_tokens":2200}}}}"#,
            #"{"timestamp":"2026-09-30T11:49:13Z","ordinal":4,"type":"token_usage_record","payload":{"session_id":"\#(mixedID)","response_id":"resp_m1","model":"gpt-5.6-sol","usage":{"input_tokens":4000,"cached_input_tokens":0,"output_tokens":400,"total_tokens":4400}}}"#,
            #"{"timestamp":"2026-09-30T11:49:14Z","ordinal":5,"type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":7000,"cached_input_tokens":0,"output_tokens":700,"total_tokens":7700},"last_token_usage":{"input_tokens":4000,"cached_input_tokens":0,"output_tokens":400,"total_tokens":4400}}}}"#
        ].joined(separator: "\n") + "\n"
        try mixedLines.write(to: mixedFile, atomically: true, encoding: .utf8)

        let parser = CodexJSONLParser(calendar: makeLocalCalendar())
        let mixedBatch = try #require(try parser.parseFile(at: mixedFile, previousCursor: nil))
        #expect(mixedBatch.events.count == 3)
        #expect(mixedBatch.events.reduce(0) { $0 + $1.totalTokens } == 7700)

        #expect(PulseDateHelpers.formatCurrency(10036.74, currency: .USD) == "$10,036.74")
        #expect(PulseDateHelpers.formatCurrency(123.45, currency: .USD) == "$123.45")
        #expect(PulseDateHelpers.formatCurrency(0.004, currency: .USD) == "<$0.01")
    }

    @Test("SQLite migrates v3 to v4 by resetting Codex events and cursors while preserving other providers")
    func schemaV3ToV4MigrationResetsOnlyCodex() async throws {
        let dbURL = makeTempDBURL()
        var handle: OpaquePointer?
        #expect(sqlite3_open_v2(dbURL.path, &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil) == SQLITE_OK)
        let schemaURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Contracts/schema.sql")
        let schema = try String(contentsOf: schemaURL, encoding: .utf8)
            .replacingOccurrences(of: "'\(PulseSQLiteStore.targetSchemaVersion)'", with: "'3'")
        #expect(sqlite3_exec(handle, schema, nil, nil, nil) == SQLITE_OK)
        let seed = """
        INSERT INTO usage_events (event_id, provider_id, account_hash, source_kind, session_id, model_id, timestamp_epoch, local_day, local_hour, input_tokens, cached_input_tokens, cache_write_tokens, output_tokens, reasoning_output_tokens, total_tokens, reasoning_included_in_output, is_api_billed)
        VALUES
          ('codex:1', 'codex', 'h', 'codex_tur', 's1', 'gpt-6.3-astra', 1797600000, '2026-12-19', 10, 100, 0, 0, 10, 0, 110, 1, 0),
          ('ag:1', 'antigravity', 'h', 'agy', 's2', 'gemini-4-hydrogen-high', 1797600000, '2026-12-19', 10, 200, 0, 0, 20, 0, 220, 0, 0),
          ('dsh:1', 'deepseek', 'h', 'dsh_session', 's3', 'deepseek-flash', 1797600000, '2026-12-19', 10, 300, 0, 0, 30, 0, 330, 0, 0);
        INSERT INTO file_cursors (file_path, provider_id, dev, ino, byte_offset, file_size, mtime_ns, has_tur, last_total_in, last_total_cached, last_total_out, last_total_reasoning, last_total_all, updated_at_epoch)
        VALUES
          ('/tmp/codex.jsonl.zst', 'codex', 1, 1, 10, 10, 1, 1, 0, 0, 0, 0, 0, 1797600000),
          ('/tmp/dsh.jsonl.zstd', 'deepseek', 1, 2, 20, 20, 1, 0, 0, 0, 0, 0, 0, 1797600000);
        """
        #expect(sqlite3_exec(handle, seed, nil, nil, nil) == SQLITE_OK)
        sqlite3_close(handle)

        let store = try PulseSQLiteStore(databaseURL: dbURL)
        #expect(await store.schemaVersion() == PulseSQLiteStore.targetSchemaVersion)
        let remaining = try await store.fetchUsageEvents(from: Date(timeIntervalSince1970: 0), to: Date(timeIntervalSince1970: 2_000_000_000))
        #expect(remaining.count == 2)
        #expect(remaining.contains { $0.provider == .antigravity })
        #expect(remaining.contains { $0.provider == .deepseek })
        #expect(!remaining.contains { $0.provider == .codex })
        #expect(try await store.fetchCursor(for: "/tmp/codex.jsonl.zst") == nil)
        #expect(try await store.fetchCursor(for: "/tmp/dsh.jsonl.zstd") != nil)
    }

    @Test("Enriched SessionSummary and ProviderTodaySummary expose token splits, modelsUsed, and topModel")
    func enrichedSessionAndTodaySummary() async throws {
        let cal = makeLocalCalendar()
        let pricing = PricingEngine.loadDefault()
        let analytics = AnalyticsEngine(pricing: pricing, calendar: cal)
        let store = try PulseSQLiteStore(databaseURL: makeTempDBURL())

        let t1 = PulseDateHelpers.parseISO8601("2026-12-19T02:00:00Z")!
        let t2 = PulseDateHelpers.parseISO8601("2026-12-19T03:00:00Z")!
        let events = [
            UsageEvent(
                eventId: "es-1", provider: .codex, accountHash: "h", sourceKind: "codex_tur",
                sessionId: "sess-rich", projectPath: "/proj/pulse", modelId: "gpt-6.3-astra",
                timestamp: t1, localDay: "2026-12-19", localHour: 10,
                inputTokens: 1000, cachedInputTokens: 800, outputTokens: 200, totalTokens: 1200,
                reasoningIncludedInOutput: true, compactionCount: 1, turnCount: 2
            ),
            UsageEvent(
                eventId: "es-2", provider: .codex, accountHash: "h", sourceKind: "codex_tur",
                sessionId: "sess-rich", projectPath: "/proj/pulse", modelId: "gpt-6.2-sol",
                timestamp: t2, localDay: "2026-12-19", localHour: 11,
                inputTokens: 300, cachedInputTokens: 100, outputTokens: 50, totalTokens: 350,
                reasoningIncludedInOutput: true, compactionCount: 0, turnCount: 1
            )
        ]
        try await store.upsertUsageEvents(events)

        let today = try await analytics.buildTodaySummary(
            store: store,
            startDate: cal.startOfDay(for: t1),
            endDate: cal.startOfDay(for: t1).addingTimeInterval(86_400)
        )
        #expect(today.byProvider[.codex]?.topModel == "gpt-6.3-astra")
        #expect(today.byProvider[.codex]?.eventCount == 2)

        let report = try await analytics.buildReport(
            store: store,
            startDate: cal.startOfDay(for: t1),
            endDate: cal.startOfDay(for: t1).addingTimeInterval(86_400),
            isHourly: true,
            projectGroups: [],
            subscriptions: []
        )
        let sess = try #require(report.sessions.first { $0.sessionId == "sess-rich" })
        #expect(sess.primaryModel == "gpt-6.3-astra")
        #expect(sess.firstActive == t1)
        #expect(sess.lastActive == t2)
        #expect(sess.freshInputTokens == 400)
        #expect(sess.cachedInputTokens == 900)
        #expect(sess.outputTokens == 250)
        #expect(sess.turnCount == 3)
        #expect(sess.compactionCount == 1)
        #expect(sess.modelsUsed.count == 2)
        #expect(sess.modelsUsed[0].modelId == "gpt-6.3-astra")
        #expect(sess.cacheSavingsUSD > 0)
        #expect(abs(sess.cacheHitRate - (900.0 / 1300.0)) < 0.0001)
    }

    @Test("A widget snapshot keeps the language, and one from an older version without it can still be read")
    func widgetSnapshotLanguage() throws {
        let made = PulseWidgetSnapshot(updatedAt: Date(timeIntervalSince1970: 100), todayTotalTokens: 1, todayEstimatedAPIEquivalentUSD: 0, language: "en")
        let encoder = JSONEncoder(), decoder = JSONDecoder()
        let data = try encoder.encode(made)
        #expect(try decoder.decode(PulseWidgetSnapshot.self, from: data).language == "en")
        var old = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        old["language"] = nil
        let read = try decoder.decode(PulseWidgetSnapshot.self, from: JSONSerialization.data(withJSONObject: old))
        #expect(read.language == nil)
        #expect(read.todayTotalTokens == 1)
    }

    @Test("PulseWidgetSnapshot v2 round-trip, store fallback, and schema guard")
    func widgetSnapshotRoundTripAndVersionGuard() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("pulse-widget-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let primary = dir.appendingPathComponent("primary/pulse-widget-snapshot.json")
        let backup = dir.appendingPathComponent("backup/pulse-widget-snapshot.json")

        let sample = PulseWidgetSnapshot.previewPlaceholder
        #expect(PulseWidgetSnapshotStore.write(sample, to: [primary, backup]))
        #expect(FileManager.default.fileExists(atPath: primary.path))
        #expect(FileManager.default.fileExists(atPath: backup.path))

        let loaded = try #require(PulseWidgetSnapshotStore.read(from: [primary, backup]))
        #expect(loaded.version == PulseWidgetSnapshot.schemaVersion)
        #expect(loaded.todayTotalTokens == sample.todayTotalTokens)
        #expect(loaded.allTimeTokens == sample.allTimeTokens)
        #expect(loaded.dailyTrend.count == 14)
        #expect(loaded.heatmap.weeks.count == 28)
        #expect(loaded.quotas.count == sample.quotas.count)
        #expect(loaded.topModels.count == sample.topModels.count)

        // Old schema version must be cleanly rejected
        let staleData = Data(#"{"version":1,"updatedAt":"2026-12-19T00:00:00Z"}"#.utf8)
        try staleData.write(to: primary, options: [.atomic])
        let fallbackLoaded = try #require(PulseWidgetSnapshotStore.read(from: [primary, backup]))
        #expect(fallbackLoaded.version == PulseWidgetSnapshot.schemaVersion)
        #expect(PulseWidgetSnapshotStore.read(from: [primary]) == nil)
    }

    @Test("Official agy preserves Gemini and third party windows, invalid buckets and reset sentinels")
    func officialAgyIndependentBuckets() throws {
        let now = Date(timeIntervalSince1970: 1_798_000_000)
        let data = Data("""
        {"command":{"data":{"groups":[
          {"id":"gemini","buckets":[
             {"id":"gemini-weekly","remaining_fraction":0.07491888105869293,"reset_in_seconds":3601},
             {"id":"gemini-5h","remaining_fraction":1.0,"reset_time":"2026-12-20T01:15:23Z"},
             {"id":"bad","remaining_fraction":1.1}]},
          {"id":"3p","buckets":[
             {"bucketId":"3p-weekly","remainingFraction":0,"resetInSeconds":123},
             {"id":"3p-5h","remaining_fraction":1,"reset_time":"1970-01-01T00:00:00Z","reset_in_seconds":0},
             {"id":"disabled","remaining_fraction":0.4,"disabled":true}]}]}}}
        """.utf8)
        let result = AntigravityQuotaMapper.fromOfficialCLIJSON(data, capturedAt: now)
        #expect(result.count == 4)
        let weekly = try #require(result.first { $0.poolId == "gemini" && $0.windowMinutes == 10_080 })
        #expect(abs((weekly.remainingPercent ?? 0) - 7.4918881) < 0.001)
        #expect(weekly.resetsAt == now.addingTimeInterval(3601))
        #expect(result.first { $0.poolId == "gemini" && $0.windowMinutes == 300 }?.remainingPercent == 100)
        #expect(result.first { $0.poolId == "3p" && $0.windowMinutes == 300 }?.resetsAt == nil)
        #expect(result.first { $0.poolId == "3p" && $0.windowMinutes == 10_080 }?.resetsAt == now.addingTimeInterval(123))
    }

    @Test("Quota cards keep Gemini above Claude / GPT and preserve cached display IDs")
    func quotaPresentationOrder() throws {
        let now = Date()
        func window(_ pool: String, _ name: String, _ id: String, _ pct: Double, _ age: Double = 0) -> QuotaWindowSnapshot {
            QuotaWindowSnapshot(provider: .antigravity, accountHash: "a", poolId: pool, poolName: name,
                windowId: id, windowLabel: id, remainingPercent: pct, sourceKind: "cached", capturedAt: now.addingTimeInterval(-age))
        }
        let state = ProviderQuotaState(provider: .antigravity,
            health: ProviderHealthRecord(provider: .antigravity, status: .normal, sourceLabel: "test"),
            windows: [window("3p", "Claude / 第三方池", "weekly", 45), window("3p", "3p", "session", 100),
                      window("gemini", "Gemini", "weekly", 7.49), window("gemini", "Gemini", "session", 0),
                      window("3p", "old", "weekly", 10, 60)])
        let sorted = state.displayWindows
        #expect(sorted.map { $0.poolId + ":" + $0.windowId } == ["gemini:session", "gemini:weekly", "3p:session", "3p:weekly"])
        #expect(sorted.map(\.displayPoolName) == ["Gemini", "Gemini", "Claude / GPT", "Claude / GPT"])
        #expect(sorted.compactMap(\.remainingPercent) == [0, 7.49, 100, 45])
        #expect(sorted.last?.poolName == "Claude / 第三方池")
    }

    @Test("DeepSeek is usage-only even when legacy balance data exists")
    func deepSeekUsageOnly() {
        let b = QuotaWindowSnapshot(provider: .deepseek, accountHash: "a", poolId: "balance-usd", poolName: "USD",
            windowId: "balance", windowLabel: "余额", creditsRemaining: 5, sourceKind: "test", capturedAt: .now)
        let state = ProviderQuotaState(provider: .deepseek, health: ProviderHealthRecord(provider: .deepseek,
            status: .normal, sourceLabel: "dsh"), windows: [b])
        #expect(state.windows.count == 1)
        #expect(state.displayWindows.isEmpty)
        #expect(MenuBarMetricID.selectableMetrics(for: .deepseek) == [.todayTokens])
        #expect(ProviderID.antigravity.showsQuota && ProviderID.codex.showsQuota)
    }

    @Test("Widget picks the newest valid snapshot and allows older payloads without daily rankings")
    func widgetNewestSnapshot() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let first = dir.appendingPathComponent("older")
        let second = dir.appendingPathComponent("newer")
        let old = PulseWidgetSnapshot(updatedAt: Date(timeIntervalSince1970: 100), todayTotalTokens: 1, todayEstimatedAPIEquivalentUSD: 0)
        let new = PulseWidgetSnapshot(updatedAt: Date(timeIntervalSince1970: 200), todayTotalTokens: 3, todayEstimatedAPIEquivalentUSD: 0)
        #expect(PulseWidgetSnapshotStore.write(old, to: [first]))
        #expect(PulseWidgetSnapshotStore.write(new, to: [second]))
        #expect(PulseWidgetSnapshotStore.read(from: [first, second])?.todayTotalTokens == 3)
        #expect(PulseWidgetSnapshotStore.read(from: [first])?.todayModels == nil)
    }

    @Test("AnalyticsEngine.buildWidgetMetrics computes deltas, trends, heatmap, and streak")
    func widgetMetricsAggregationAccuracy() async throws {
        let cal = makeLocalCalendar()
        let pricing = PricingEngine.loadDefault()
        let analytics = AnalyticsEngine(pricing: pricing, calendar: cal)
        let store = try PulseSQLiteStore(databaseURL: makeTempDBURL())

        let now = PulseDateHelpers.parseISO8601("2026-12-19T12:00:00Z")! // 20:00 +08:00
        let todayStart = cal.startOfDay(for: now)
        let yesterday = cal.date(byAdding: .day, value: -1, to: todayStart)!.addingTimeInterval(3600)
        let twoDaysAgo = cal.date(byAdding: .day, value: -2, to: todayStart)!.addingTimeInterval(3600)
        let tenDaysAgo = cal.date(byAdding: .day, value: -10, to: todayStart)!.addingTimeInterval(3600)
        let fortyDaysAgo = cal.date(byAdding: .day, value: -40, to: todayStart)!.addingTimeInterval(3600)

        let events = [
            UsageEvent(
                eventId: "wm-today", provider: .codex, accountHash: "h", sourceKind: "codex_tur",
                sessionId: "s-t", projectPath: "/p", modelId: "gpt-6.3-astra",
                timestamp: todayStart.addingTimeInterval(3600), localDay: "2026-12-19", localHour: 1,
                inputTokens: 300, cachedInputTokens: 100, outputTokens: 100, totalTokens: 400
            ),
            UsageEvent(
                eventId: "wm-yest", provider: .antigravity, accountHash: "h", sourceKind: "agy_transcript",
                sessionId: "s-y", projectPath: "/p", modelId: "gemini-4-hydrogen",
                timestamp: yesterday, localDay: "2026-12-18", localHour: 1,
                inputTokens: 150, cachedInputTokens: 0, outputTokens: 50, totalTokens: 200
            ),
            UsageEvent(
                eventId: "wm-2d", provider: .codex, accountHash: "h", sourceKind: "codex_tur",
                sessionId: "s-2", projectPath: "/p", modelId: "gpt-6.3-astra",
                timestamp: twoDaysAgo, localDay: "2026-12-17", localHour: 1,
                inputTokens: 100, cachedInputTokens: 0, outputTokens: 0, totalTokens: 100
            ),
            UsageEvent(
                eventId: "wm-10d", provider: .deepseek, accountHash: "h", sourceKind: "dsh_session",
                sessionId: "s-10", projectPath: "/p", modelId: "deepseek-flash",
                timestamp: tenDaysAgo, localDay: "2026-12-09", localHour: 1,
                inputTokens: 500, cachedInputTokens: 0, outputTokens: 0, totalTokens: 500
            ),
            UsageEvent(
                eventId: "wm-40d", provider: .codex, accountHash: "h", sourceKind: "codex_tur",
                sessionId: "s-40", projectPath: "/p", modelId: "gpt-6.2-sol",
                timestamp: fortyDaysAgo, localDay: "2026-11-09", localHour: 1,
                inputTokens: 1000, cachedInputTokens: 0, outputTokens: 0, totalTokens: 1000
            )
        ]
        try await store.upsertUsageEvents(events)

        let metrics = try await analytics.buildWidgetMetrics(store: store, now: now)
        #expect(metrics.todayTokens == 400)
        #expect(metrics.todayModels.reduce(Int64(0)) { $0 + $1.tokens } == 400)
        #expect(abs(metrics.todayModels.reduce(0.0) { $0 + $1.sharePercent } - 100.0) < 0.001)
        #expect(metrics.yesterdayTokens == 200)
        #expect(abs((metrics.todayDeltaPercent ?? 0) - 100.0) < 0.001)
        #expect(metrics.last7dTokens == 700)
        #expect(metrics.last30dTokens == 1200)
        #expect(metrics.allTimeTokens == 2200)
        #expect(metrics.activeDays == 5)
        #expect(metrics.streakDays == 3)
        #expect(metrics.dailyTrend.count == 14)
        #expect(metrics.dailyTrend.last?.tokens == 400)
        #expect(metrics.heatmapWeeks.count == 28)
        #expect(metrics.heatmapWeeks.allSatisfy { $0.count == 7 })
        #expect(metrics.topModels.first?.modelId == "gpt-6.3-astra")
        #expect(metrics.todayProviders.first?.provider == .codex)

        // Streak persists if checked shortly after midnight when "today" has no events yet
        let nextDay = cal.date(byAdding: .day, value: 1, to: todayStart)!.addingTimeInterval(600)
        let metricsAfterMidnight = try await analytics.buildWidgetMetrics(store: store, now: nextDay)
        #expect(metricsAfterMidnight.todayTokens == 0)
        #expect(metricsAfterMidnight.todayModels.isEmpty)
        #expect(metricsAfterMidnight.yesterdayTokens == 400)
        #expect(metricsAfterMidnight.streakDays == 3)
    }
}

@Test("Concurrent refreshes must claim one slot even when forced")
func singleFlightClaim() async {
    let coord = RefreshCoordinator()
    let results = await withTaskGroup(of: Bool.self, returning: Int.self) { group in
        for _ in 0..<32 { group.addTask { await coord.claimRefresh(.codex, now: Date(), force: true) } }
        var total = 0
        for await accepted in group where accepted { total += 1 }
        return total
    }
    #expect(results == 1)
}

@Test("No events, unknown price and partial coverage have distinct labels")
func coverageLabels() {
    func label(_ paid: Int64, _ missing: Int64) -> String {
        CostBreakdown(actualAPIBillUSD: 0, estimatedAPIEquivalentUSD: 0, fixedSubscriptionMonthlyUSD: 0,
                      totalTokens: paid+missing, pricedTokens: paid, unpricedTokens: missing,
                      unpricedModels: [], cacheSavingsUSD: 0).estimateLabel(currency: .USD, rate: 1)
    }
    #expect(label(0,0) == "—")
    #expect(label(0,10) == "未定价")
    #expect(label(5,5).contains("≥"))
    #expect(!label(10,0).contains("≥"))
}

@Test("Distinguish Claude from Antigravity pools, never treat an expired window as current")
func quotaIdentityAndReset() {
    let now = Date()
    func window(_ provider: ProviderID) -> QuotaWindowSnapshot {
        QuotaWindowSnapshot(provider: provider, accountHash: "test", poolId: "claude", poolName: "Claude",
            windowId: "session", windowLabel: "session", remainingPercent: 45,
            resetsAt: now, sourceKind: "test", capturedAt: now.addingTimeInterval(-1))
    }
    #expect(window(.claude).metricID == .session)
    #expect(window(.antigravity).metricID == .claudePool)
    var state = ProviderQuotaState(provider: .claude, health: .init(provider: .claude, status: .normal, sourceLabel: "test"), windows: [window(.claude)])
    #expect(!state.requiresConfirmation(at: now.addingTimeInterval(-1)))
    #expect(state.requiresConfirmation(at: now))
    state.health.missedRefreshes = 1
    #expect(state.requiresConfirmation(at: now.addingTimeInterval(-1)))
}

extension PulseCoreTests {
    @Test("A historical range must not drop current-cycle spend or leak it into historical totals")
    func independentBillingCycle() async throws {
        let store = try PulseSQLiteStore(databaseURL: makeTempDBURL())
        let now = Date()
        let engine = AnalyticsEngine(pricing: .loadDefault())
        let sub = SubscriptionConfig(provider: .codex, planName: "Plus", monthlyAmount: 20, billingDay: 31, enabled: true)
        let event = UsageEvent(eventId: "billing", provider: .codex, accountHash: "h", sourceKind: "codex_tur",
            sessionId: "s", projectPath: nil, modelId: "gpt-6.3-astra", timestamp: now,
            localDay: PulseDateHelpers.localDayString(from: now, calendar: .current), localHour: 8,
            inputTokens: 100000, cachedInputTokens: 0, outputTokens: 100, totalTokens: 100100)
        let emptyKey = await store.usageCacheKey()
        try await store.upsertUsageEvents([event])
        let firstKey = await store.usageCacheKey()
        #expect(firstKey != emptyKey)
        try await store.upsertUsageEvents([event])
        #expect(await store.usageCacheKey() != firstKey)
        let old = try await engine.buildReport(store: store, startDate: .distantPast, endDate: now.addingTimeInterval(-86400 * 60), isHourly: false, projectGroups: [], subscriptions: [sub])
        let full = try await engine.buildReport(store: store, startDate: now.addingTimeInterval(-86400 * 60), endDate: now.addingTimeInterval(60), isHourly: false, projectGroups: [], subscriptions: [sub])
        #expect(old.cost.totalTokens == 0)
        #expect(full.cost.totalTokens == event.totalTokens)
        #expect(full.cost.estimatedAPIEquivalentUSD > 0)
        #expect(old.subscriptionROIs.first?.cycleAPIEquivalentUSD == full.cost.estimatedAPIEquivalentUSD)
        #expect(full.subscriptionROIs.first?.cycleAPIEquivalentUSD == full.cost.estimatedAPIEquivalentUSD)
        let start = try #require(old.subscriptionROIs.first?.cycleStart)
        #expect(Calendar.current.component(.day, from: start) == Calendar.current.range(of: .day, in: .month, for: start)?.count)
    }

    @Test("Today's unknown model must not look like a zero dollar bill")
    func todayUnknownPrice() async throws {
        let store = try PulseSQLiteStore(databaseURL: makeTempDBURL())
        let now = Date()
        try await store.upsertUsageEvents([UsageEvent(eventId: "new", provider: .codex, accountHash: "h", sourceKind: "codex_tur",
            sessionId: "s", projectPath: nil, modelId: "unknown-pulse-qa-x987", timestamp: now,
            localDay: "2026-12-19", localHour: 1, inputTokens: 15, cachedInputTokens: 0, outputTokens: 5, totalTokens: 20)])
        let today = try await AnalyticsEngine(pricing: .loadDefault()).buildTodaySummary(store: store, startDate: now.addingTimeInterval(-60), endDate: now.addingTimeInterval(60))
        #expect(today.estimateText(currency: .USD, rate: 1) == "未定价")
        #expect(today.byProvider[.codex]?.estimateText(currency: .USD, rate: 1) == "未定价")
    }
}

@Test("AI Switcher symlinked Codex home resolves once and preserves plain-file preference")
func linkedSessionRoots() throws {
    let fm = FileManager.default
    let base = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let real = base.appendingPathComponent("sessions")
    let alias = base.appendingPathComponent("alias")
    try fm.createDirectory(at: real, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: base) }
    try fm.createSymbolicLink(at: alias, withDestinationURL: real)
    for name in ["rollout-qa.jsonl", "rollout-qa.jsonl.zst"] { try Data().write(to: real.appendingPathComponent(name)) }
    let one = CodexJSONLParser.discoverRolloutFiles(in: [alias])
    #expect(one.map(\.lastPathComponent) == ["rollout-qa.jsonl"])
    #expect(CodexJSONLParser.discoverRolloutFiles(in: [real, alias]) == one)
}
