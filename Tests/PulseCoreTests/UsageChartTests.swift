import Foundation
import Testing
@testable import PulseCore

@Suite("Usage charts say exactly what was recorded")
struct UsageChartTests {
    private var cal: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        return c
    }
    private func at(_ text: String) -> Date { PulseDateHelpers.parseISO8601(text + ":00+08:00")! }
    private func report(_ events: [(String, String, Int64)], from: String, to: String) -> AnalyticsReport {
        AnalyticsEngine(pricing: PricingEngine(), calendar: cal).buildReport(
            events: events.enumerated().map { .fixture(id: "\($0.offset)", at: at($0.element.0), model: $0.element.1, input: $0.element.2, output: 0) },
            startDate: at(from), endDate: at(to), isHourly: false, projectGroups: [], subscriptions: [])
    }

    @Test("The axis is continuous, and periods without records stay distinguishable from zero")
    func continuousAxis() {
        let r = report([("2026-12-01T10:00", "a", 5), ("2026-12-04T10:00", "b", 7)], from: "2026-12-01T00:00", to: "2026-12-06T00:00")
        let s = TrendSeries(report: r, scale: .day, calendar: cal)
        #expect(s.bins.count == 2)
        #expect(s.axis.count == 5)
        #expect(s.axis.map(\.sample.count) == [1, 0, 0, 1, 0])
        #expect(s.axis.reduce(0) { $0 + $1.sample.tokens } == s.total)
        for (a, b) in zip(s.axis, s.axis.dropFirst()) { #expect(a.range.end == b.range.start) }
        #expect(s.summary(1..<4).tokens == 7)
        #expect(s.summary(0..<5).models == ["a": 5, "b": 7])
    }

    @Test("All-time ranges begin at the first record instead of years earlier")
    func trimmedStart() {
        let r = report([("2026-12-01T10:00", "a", 5)], from: "2020-01-01T00:00", to: "2026-12-04T00:00")
        let s = TrendSeries(report: r, scale: .day, trimsStart: true, calendar: cal)
        #expect(s.axis.first?.range.start == at("2026-12-01T00:00"))
        #expect(s.axis.count == 3)
    }

    @Test("Weeks start on Monday and the scale follows the length of the range")
    func scales() {
        let week = TrendScale.week.interval(for: at("2026-12-20T15:00"), calendar: cal) // a Sunday
        #expect(week.start == at("2026-12-14T00:00") && week.end == at("2026-12-21T00:00"))
        func fit(_ from: String, _ to: String) -> TrendScale { .fitting(DateInterval(start: at(from), end: at(to)), columns: 93) }
        #expect(fit("2026-12-20T00:00", "2026-12-21T00:00") == .halfHour)
        #expect(fit("2026-12-20T00:00", "2026-12-23T00:00") == .hour)
        #expect(fit("2026-10-01T00:00", "2026-12-30T00:00") == .day)
        #expect(fit("2026-01-01T00:00", "2026-12-30T00:00") == .week)
        #expect(fit("2020-01-01T00:00", "2026-12-30T00:00") == .month)
    }

    @Test("One huge day does not push every other day into the lightest shade")
    func heatLevels() {
        let days: [Int64] = [10, 20, 30, 40, 50, 60, 70, 100_000]
        let scale = HeatScale(days)
        #expect(days.map(scale.level) == [1, 1, 2, 2, 3, 3, 4, 4])
        #expect(scale.level(0) == 0)
        #expect(HeatScale([5, 5, 5]).level(5) == 4)
        #expect(HeatScale([]).level(0) == 0)
    }

    @Test("A model keeps its colour when others are filtered away")
    func stableColours() {
        let ranking = ["a", "b", "c", "d", "e", "f", "g", "h", "i"]
        let all = SeriesSlots(ranking: ranking, count: 8)
        #expect(all.assign(["a", "b", "c"]) == ["a": 0, "b": 1, "c": 2])
        #expect(all.assign(["c"]) == ["c": 2])
        // "i" would share the first slot with "a"; the bigger model keeps it.
        let both = all.assign(["i", "a"])
        #expect(both["a"] == 0 && both["i"] != 0)
        #expect(all.assign(["i"]) == ["i": 0])
        #expect(Set(all.assign(["never seen", "a"]).values).count == 2)
    }

    @Test("Costs per model travel with the trend, and unknown prices stay unknown")
    func costs() throws {
        let engine = PricingEngine(builtInRules: [PricingRule(model: "a", inputPerMTok: 1, outputPerMTok: 1, cacheReadPerMTok: 1,
                                                              cacheWritePerMTok: 1, effectiveDate: "2026-01-01", source: "")])
        let r = AnalyticsEngine(pricing: engine, calendar: cal).buildReport(
            events: [.fixture(id: "1", at: at("2026-12-01T10:00"), model: "a", input: 1_000_000, output: 0),
                     .fixture(id: "2", at: at("2026-12-01T11:00"), model: "x", input: 1_000_000, output: 0)],
            startDate: at("2026-12-01T00:00"), endDate: at("2026-12-02T00:00"), isHourly: true, projectGroups: [], subscriptions: [])
        let day = TrendSeries(report: r, scale: .day, calendar: cal).summary(0..<1)
        #expect(day.use["a"] == ModelUse(tokens: 1_000_000, usd: 1, unpricedTokens: 0))
        #expect(day.use["x"] == ModelUse(tokens: 1_000_000, usd: 0, unpricedTokens: 1_000_000))
        #expect(day.costLabel(currency: .USD, rate: nil) == "≥$1.00")
    }

    @Test("The previous period has the same length and stops at the same point")
    func previousPeriod() {
        let now = at("2026-12-23T15:00")
        let current = DateInterval(start: at("2026-12-17T00:00"), end: at("2026-12-24T00:00"))
        let before = PulseDateHelpers.previousPeriod(of: current, now: now, calendar: cal)
        #expect(before == DateInterval(start: at("2026-12-10T00:00"), end: at("2026-12-16T15:00")))
        let past = DateInterval(start: at("2026-11-01T00:00"), end: at("2026-11-08T00:00"))
        #expect(PulseDateHelpers.previousPeriod(of: past, now: now, calendar: cal) == DateInterval(start: at("2026-10-25T00:00"), end: at("2026-11-01T00:00")))
    }

    @Test("A small share is never shown as nothing, nor a large one as everything")
    func shareText() {
        #expect(PulseDateHelpers.shareText(0.0028) == "<1%")
        #expect(PulseDateHelpers.shareText(0.9972) == ">99%")
        #expect(PulseDateHelpers.shareText(0) == "0%" && PulseDateHelpers.shareText(1) == "100%")
        #expect(PulseDateHelpers.shareText(0.005) == "1%" && PulseDateHelpers.shareText(0.384) == "38%")
    }
}
