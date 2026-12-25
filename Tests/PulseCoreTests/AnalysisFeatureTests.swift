import Foundation
import Testing
@testable import PulseCore

private var utc: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }
private func date(_ text: String) -> Date { PulseDateHelpers.parseISO8601(text + "Z")! }

private func event(_ id: String, _ time: String, provider: ProviderID = .codex, session: String = "s1", project: String? = nil, model: String = "model-a",
                   input: Int64 = 1000, cached: Int64 = 0, output: Int64 = 0, tier: String? = nil) -> UsageEvent {
    let stamp = date(time)
    return UsageEvent(eventId: id, provider: provider, accountHash: "a", sourceKind: "test", sessionId: session, projectPath: project, modelId: model,
                      timestamp: stamp, localDay: PulseDateHelpers.localDayString(from: stamp, calendar: utc), localHour: utc.component(.hour, from: stamp),
                      inputTokens: input, cachedInputTokens: cached, outputTokens: output, totalTokens: input + output, serviceTier: tier)
}

private func makeStore(_ events: [UsageEvent]) async throws -> PulseSQLiteStore {
    let store = try PulseSQLiteStore(databaseURL: FileManager.default.temporaryDirectory.appendingPathComponent("analysis-\(UUID().uuidString).sqlite"))
    try await store.upsertUsageEvents(events)
    return store
}

private let prices = PricingEngine(builtInRules: [
    PricingRule(model: "model-a", inputPerMTok: 10, outputPerMTok: 50, cacheReadPerMTok: 1, cacheWritePerMTok: 0, effectiveDate: "2026-01-01", source: "test"),
    PricingRule(model: "model-b", inputPerMTok: 2, outputPerMTok: 10, cacheReadPerMTok: 0.2, cacheWritePerMTok: 0, effectiveDate: "2026-01-01", source: "test"),
    PricingRule(model: "model-long", inputPerMTok: 1, outputPerMTok: 1, cacheReadPerMTok: 1, cacheWritePerMTok: 0, longContextThresholdInputTokens: 5000,
                longContextInputMultiplier: 2, longContextOutputMultiplier: 2, effectiveDate: "2026-01-01", source: "test")
])

@Suite("Growth, recap and price comparison")
struct AnalysisFeatureTests {
    private let engine = AnalyticsEngine(pricing: prices, calendar: utc)
    private func range(_ from: String, _ to: String) -> DateInterval { DateInterval(start: date(from + "T00:00:00"), end: date(to + "T00:00:00")) }

    @Test("The parts of a change add up to it, and name the factor that really changed")
    func growth() async throws {
        var events = (0..<10).map { event("a\($0)", "2026-12-01T10:00:0\($0)", session: "old\($0 % 2)", project: "/work/one") }
        events += (0..<30).map { event("b\($0)", "2026-12-08T10:00:\($0 + 10)", session: "new\($0 % 6)", project: $0 < 10 ? "/work/one" : "/work/two", model: $0 < 10 ? "model-a" : "model-b") }
        let store = try await makeStore(events)
        func profile(_ from: String, _ to: String) async throws -> UsageProfile {
            try await engine.profile(store: store, in: range(from, to), selection: UsageSelection(), projectGroups: [])
        }
        let growth = GrowthAnalysis(before: try await profile("2026-12-01", "2026-12-08"), after: try await profile("2026-12-08", "2026-12-15"))
        #expect(growth.change == 20_000)
        #expect(growth.effects.reduce(0) { $0 + $1.tokens } == 20_000)
        #expect(growth.mainEffect?.factor == .sessions)      // 2 to 6 sessions, five calls each, 1000 tokens per call
        #expect(growth.effects.first { $0.factor == .tokensPerCall }?.tokens == 0)
        #expect(growth.models.map(\.id) == ["model-b"])      // model-a did not change
        #expect(growth.models.first?.isNew == true)
        #expect(growth.projects.map(\.name) == ["two"])
        let cost = try #require(growth.cost)
        #expect(abs(cost.volume + cost.rate - cost.change) < 1e-12)
        #expect(abs(cost.change - (0.1 + 0.04 - 0.1)) < 1e-9)
        #expect(cost.volume > 0 && cost.rate < 0 && !cost.leavesOut)            // more tokens, cheaper model
    }

    @Test("Nothing is explained without an earlier period, and a cost change leaves out usage without a price")
    func growthLimits() async throws {
        let store = try await makeStore([event("a", "2026-12-08T10:00:00"), event("b", "2026-12-15T10:00:00", model: "unknown-model"),
                                         event("c", "2026-12-22T10:00:00", input: 2000), event("d", "2026-12-22T11:00:00", model: "unknown-model", input: 9000)])
        let empty = UsageProfile()
        let first = try await engine.profile(store: store, in: range("2026-12-08", "2026-12-15"), selection: UsageSelection(), projectGroups: [])
        let second = try await engine.profile(store: store, in: range("2026-12-15", "2026-12-22"), selection: UsageSelection(), projectGroups: [])
        #expect(GrowthAnalysis(before: empty, after: first).effects.isEmpty)
        #expect(GrowthAnalysis(before: empty, after: first).ratio == nil)
        #expect(GrowthAnalysis(before: first, after: second).cost == nil)
        #expect(GrowthAnalysis(before: first, after: first).mainEffect == nil)
        let third = try await engine.profile(store: store, in: range("2026-12-22", "2026-12-29"), selection: UsageSelection(), projectGroups: [])
        let cost = try #require(GrowthAnalysis(before: first, after: third).cost)
        #expect(cost.leavesOut && abs(cost.volume - 0.01) < 1e-12 && abs(cost.rate) < 1e-12)
    }

    @Test("Calls above the long context limit are counted with what they cost extra")
    func longContext() async throws {
        let store = try await makeStore([event("a", "2026-12-08T10:00:00", model: "model-long", input: 6000), event("b", "2026-12-08T11:00:00", model: "model-long", input: 4000)])
        let profile = try await engine.profile(store: store, in: range("2026-12-08", "2026-12-09"), selection: UsageSelection(), projectGroups: [])
        #expect(profile.longContextCalls == 1)
        #expect(abs(profile.longContextUSD - 0.006) < 1e-12)
    }

    @Test("Another model is priced for the same tokens, and a model without a price stays without one")
    func simulation() async throws {
        let store = try await makeStore([
            event("a", "2026-12-08T10:00:00", input: 1_000_000, cached: 500_000, output: 100_000),
            event("b", "2026-12-08T11:00:00", model: "model-b", input: 1_000_000)
        ])
        let day = range("2026-12-08", "2026-12-09"), now = date("2026-12-09T00:00:00")
        func run(_ replacing: Set<String>?, _ targets: [String]) async throws -> CostSimulation {
            try await engine.simulate(store: store, in: day, selection: UsageSelection(), projectGroups: [], replacing: replacing, targets: targets, now: now)
        }
        let one = try await run(["model-a"], ["model-a", "model-b", "secret-model"])
        #expect(one.actual.tokens == 1_100_000 && one.calls == 1)
        #expect(one.rows.map(\.model) == ["model-b", "model-a", "secret-model"])
        #expect(abs(one.rows[0].usd - 2.1) < 1e-9)
        #expect(abs(one.rows[1].usd - one.actual.usd) < 1e-9)      // the same model costs the same
        #expect(one.rows[2].rule == nil && one.difference(one.rows[2]) == nil)
        #expect(abs(one.difference(one.rows[0])! + 8.4) < 1e-9)
        #expect(try await run(nil, ["model-b"]).actual.tokens == 2_100_000)
    }

    @Test("A comparison uses list prices, without a surcharge for a faster tier, and refuses a difference to unpriced usage")
    func simulationLimits() async throws {
        let store = try await makeStore([event("a", "2026-12-08T10:00:00", input: 1_000_000, tier: "fast"), event("b", "2026-12-08T11:00:00", model: "unknown", input: 10)])
        let day = range("2026-12-08", "2026-12-09")
        let fast = try await engine.simulate(store: store, in: day, selection: UsageSelection(), projectGroups: [], replacing: ["model-a"], targets: ["model-a"])
        #expect(abs(fast.actual.usd - 20) < 1e-9 && abs(fast.rows[0].usd - 10) < 1e-9)
        let all = try await engine.simulate(store: store, in: day, selection: UsageSelection(), projectGroups: [], targets: ["model-a"])
        #expect(all.actual.unpricedTokens == 10)
        #expect(all.difference(all.rows[0]) == nil)
    }

    @Test("Only a model with a published price is suggested instead of the most expensive one")
    func alternative() async throws {
        func rule(_ model: String, _ input: Double) -> PricingRule {
            PricingRule(model: model, inputPerMTok: input, outputPerMTok: input, cacheReadPerMTok: input, cacheWritePerMTok: 0, effectiveDate: "2026-01-01", source: "test")
        }
        func custom(_ model: String, _ input: Double) -> CustomPricingRecord {
            CustomPricingRecord(modelPattern: model, inputPerMTok: input, outputPerMTok: input, cacheReadPerMTok: input, effectiveDate: "2026-01-01", sourceNote: "")
        }
        // Codex runs codex-auto-review by itself. Nobody can choose it, and its only price is the one the user entered.
        func suggested(_ used: [String], custom prices: [CustomPricingRecord]) async throws -> String? {
            let engine = AnalyticsEngine(pricing: PricingEngine(builtInRules: [rule("gpt-6.3-astra", 10), rule("gpt-6.2-sol", 2)], customRules: prices), calendar: utc)
            let store = try await makeStore(used.enumerated().map { event("\($0.offset)", "2026-12-08T1\($0.offset):00:00", model: $0.element, input: 1_000_000) })
            let day = range("2026-12-08", "2026-12-09")
            let report = try await engine.buildReport(store: store, startDate: day.start, endDate: day.end, isHourly: true, projectGroups: [], subscriptions: [])
            return try await engine.cheaperAlternative(store: store, in: day, selection: UsageSelection(), projectGroups: [], report: report)?.other
        }
        let review = custom("codex-auto-review", 0.2)
        #expect(try await suggested(["gpt-6.3-astra", "gpt-6.2-sol", "codex-auto-review"], custom: [review]) == "gpt-6.2-sol")
        #expect(try await suggested(["gpt-6.3-astra", "codex-auto-review"], custom: [review]) == nil)
        #expect(try await suggested(["gpt-6.3-astra", "gpt-6.2-sol"], custom: [custom("gpt-6.2-sol", 1)]) == "gpt-6.2-sol")
    }

    @Test("Weeks start on Monday, and periods move across month and year ends")
    func periods() {
        let day = date("2026-12-23T12:00:00")
        #expect(RecapPeriod.week.interval(containing: day, calendar: utc) == range("2026-12-21", "2026-12-28"))
        #expect(RecapPeriod.month.interval(containing: day, calendar: utc) == range("2026-12-01", "2027-01-01"))
        #expect(RecapPeriod.year.interval(containing: day, calendar: utc) == range("2026-01-01", "2027-01-01"))
        #expect(RecapPeriod.month.moved(range("2027-01-01", "2027-02-01"), by: -1, calendar: utc) == range("2026-12-01", "2027-01-01"))
        #expect(RecapPeriod.week.moved(range("2026-12-28", "2027-01-04"), by: 1, calendar: utc) == range("2027-01-04", "2027-01-11"))
    }

    @Test("A recap says what the records cover and leaves gaps before them empty instead of zero")
    func recap() async throws {
        let store = try await makeStore([
            event("a", "2026-06-13T09:00:00", session: "s1", project: "/work/one", input: 100), event("b", "2026-06-14T10:00:00", session: "s2", project: "/work/two", input: 300),
            event("c", "2026-08-02T23:00:00", session: "s2", project: nil, model: "model-b", input: 50)
        ])
        let now = date("2026-08-10T12:00:00")
        let interval = RecapPeriod.year.interval(containing: now, calendar: utc)
        let recap = try #require(try await engine.buildRecap(store: store, period: .year, interval: interval, firstDay: "2026-06-13", projectGroups: [], now: now))
        #expect(recap.startsLate && recap.isInProgress)
        #expect(recap.covered == DateInterval(start: date("2026-06-13T00:00:00"), end: now))
        #expect(recap.bars.map(\.tokens) == [nil, nil, nil, nil, nil, 400, 0, 50, nil, nil, nil, nil])
        #expect(recap.use.tokens == 450 && recap.sessions == 2 && recap.calls == 3 && recap.activeDays == 3 && recap.longestStreak == 2)
        #expect(recap.busiestDay?.date == date("2026-06-14T00:00:00"))
        #expect(recap.models.map(\.id) == ["model-a", "model-b"])
        #expect(recap.projects.map(\.name) == ["two", "one"])
        #expect(recap.previous == nil && recap.change == nil)
        let empty = RecapPeriod.month.interval(containing: date("2026-07-05T00:00:00"), calendar: utc)
        #expect(try await engine.buildRecap(store: store, period: .month, interval: empty, firstDay: "2026-06-13", projectGroups: [], now: now) == nil)
    }

    @Test("A running week is compared with the same part of the week before")
    func recapComparison() async throws {
        let store = try await makeStore([
            event("a", "2026-12-07T09:00:00", input: 1), event("b", "2026-12-15T09:00:00", input: 100), event("c", "2026-12-18T09:00:00", input: 900),
            event("d", "2026-12-21T09:00:00", input: 150)
        ])
        let now = date("2026-12-23T12:00:00"), week = RecapPeriod.week.interval(containing: now, calendar: utc)
        let recap = try #require(try await engine.buildRecap(store: store, period: .week, interval: week, firstDay: "2026-12-07", projectGroups: [], now: now))
        #expect(recap.previous?.tokens == 100)
        #expect(recap.change == 0.5)
        let last = try #require(try await engine.buildRecap(store: store, period: .week, interval: RecapPeriod.week.moved(week, by: -1, calendar: utc),
                                                            firstDay: "2026-12-07", projectGroups: [], now: now))
        #expect(!last.isInProgress && last.previous?.tokens == 1)
        #expect(try await engine.buildRecap(store: store, period: .week, interval: RecapPeriod.week.moved(week, by: -2, calendar: utc),
                                            firstDay: "2026-12-07", projectGroups: [], now: now)?.previous == nil)
    }
}

@Suite("Dashboard layout")
struct DashboardLayoutTests {
    @Test("The standard layout keeps the page as it was before it could be changed")
    func standard() {
        #expect(DashboardLayout(saved: nil).rows == [[.summary, .lifetime], [.distribution], [.trend, .heatmap], [.details]])
    }

    @Test("Halves share a row, and a half without a neighbour takes the whole width")
    func rows() {
        var layout = DashboardLayout.standard
        layout[.lifetime].isVisible = false
        #expect(layout.rows == [[.summary], [.distribution], [.trend, .heatmap], [.details]])
        layout[.distribution].isHalf = true        // needs the width
        #expect(!layout[.distribution].isHalf)
        layout.move(.heatmap, to: .summary)
        #expect(layout.rows == [[.heatmap, .summary], [.distribution], [.trend], [.details]])
        for module in DashboardModule.allCases { layout[module].isVisible = false }
        #expect(layout.rows.isEmpty)
    }

    @Test("Moving works like a list")
    func move() {
        var layout = DashboardLayout.standard
        layout.move(from: [0], to: 3)
        #expect(layout.items.prefix(3).map(\.module) == [.lifetime, .distribution, .summary])
        layout.move(from: [2], to: 0)
        #expect(layout == .standard)
    }

    @Test("Saved layouts come back, and unknown, repeated or missing entries do no harm")
    func saving() {
        var layout = DashboardLayout.standard
        layout.move(.details, to: .summary)
        layout[.quotas].isVisible = true
        layout[.trend].isHalf = false
        #expect(DashboardLayout(saved: layout.saved) == layout)
        let strange = DashboardLayout(saved: ["heatmap:full", "weather:half", "heatmap:half:hidden", "", "trend:huge", "details:half"])
        #expect(strange.items.count == DashboardModule.allCases.count)
        #expect(strange.items.prefix(3).map(\.module) == [.heatmap, .trend, .details])
        #expect(strange[.heatmap].isVisible && !strange[.heatmap].isHalf && strange[.trend].isHalf && !strange[.details].isHalf)
        #expect(!strange[.quotas].isVisible)
        #expect(DashboardLayout(saved: []) == .standard)
    }
}

@Suite("One-line quota summary")
struct QuotaSummaryTests {
    private func state(_ provider: ProviderID, _ windows: [(pool: String, window: String, left: Double?)]) -> ProviderQuotaState {
        ProviderQuotaState(
            provider: provider,
            health: .init(provider: provider, status: .normal, sourceLabel: "test"),
            windows: windows.map {
                QuotaWindowSnapshot(provider: provider, accountHash: "a", poolId: $0.pool, poolName: $0.pool, windowId: $0.window,
                                    windowLabel: $0.window, remainingPercent: $0.left, creditsRemaining: 5,
                                    sourceKind: "test", capturedAt: Date(timeIntervalSince1970: 1_800_000_000))
            }
        )
    }

    private func left(_ state: ProviderQuotaState, pool: String = "gemini") -> [Double?]? {
        state.summaryWindows(antigravityPool: pool).map { [$0.session?.remainingPercent, $0.weekly?.remainingPercent] }
    }

    @Test("Every tool with a 5-hour or weekly percentage has a summary")
    func toolsWithQuota() {
        #expect(left(state(.claude, [("claude", "session", 73), ("claude", "weekly", 86)])) == [73, 86])
        #expect(left(state(.commandCode, [("commandcode", "session", 40), ("commandcode", "credits", nil)])) == [40, nil])
        #expect(left(state(.tokenHarbor, [("tokenharbor", "weekly", 12)])) == [nil, 12])
    }

    @Test("The limit of a single model never stands in for the tool's own quota")
    func modelLimits() {
        #expect(left(state(.claude, [("sonnet", "weekly", 5), ("claude", "session", 73)])) == [73, nil])
        #expect(left(state(.claude, [("sonnet", "weekly", 5), ("fable", "weekly", 9)])) == nil)
        #expect(left(state(.codex, [("spark", "session", 100), ("spark", "weekly", 100)])) == nil)
    }

    @Test("Antigravity shows the chosen model group")
    func antigravityPool() {
        let both = state(.antigravity, [("gemini", "session", 3), ("gemini", "weekly", 28), ("3p", "session", 60), ("3p", "weekly", 70)])
        #expect(left(both) == [3, 28])
        #expect(left(both, pool: "3p") == [60, 70])
        #expect(left(both, pool: "argon") == nil)
    }

    @Test("The daily budget of a credit gateway is not shown as a 5-hour quota")
    func gatewayBudget() {
        #expect(left(state(.customCredits, [("gateway", "session", 80), ("gateway", "weekly", 50)])) == [nil, 50])
        #expect(left(state(.customCredits, [("gateway", "session", 80)])) == nil)
    }

    @Test("Balances and unknown percentages are left out instead of shown as zero")
    func withoutPercentages() {
        #expect(left(state(.deepseek, [("balance-usd", "balance", nil)])) == nil)
        #expect(left(state(.codex, [("codex", "session", nil), ("codex", "weekly", nil)])) == nil)
        #expect(left(state(.claude, [])) == nil)
    }
}

@Suite("Names of the top project and session")
struct UsageHeadlineTests {
    private let harness = "/Users/me/Documents/deepseek-harness/default-workspace"

    private func project(_ path: String?, group: String? = nil) -> ProjectSummary {
        ProjectSummary(id: path ?? "none", displayName: group ?? path.map { ($0 as NSString).lastPathComponent } ?? "未归类用量",
                       paths: path.map { [$0] } ?? [], isUnclassified: path == nil, isGrouped: group != nil, totalTokens: 1,
                       cachedInputTokens: 0, outputTokens: 0, eventCount: 1, estimatedAPIEquivalentUSD: 0)
    }

    private func session(_ provider: ProviderID, _ path: String?, group: String? = nil) -> SessionSummary {
        SessionSummary(provider: provider, sessionId: "s", projectDisplayName: group ?? path.map { ($0 as NSString).lastPathComponent } ?? "未归类用量",
                       projectPath: path, isGrouped: group != nil, primaryModel: "m", lastActive: Date(), totalTokens: 1, eventCount: 1, estimatedAPIEquivalentUSD: 0)
    }

    @Test("The folder a tool uses when no project is chosen is not a project")
    func defaultFolder() {
        #expect(!project(harness).isChosenProject)
        #expect(!project(nil).isChosenProject)
        #expect(project("/Users/me/Documents/apex44").isChosenProject)
    }

    @Test("A project of the same name somewhere else is still a project")
    func sameNameElsewhere() {
        let own = "/Users/me/projects/default-workspace"
        #expect(project(own).isChosenProject)
        #expect(session(.codex, own).headline == "default-workspace")
    }

    @Test("A group keeps its name even when it matches the folder")
    func groupNamedLikeFolder() async throws {
        let store = try await makeStore([event("1", "2026-12-20T01:00:00", project: "/Users/me/myproject/app"),
                                         event("2", "2026-12-20T02:00:00", session: "s2", project: "/Users/me/other/app")])
        let report = try await AnalyticsEngine(pricing: prices, calendar: utc).buildReport(
            store: store, startDate: date("2026-12-20T00:00:00"), endDate: date("2026-12-21T00:00:00"), isHourly: true,
            projectGroups: [ProjectGroup(id: "g", displayName: "app", paths: ["/Users/me/myproject/app"])], subscriptions: [])
        #expect(report.sessions.first { $0.sessionId == "s1" }?.headline == "app")
        #expect(report.sessions.first { $0.sessionId == "s2" }?.headline == "other")
        #expect(Set(report.projects.map(\.headline)) == ["app", "other"])
    }

    @Test("The projects behind a change go by the same names, and the default folder counts as usage without a project")
    func growthNames() async throws {
        let app = "/Users/me/myproject/work/app"
        let store = try await makeStore([
            event("1", "2026-12-20T01:00:00", provider: .deepseek, project: harness, input: 500), event("2", "2026-12-20T02:00:00", input: 40),
            event("3", "2026-12-20T03:00:00", project: app, input: 300), event("4", "2026-12-20T04:00:00", project: "/Users/me/apex44", input: 200),
            event("5", "2026-12-20T05:00:00", project: "/Users/me/other/src", input: 100)
        ])
        func projects(_ groups: [ProjectGroup]) async throws -> [GrowthAnalysis.Shift] {
            let day = DateInterval(start: date("2026-12-20T00:00:00"), end: date("2026-12-21T00:00:00"))
            let profile = try await AnalyticsEngine(pricing: prices, calendar: utc).profile(store: store, in: day, selection: UsageSelection(), projectGroups: groups)
            return GrowthAnalysis(before: UsageProfile(), after: profile).projects
        }
        let plain = try await projects([])
        #expect(plain.map(\.name) == [L("未归类用量"), "myproject", "apex44", "other"])
        #expect(plain.map(\.change) == [540, 300, 200, 100])
        #expect(plain.map(\.fullName) == [L("未归类用量"), app, "/Users/me/apex44", "/Users/me/other/src"])
        let grouped = try await projects([ProjectGroup(id: "g", displayName: "日常问答", paths: [harness]), ProjectGroup(id: "h", displayName: "src", paths: ["/Users/me/other/src"])])
        #expect(grouped.map(\.name) == ["日常问答", "myproject", "apex44", "src", L("未归类用量")])
    }

    @Test("A recap and the advice about one large session use these names too")
    func recapAndAdviceNames() async throws {
        let app = "/Users/me/myproject/work/app", engine = AnalyticsEngine(pricing: prices, calendar: utc)
        func store(largest path: String?) async throws -> PulseSQLiteStore {
            try await makeStore([event("1", "2026-12-20T01:00:00", provider: .deepseek, session: "big", project: path, input: 900),
                                 event("2", "2026-12-20T02:00:00", session: "s2", project: app, input: 300), event("3", "2026-12-20T03:00:00", session: "s3", project: "/Users/me/apex44", input: 200),
                                 event("4", "2026-12-20T04:00:00", session: "s4", input: 100)])
        }
        let month = RecapPeriod.month.interval(containing: date("2026-12-20T00:00:00"), calendar: utc)
        func recap(_ groups: [ProjectGroup]) async throws -> [UsageRecap.Ranked] {
            try #require(try await engine.buildRecap(store: try await store(largest: harness), period: .month, interval: month, firstDay: "2026-12-01",
                                                     projectGroups: groups, now: date("2026-12-21T00:00:00"))).projects
        }
        let plain = try await recap([])
        #expect(plain.map(\.name) == ["myproject", "apex44"])
        #expect(plain.map(\.fullName) == [app, "/Users/me/apex44"])
        #expect(plain.first?.share == 0.2)      // still of everything in the period
        #expect(try await recap([ProjectGroup(id: "g", displayName: "日常问答", paths: [harness])]).map(\.name) == ["日常问答", "myproject", "apex44"])

        func advised(_ path: String?) async throws -> String? {
            let report = try await engine.buildReport(store: try await store(largest: path), startDate: month.start, endDate: month.end, isHourly: false, projectGroups: [], subscriptions: [])
            for case let .dominantSession(_, project, _, _) in UsageAdvice.find(report: report, scan: SessionScan(report.sessions), profile: nil, alternative: nil) { return project }
            return nil
        }
        #expect(try await advised(harness) == "DeepSeek")
        #expect(try await advised(nil) == "DeepSeek")
        #expect(try await advised(app) == "myproject")
    }

    @Test("A session without a project goes by its tool")
    func sessionWithoutProject() {
        #expect(session(.deepseek, harness).headline == "DeepSeek")
        #expect(session(.antigravity, nil).headline == "Antigravity")
        #expect(session(.antigravity, "  ").headline == "Antigravity")
        #expect(session(.codex, "/Users/me/Documents/apex44").headline == "apex44")
    }

    @Test("A folder such as app goes by the parent that tells it apart")
    func genericFolder() {
        let path = "/Users/me/Documents/Codex/2026-12-20/macstat-ui/work/app"
        #expect(project(path).headline == "macstat-ui")
        #expect(session(.claude, path).headline == "macstat-ui")
        #expect(project("/Users/me/myproject/src").headline == "myproject")
        #expect(project("/Users/me/Documents/pulse-polish/Pulse").headline == "Pulse")
    }

    @Test("The folder keeps its own name when no parent says more", arguments: [
        "/Users/me/app", "/Users/me/Documents/app", "/Users/me/Documents/Codex/2026-12-20/app", "/app", "/srv/work/app"
    ])
    func noBetterParent(path: String) {
        #expect(project(path).headline == "app")
    }

    @Test("A name the user gave a project group always wins")
    func groupName() {
        #expect(project(harness, group: "日常问答").isChosenProject)
        #expect(project(harness, group: "日常问答").headline == "日常问答")
        #expect(session(.deepseek, harness, group: "日常问答").headline == "日常问答")
        #expect(project("/Users/me/x/work/app", group: "主应用").headline == "主应用")
    }
}
