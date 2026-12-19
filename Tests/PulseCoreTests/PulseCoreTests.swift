import Foundation
import SQLite3
import Testing
@testable import PulseCore

@Suite("PulseCore Verification Suite")
struct PulseCoreTests {

    private func makeTempDBURL() -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("pulse-tests-\(UUID().uuidString)")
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

        let store = try PulseSQLiteStore(databaseURL: makeTempDBURL())
        let adapter = CodexProviderAdapter(store: store, sessionRoots: roots)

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
        #expect(await store.schemaVersion() == 2)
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
}
