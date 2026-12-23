import Foundation
import Testing
@testable import PulseCore

@Suite("Quota and usage alerts")
struct AlertTests {
    private let now = Date(timeIntervalSince1970: 1_797_000_000)
    private let day = 86_400.0

    private func makeStore() throws -> PulseSQLiteStore {
        try PulseSQLiteStore(databaseURL: FileManager.default.temporaryDirectory.appendingPathComponent("alerts-\(UUID().uuidString).sqlite"))
    }

    private func window(_ remaining: Double, reset: TimeInterval, minutes: Int = 300, provider: ProviderID = .codex, at offset: TimeInterval = 0) -> QuotaWindowSnapshot {
        QuotaWindowSnapshot(provider: provider, accountHash: "a", poolId: "codex", poolName: "Codex", windowId: minutes == 300 ? "session" : "weekly",
                            windowLabel: "5 小时窗口", windowMinutes: minutes, remainingPercent: remaining, resetsAt: now.addingTimeInterval(reset),
                            sourceKind: "test", capturedAt: now.addingTimeInterval(offset))
    }

    private func kinds(_ store: PulseSQLiteStore, _ snap: QuotaWindowSnapshot, _ config: AlertsConfig, at offset: TimeInterval = 0, end: TimeInterval? = nil) async -> [String] {
        await QuotaAlertEngine().evaluate(snapshots: [snap], config: config, isOnline: true, isStale: false, store: store,
                                          exhaustion: end.map { [snap.id: now.addingTimeInterval($0)] } ?? [:], now: now.addingTimeInterval(offset)).map(\.kind)
    }

    @Test("A reset time that moves by a few minutes does not repeat an alert, a new cycle does")
    func jitter() async throws {
        let store = try makeStore(), config = AlertsConfig(enabled: true, low20Enabled: true)
        #expect(await kinds(store, window(15, reset: 7200), config) == ["low20"])
        #expect(await kinds(store, window(14, reset: 7320), config, at: 60).isEmpty)
        #expect(await kinds(store, window(12, reset: 7200 - 180), config, at: 120).isEmpty)
        #expect(await kinds(store, window(15, reset: 7200 + 5 * 3600), config, at: 9000) == ["low20"])
    }

    @Test("A weekly quota that resets early is announced, and can run low again")
    func earlyReset() async throws {
        let recovery = AlertsConfig(enabled: true, resetRecoveryEnabled: true), store = try makeStore()
        #expect(await kinds(store, window(10, reset: 0, minutes: 10_080), recovery, at: -60).isEmpty)
        #expect(await kinds(store, window(100, reset: 7 * day, minutes: 10_080), recovery, at: 60) == ["recovery"])
        #expect(await kinds(store, window(3, reset: 7 * day, minutes: 10_080), recovery, at: 2 * day).isEmpty)
        #expect(await kinds(store, window(100, reset: 9 * day, minutes: 10_080), recovery, at: 2 * day + 600) == ["recovery"])

        // The new cycle has to be noticed without recovery alerts as well.
        let low = AlertsConfig(enabled: true, low20Enabled: true, low5Enabled: true, predictiveBurnRateEnabled: true), other = try makeStore()
        #expect(await kinds(other, window(15, reset: 7 * day, minutes: 10_080), low, at: 2 * day) == ["low20"])
        #expect(await kinds(other, window(4, reset: 7 * day, minutes: 10_080), low, at: 2 * day + 60) == ["low5"])
        #expect(await kinds(other, window(4, reset: 7 * day, minutes: 10_080), low, at: 2 * day + 120, end: 3 * day) == ["burn_rate"])
        #expect(await kinds(other, window(100, reset: 9 * day, minutes: 10_080), low, at: 2 * day + 600).isEmpty)
        #expect(await kinds(other, window(60, reset: 9 * day, minutes: 10_080), low, at: 3 * day, end: 4 * day) == ["burn_rate"])
        #expect(await kinds(other, window(15, reset: 9 * day, minutes: 10_080), low, at: 5 * day) == ["low20"])
        #expect(await kinds(other, window(4, reset: 9 * day, minutes: 10_080), low, at: 6 * day) == ["low5"])
        #expect(await kinds(other, window(3, reset: 9 * day + 120, minutes: 10_080), low, at: 6 * day + 60, end: 7 * day).isEmpty)
    }

    @Test("A reset time that keeps moving without a drop in usage does not repeat an alert")
    func slidingReset() async throws {
        let config = AlertsConfig(enabled: true, low20Enabled: true, resetRecoveryEnabled: true)
        for provider in [ProviderID.antigravity, .codex] {
            let store = try makeStore()
            var sent: [String] = []
            for step in 0..<9 {
                let offset = Double(step) * 1800
                sent += await kinds(store, window(15, reset: 18_000 + offset, provider: provider), config, at: offset)
            }
            #expect(sent == ["low20"])
        }
    }

    /// The numbers are from a real log: a session begun with one account and continued with another reports the quota of
    /// the second one under the name of the first. The two then take turns.
    @Test("Readings of two accounts under one name are not a recovery and do not repeat alerts")
    func mixedAccounts() async throws {
        let config = AlertsConfig(enabled: true, low20Enabled: true, resetRecoveryEnabled: true), store = try makeStore()
        var sent: [String] = []
        for step in 0..<12 {
            let offset = Double(step) * 1800
            // Both windows began long before the readings.
            let snap = step.isMultiple(of: 2) ? window(16, reset: 5 * day, minutes: 10_080, at: offset)
                : window(68, reset: 5 * day + 5580, minutes: 10_080, at: offset)
            try await store.insertQuotaSnapshots([snap])
            sent += await kinds(store, snap, config, at: offset)
        }
        #expect(sent == ["low20"])
        // A window that begins after the last reading is a real reset.
        let fresh = window(100, reset: 7 * day + 22_000, minutes: 10_080, at: 22_060)
        try await store.insertQuotaSnapshots([fresh])
        #expect(await kinds(store, fresh, config, at: 22_060) == ["recovery"])
    }

    @Test("Alerts sent by an earlier version still count for their own cycle only")
    func earlierVersion() async throws {
        let config = AlertsConfig(enabled: true, low20Enabled: true), store = try makeStore()
        for (reset, sent) in [(-2 * day, -4 * day), (1 * day, -1 * day)] {
            try await store.recordAlertFired(dedupKey: "old|\(reset)", provider: .codex, accountHash: "a", poolId: "codex", windowId: "weekly", thresholdKind: "low20",
                                             windowResetEpoch: now.addingTimeInterval(reset).timeIntervalSince1970, triggeredAt: now.addingTimeInterval(sent))
        }
        #expect(await kinds(store, window(15, reset: 1 * day + 60, minutes: 10_080), config).isEmpty)
        let other = try makeStore()
        try await other.recordAlertFired(dedupKey: "old", provider: .codex, accountHash: "a", poolId: "codex", windowId: "weekly", thresholdKind: "low20",
                                         windowResetEpoch: now.addingTimeInterval(1 * day).timeIntervalSince1970, triggeredAt: now.addingTimeInterval(-3 * day))
        #expect(await kinds(other, window(15, reset: 3 * day, minutes: 10_080), config) == ["low20"])
        #expect(await kinds(other, window(14, reset: 3 * day, minutes: 10_080), config, at: 60).isEmpty)
        #expect(try await other.fetchRecentAlerts(limit: 2).map(\.kind) == [.low20, .low20])
    }

    @Test("Running low and running out early is one notification that says both")
    func lowAndExhaustion() async throws {
        let store = try makeStore(), config = AlertsConfig(enabled: true, low20Enabled: true, predictiveBurnRateEnabled: true)
        let snap = window(18, reset: 7200)
        let alerts = await QuotaAlertEngine().evaluate(snapshots: [snap], config: config, isOnline: true, isStale: false, store: store,
                                                       exhaustion: [snap.id: now.addingTimeInterval(1800)], now: now)
        #expect(alerts.map(\.kind) == ["low20"])
        #expect(alerts[0].body.contains("30m"))
        #expect(await kinds(store, snap, config, at: 60, end: 1800).isEmpty)
    }

    @Test("Late warnings wait until an hour ahead, or a day ahead for long windows")
    func lead() async throws {
        let late = AlertsConfig(enabled: true, predictiveBurnRateEnabled: true, exhaustionLead: .late)
        let early = AlertsConfig(enabled: true, predictiveBurnRateEnabled: true)
        #expect(await kinds(try makeStore(), window(60, reset: 14_400), late, end: 7200).isEmpty)
        #expect(await kinds(try makeStore(), window(60, reset: 14_400), early, end: 7200) == ["burn_rate"])
        #expect(await kinds(try makeStore(), window(60, reset: 14_400), late, end: 3000) == ["burn_rate"])
        #expect(await kinds(try makeStore(), window(60, reset: 500_000, minutes: 10_080), late, end: 80_000) == ["burn_rate"])
        #expect(await kinds(try makeStore(), window(60, reset: 500_000, minutes: 10_080), late, end: 90_000).isEmpty)
    }

    @Test("A recovery can be limited to quotas that had run low")
    func recovery() async throws {
        for (before, onlyLow, expected) in [(70.0, true, [String]()), (70, false, ["recovery"]), (15, true, ["recovery"])] {
            let store = try makeStore(), config = AlertsConfig(enabled: true, resetRecoveryEnabled: true, recoveryOnlyAfterLow: onlyLow)
            #expect(await kinds(store, window(before, reset: 600), config).isEmpty)
            #expect(await kinds(store, window(100, reset: 600 + 18_000), config, at: 700) == expected)
        }
    }

    @Test("Settings from other versions load, with safe values for what is missing or unknown")
    func config() throws {
        let old = #"{"enabled":true,"low20Enabled":true,"low5Enabled":false,"resetRecoveryEnabled":true,"predictiveBurnRateEnabled":true}"#
        let loaded = try JSONDecoder().decode(AlertsConfig.self, from: Data(old.utf8))
        #expect(loaded == AlertsConfig(enabled: true, low20Enabled: true, resetRecoveryEnabled: true, predictiveBurnRateEnabled: true))
        #expect(!loaded.unusualUsageEnabled && !loaded.recoveryOnlyAfterLow && loaded.exhaustionLead == .early)
        let strange = #"{"enabled":true,"exhaustionLead":"sometimes","unusualUsageLevel":7,"unusualUsageEnabled":"yes","extra":[1]}"#
        #expect(try JSONDecoder().decode(AlertsConfig.self, from: Data(strange.utf8)) == AlertsConfig(enabled: true))
        let full = AlertsConfig(enabled: true, recoveryOnlyAfterLow: true, exhaustionLead: .late, unusualUsageEnabled: true, unusualUsageLevel: .highest)
        #expect(try JSONDecoder().decode(AlertsConfig.self, from: JSONEncoder().encode(full)) == full)
    }

    @Test("Unusual usage needs enough history, a real amount and a clear distance from the ordinary")
    func unusual() {
        // 40 used hours on 10 days, 1M to 10M tokens each
        var past: [Int: Int64] = [:]
        for index in 0..<40 { past[1 + index / 4 * 24 + index % 4] = Int64(index % 10 + 1) * 1_000_000 }
        func check(_ tokens: Int64, _ hours: [Int: Int64], _ level: UnusualUsageLevel = .high) -> UnusualUsage? {
            UnusualUsage(provider: .codex, hours: hours.merging([0: tokens]) { $1 }, level: level)
        }
        var record = past
        record[600] = 40_000_000
        let found = check(30_000_000, past)
        #expect(found?.typical == 6_000_000)
        #expect(found?.factor == 5)
        #expect(check(9_000_000, past) == nil)                                      // not above the busy hours
        #expect(check(15_000_000, past) == nil)                                     // above them, but not three times the middle
        #expect(check(30_000_000, past.filter { $0.key < 24 * 5 }) == nil)          // five days of history
        #expect(check(4_000_000, past.mapValues { $0 / 100 }) == nil)               // rare but small
        #expect(UnusualUsage(provider: .codex, hours: past, level: .high) == nil)   // nothing in the last hour
        #expect(check(30_000_000, record) != nil)
        #expect(check(30_000_000, record, .highest) == nil)
    }

    @Test("Unusual usage is reported once per tool and day, and only for tracked tools")
    func unusualOnce() async throws {
        let store = try makeStore()
        var events: [UsageEvent] = []
        func add(_ provider: ProviderID, _ age: Double, _ tokens: Int64) {
            events.append(UsageEvent(eventId: UUID().uuidString, provider: provider, accountHash: "a", sourceKind: "test", sessionId: "s", modelId: "m",
                                     timestamp: now.addingTimeInterval(-age * 3600), localDay: "2026-12-01", localHour: 0,
                                     inputTokens: tokens, cachedInputTokens: 0, outputTokens: 0, totalTokens: tokens))
        }
        for provider in [ProviderID.codex, .claude] {
            for day in 1...10 { for hour in 0..<3 { add(provider, Double(day * 24 + hour) + 0.5, 1_000_000) } }
            add(provider, 0.2, 6_000_000)
            add(provider, 0.8, 6_000_000)
        }
        try await store.upsertUsageEvents(events)
        let hours = try await store.fetchRecentHours(before: now)
        #expect(hours[.codex]?[0] == 12_000_000)
        #expect(hours[.codex]?.count == 31)
        let config = AlertsConfig(enabled: true, unusualUsageEnabled: true), engine = QuotaAlertEngine()
        let first = await engine.unusualUsage(providers: [.codex], config: config, store: store, now: now)
        #expect(first.map(\.provider) == [.codex])
        #expect(await engine.unusualUsage(providers: [.codex], config: config, store: store, now: now.addingTimeInterval(60)).isEmpty)
        #expect(await engine.unusualUsage(providers: [.claude], config: AlertsConfig(enabled: true), store: store, now: now).isEmpty)
        #expect(await engine.unusualUsage(providers: [.claude], config: AlertsConfig(unusualUsageEnabled: true), store: store, now: now).isEmpty)
        #expect(try await store.fetchRecentAlerts(limit: 5).map(\.kind) == [.unusualUsage])
    }
}
