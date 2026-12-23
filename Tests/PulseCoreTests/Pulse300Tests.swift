import Foundation
import Testing
@testable import PulseCore

@Suite("Pulse 3.0 · local analytics and credit budgets")
struct Pulse300Tests {
    func calendar(_ zone: String) -> Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: zone)!
        return cal
    }
    func instant(_ iso: String) -> Date { ISO8601DateFormatter().date(from: iso)! }

    func event(_ i: Int, _ date: Date, _ model: String = "gpt-5", _ path: String = "/a/same",
               _ provider: ProviderID = .codex, session: String = "example") -> UsageEvent {
        // Simulate a database imported in a different time zone.
        UsageEvent(eventId: "fixture-\(i)", provider: provider, accountHash: "test", sourceKind: "test",
                   sessionId: session, projectPath: path, modelId: model, timestamp: date, localDay: "1999-07-01",
                   localHour: 4, inputTokens: 10, cachedInputTokens: 0, outputTokens: 2, totalTokens: 12)
    }

    @Test("Exact half-open cross-month scope, filters, series, sessions and export agree")
    func linked() async throws {
        let cal = calendar("Asia/Shanghai")
        let lo = instant("2026-01-31T15:30:00Z")
        let hi = instant("2026-01-31T16:30:00Z")
        let events = [
            event(0, lo.addingTimeInterval(-1)), event(1, lo), event(2, hi.addingTimeInterval(-1)),
            event(3, hi), event(4, lo, "gemini-3"), event(5, lo, "gpt-5", "/b/same"),
            event(6, lo, "gpt-5", "/a/same", .antigravity)
        ]
        let range = PulseDateHelpers.dateRange(for: .custom, customStart: lo, customEnd: hi, exclusiveEnd: true, calendar: cal)
        #expect(range.start == lo && range.end == hi)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { for suffix in ["", "-shm", "-wal"] { try? FileManager.default.removeItem(atPath: url.path + suffix) } }
        let store = try PulseSQLiteStore(databaseURL: url)
        try await store.upsertUsageEvents(events)
        let engine = AnalyticsEngine(pricing: .loadDefault(), calendar: cal)
        let report = try await engine.buildReport(store: store, startDate: lo, endDate: hi, isHourly: true,
            projectGroups: [], subscriptions: [], projectSearchQuery: "SAME", projectID: "path:/a/same",
            providerFilter: .codex, company: .openai)
        let memory = engine.buildReport(events: events, startDate: lo, endDate: hi, isHourly: true,
            projectGroups: [], subscriptions: [], projectSearchQuery: "SAME", projectID: "path:/a/same",
            providerFilter: .codex, company: .openai)
        #expect(memory == report)
        #expect(report.cost.totalTokens == 24)
        #expect(report.eventCount == 2)
        #expect(report.sessions.count == 1 && report.sessions.first?.totalTokens == 24)
        #expect(report.projects.count == 1 && report.projects.first?.totalTokens == 24)
        #expect(report.days.map(\.day) == ["2026-01-31","2026-02-01"])
        #expect(report.hourly24[23] == 12 && report.hourly24[0] == 12)
        for scale in TrendScale.allCases where scale != .week { // both days fall in one week
            let series = TrendSeries(report: report, scale: scale, calendar: cal)
            #expect(series.bins.count == 2)
            #expect(series.total == report.cost.totalTokens)
            #expect(series.bins.first?.range.start == lo)
            #expect(series.bins.last?.range.end == hi)
            #expect(series.bins.flatMap { $0.sample.models.values }.reduce(0,+) == 24)
        }
        let selection = UsageSelection(provider: .codex, query: "same", projectID: "path:/a/same", company: .openai, calendar: cal)
        let export = try await store.exportCSV(from: lo, to: hi, selection: selection)
        #expect(String(decoding: export, as: UTF8.self).split(separator: "\n").count == 3)
        let days = try await store.fetchDailyTotals(since: lo, calendar: cal, provider: .codex, selection: selection)
        #expect(days.map(\.totalTokens) == [12,24])
        #expect(String(decoding: export, as: UTF8.self).contains("2026-01-31,23,"))
        let stats = try await store.fetchLifetimeOverviewStats(now: hi, calendar: cal)
        #expect(stats.activeDays == 2 && stats.firstUsedDay == "2026-01-31")
        let utc = try await store.fetchDailyTotals(since: lo, calendar: calendar("UTC"))
        #expect(utc.count == 1 && utc.first?.eventCount == 6)
    }

    @Test("Project menu follows date and tool scope independently of the selected folder or name")
    func projectMenu() {
        let lo = instant("2026-02-01T00:00:00Z")
        let events = [
            event(1, lo, "gpt-5", "/a/same"), event(2, lo, "gpt-5", "/b/same"),
            event(3, lo, "gemini-pro", "/google"), event(4, lo, "gpt-5", "/other", .antigravity),
            event(5, lo.addingTimeInterval(1800), "gpt-5", "/a/same"),
            event(6, lo.addingTimeInterval(1800), "gpt-5", "/c/other"),
            event(7, lo.addingTimeInterval(1800), "gpt-5", "")
        ]
        let group = ProjectGroup(id: "both", displayName: "Grouped", paths: ["/a/same", "/c/other"])
        let engine = AnalyticsEngine(pricing: .loadDefault(), calendar: calendar("UTC"))
        func report(_ offset: Double, _ id: String?, groups: [ProjectGroup] = []) -> AnalyticsReport {
            engine.buildReport(events: events, startDate: lo.addingTimeInterval(offset),
                endDate: lo.addingTimeInterval(offset + 1800), isHourly: true, projectGroups: groups, subscriptions: [],
                projectID: id, providerFilter: .codex, company: .openai)
        }
        let first = report(0, "path:/b/same")
        #expect(first.projectOptions.map(\.menuLabel) == ["/a/same", "/b/same"])
        #expect(first.projects.count == 1 && first.cost.totalTokens == 12)
        let next = report(1800, "path:/b/same", groups: [group])
        #expect(next.sessions.isEmpty && next.trendSamples.isEmpty)
        #expect(Set(next.projectOptions.map(\.id)) == ["group:both", "__unclassified__"])
        let grouped = report(1800, "group:both", groups: [group])
        #expect(grouped.cost.totalTokens == 24 && grouped.sessions.count == 1)
        #expect(grouped.projects.first?.choice.menuLabel == "Grouped")
        #expect(grouped.projects.first?.sessionCount == grouped.sessions.count)
        #expect(report(1800, "__unclassified__", groups: [group]).cost.totalTokens == 12)
        #expect(report(1800, nil, groups: [group]).cost.totalTokens == 36)
        #expect(report(3600, nil, groups: [group]).projectOptions.isEmpty)
    }

    @Test("DST gaps and repeated half hours, and a non-whole-hour offset")
    func dst() {
        let cal = calendar("America/New_York")
        #expect(TrendScale.slots(on: instant("2026-03-08T12:00:00Z"), calendar: cal).count == 46)
        #expect(TrendScale.slots(on: instant("2026-11-01T12:00:00Z"), calendar: cal).count == 50)
        let lo = instant("2026-11-01T05:00:00Z")
        let hi = instant("2026-11-01T07:00:00Z")
        let events = [event(0,lo),event(1,lo.addingTimeInterval(3600))]
        let report = AnalyticsEngine(pricing: .loadDefault(), calendar: cal).buildReport(events: events,
            startDate: lo, endDate: hi, isHourly: true, projectGroups: [], subscriptions: [])
        #expect(report.buckets.count == 2)
        for bucket in report.buckets {
            let drilled = AnalyticsEngine(pricing: .loadDefault(), calendar: cal).buildReport(events: events,
                startDate: lo, endDate: hi, isHourly: true, projectGroups: [], subscriptions: [], selectedBucketId: bucket.id)
            #expect(drilled.eventCount == 1 && drilled.cost.totalTokens == 12)
        }
        #expect(report.days.count == 1 && report.hourly24[1] == 24)
        for scale in [TrendScale.hour, .halfHour] {
            let series = TrendSeries(report: report, scale: scale, calendar: cal)
            #expect(series.bins.count == 2)
            #expect(series.bins.map(\.id) == [lo,lo.addingTimeInterval(3600)])
        }
        let kathmandu = calendar("Asia/Kathmandu")
        #expect(TrendScale.halfHour.interval(for: lo, calendar: kathmandu).start == lo.addingTimeInterval(-900))
    }

    @Test("No artificial observations, no fabricated price, and mixed-model matching")
    func emptyAndMixed() throws {
        let t = instant("2026-09-01T00:00:00Z")
        let engine = AnalyticsEngine(pricing: .loadDefault())
        let empty = engine.buildReport(events: [event(0,t)], startDate: t, endDate: t, isHourly: true, projectGroups: [], subscriptions: [])
        let series = TrendSeries(report: empty, scale: .halfHour)
        #expect(series.bins.isEmpty && series.peak == nil)
        let events = [event(1,t,"unknown-model-xyz"),event(2,t.addingTimeInterval(7200),"gemini-flash")]
        let report = engine.buildReport(events: events, startDate: t, endDate: t.addingTimeInterval(10000),
                                        isHourly: true, projectGroups: [], subscriptions: [])
        let points = TrendSeries(report: report, scale: .halfHour)
        #expect(points.bins.count == 2)
        #expect(points.bins.first?.sample.pricedCount == 0)
        let session = try #require(report.sessions.first)
        #expect(session.matches(model: "gemini-flash", company: .google, query: "EXAMPLE"))
        #expect(!session.matches(model: "gemini-flash", company: .openai, query: "example"))
        #expect(!session.matches(model: nil, company: nil, query: "no match"))
        #expect(session.matches(model: nil, company: nil, query: ""))
    }

    @Test("Monday and month boundary, leap February, local daylight saving, explicit zero")
    func periods() {
        let cfg = CustomCreditsGatewayConfig(baseURL: "", dailyLimit: 10, deriveLimits: true)
        let monday = instant("2026-05-31T16:00:00Z")
        let windows = GatewayBudget.windows(config: cfg, now: monday, account: "a", today: 3, reportedLimit: nil, history: [:])
        #expect(windows.map(\.billingLimit) == [10,70,300])
        #expect(windows.map(\.creditsRemaining) == [7,67,297])
        #expect(windows.allSatisfy { $0.startsAt == monday })
        #expect(windows.last?.resetsAt == instant("2026-06-30T16:00:00Z"))
        let leap = GatewayBudget.windows(config: cfg, now: instant("2024-02-01T00:00:00Z"), account: "a", today: 0, reportedLimit: nil, history: [:])
        #expect(leap.last?.billingLimit == 290)
        #expect(leap[1].billingUsed == nil && leap[1].creditsRemaining == nil)
        let local = CustomCreditsGatewayConfig(baseURL: "", dailyLimit: 0, weeklyLimit: 1, monthlyLimit: 10,
            weekStart: 1, monthStart: 8, timeZone: calendar("America/New_York").timeZone)
        let dst = GatewayBudget.windows(config: local, now: instant("2026-03-08T07:00:00Z"), account: "b", today: 4, reportedLimit: nil, history: [:])
        #expect(dst[0].resetsAt == instant("2026-03-09T04:00:00Z"))
        #expect(dst[0].billingLimit == 0 && dst[0].usedPercent == nil)
        #expect(dst[1].usedPercent == 100 && dst[1].billingUsed == 4)
        #expect(dst[2].creditsRemaining == 6)
    }

    struct Creds: CredentialStoreProtocol {
        func readSecret(account: String) -> String? { "fixture" }
        func writeSecret(_ value: String, account: String) -> Bool { false }
        func deleteSecret(account: String) -> Bool { false }
    }
    struct HTTP: HTTPClientProtocol {
        let today: String
        let history: String
        let status: Int
        func send(_ request: PulseHTTPRequest) async throws -> PulseHTTPResponse {
            PulseHTTPResponse(statusCode: status, body: Data((request.url.path.hasSuffix("daily-credit") ? history : today).utf8))
        }
    }
    @Test("Gateway compatibility, partial days, invalid payload, disconnect and absent budget")
    func gateway() async {
        func fetch(_ body: String, history: String = "", status: Int = 200, budgets: Bool = true) async -> ProviderFetchResult {
            let adapter = CustomCreditsProviderAdapter(http: HTTP(today: body, history: history, status: status), credentials: Creds()) {
                CustomCreditsGatewayConfig(baseURL: "https://example.invalid", weeklyLimit: budgets ? 99 : nil, monthlyLimit: budgets ? 123 : nil)
            }
            return await adapter.fetchQuota(now: instant("2026-06-02T00:00:00Z"))
        }
        let valid = await fetch(#"{"window":"today","data":[{"credit":1},{"credit":2}]}"#,
                                history: #"{"data":[{"date":"2026-06-01","credit":10},{"date":"2026-06-02","credit":3}]}"#)
        #expect(valid.windows.map(\.billingUsed) == [3,13,13])
        #expect(valid.windows.first?.billingCurrency == "Credit")
        let old = await fetch(#"{"totalCredit":0,"limit":42}"#, budgets: false)
        #expect(old.windows.count == 1 && old.windows.first?.creditsRemaining == 42)
        let missing = await fetch(#"{"data":[]}"#)
        #expect(missing.windows.allSatisfy { !$0.isEmptyPool && $0.billingUsed == nil && $0.creditsRemaining == nil })
        let broken = await fetch("{}", status: 503)
        #expect(broken.status == .stale && broken.windows.isEmpty)
        let partial = await fetch(#"{"total_credit":3}"#, history: #"{"data":[{"date":"2026-06-01","credit":null}]}"#)
        #expect(partial.windows[1].creditsRemaining == nil)
        #expect(GatewayBudget.amount(true) == nil)
        #expect(GatewayBudget.amount(-1) == nil)
    }
}

extension Pulse300Tests {
    @Test("Gemini CLI 5-hour percentage and reset survive alongside historical projection")
    func pace() async throws {
        let t = instant("2026-12-20T03:45:00Z")
        let json = #"{"groups":[{"buckets":[{"id":"gemini-5h","remaining_fraction":0.362,"reset_in_seconds":8220},{"id":"gemini-weekly","remainingFraction":0.59}]}]}"#
        let mapped = AntigravityQuotaMapper.fromOfficialCLIJSON(Data(json.utf8), accountHash: "a", capturedAt: t)
        let latest = try #require(mapped.first)
        #expect(latest.windowMinutes == 300 && latest.windowId == "session")
        #expect(abs((latest.remainingPercent ?? -1) - 36.2) < 1e-9)
        #expect(PulseDateHelpers.formatLocalClock(latest.resetsAt, now: t, calendar: calendar("Asia/Shanghai")) == "14:02")
        #expect(latest.resetsAt == instant("2026-12-20T06:02:00Z"))
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { for suffix in ["", "-shm", "-wal"] { try? FileManager.default.removeItem(atPath: url.path + suffix) } }
        let store = try PulseSQLiteStore(databaseURL: url)
        func sample(_ age: Double, _ used: Double, _ account: String = "a", _ resetOffset: Double = 0) -> QuotaWindowSnapshot {
            QuotaWindowSnapshot(provider: .antigravity, accountHash: account, poolId: "gemini", poolName: "Gemini",
                windowId: "session", windowLabel: "5 小时", windowMinutes: 300, usedPercent: used,
                resetsAt: latest.resetsAt?.addingTimeInterval(resetOffset), sourceKind: latest.sourceKind, capturedAt: t.addingTimeInterval(-age))
        }
        try await store.insertQuotaSnapshots([sample(1200, 54),sample(600, 58, "b"), latest])
        #expect(await store.quotaPace(for: latest) == nil)
        try await store.insertQuotaSnapshots([sample(600, 58)])
        let measured = try #require(await store.quotaPace(for: latest))
        #expect(measured.samples == 3 && measured.span == 1200)
        #expect(abs(measured.pointsPerHour - 29.4) < 0.001)
        #expect(measured.exhaustion(at: t) != nil)
        #expect(measured.exhaustion(at: t.addingTimeInterval(901)) == nil)
        #expect(await store.quotaPace(for: sample(0, 0)) == nil)
        #expect(await store.quotaPace(for: sample(0, 65, "a", 1800)) == nil)
        #expect(await store.quotaPace(for: sample(0, 20)) == nil)
        #expect(await store.quotaPace(for: mapped[1]) == nil)
    }

    @Test("Long ranges preserve all months and all observed slots without truncating or inventing records")
    func longRange() {
        let cal = calendar("Asia/Singapore")
        let start = instant("2024-01-01T00:00:00Z")
        let events = (0..<800).map { i in event(i, start.addingTimeInterval(Double(i) * 86400)) }
        let report = AnalyticsEngine(pricing: .loadDefault(), calendar: cal).buildReport(events: events,
            startDate: start, endDate: start.addingTimeInterval(800 * 86400), isHourly: false, projectGroups: [], subscriptions: [])
        for scale in TrendScale.allCases {
            let trend = TrendSeries(report: report, scale: scale, calendar: cal)
            #expect(trend.total == 9600 && trend.total == report.cost.totalTokens)
            #expect(trend.bins.reduce(0) { $0 + $1.sample.count } == 800)
            #expect(trend.bins.count == (scale == .month ? 27 : scale == .week ? 115 : 800))
        }
    }
}
