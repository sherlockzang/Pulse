import Foundation
import Testing
@testable import PulseCore

@Suite("Session scan")
struct SessionScanTests {
    private func session(_ id: String, provider: ProviderID = .codex, tokens: Int64, calls: Int = 10, cached: Int64? = nil, unpriced: Int64 = 0) -> SessionSummary {
        let hit = cached ?? tokens * 9 / 10
        return SessionSummary(provider: provider, sessionId: id, projectDisplayName: "p", projectPath: nil, primaryModel: "m",
                              lastActive: Date(timeIntervalSince1970: 0), totalTokens: tokens, eventCount: calls, estimatedAPIEquivalentUSD: 1,
                              freshInputTokens: tokens - hit, cachedInputTokens: hit, unpricedTokens: unpriced)
    }

    @Test("The largest sessions are the fewest that hold half of all tokens")
    func heavy() {
        let list = [session("a", tokens: 60), session("b", tokens: 20), session("c", tokens: 10), session("d", tokens: 10)]
        let scan = SessionScan(list)
        #expect(scan.count(.heavy) == 1)
        #expect(scan.contains(list[0], .heavy))
        #expect(scan.heavyShare == 0.6)
        #expect(SessionScan(Array(list.prefix(3))).count(.heavy) == 0, "Too few sessions to rank")
        #expect(SessionScan([]).count(.heavy) == 0)
    }

    @Test("Low cache use needs enough input, enough calls and a tool that reports caching")
    func lowCache() {
        let good = session("good", tokens: 2_000_000)
        let low = session("low", tokens: 2_000_000, cached: 100_000)
        let short = session("short", tokens: 2_000_000, calls: 2, cached: 0)
        let small = session("small", tokens: 900_000, cached: 0)
        let silent = session("silent", provider: .gemini, tokens: 5_000_000, cached: 0)
        let scan = SessionScan([good, low, short, small, silent])
        #expect(scan.flags(low).contains(.lowCache))
        for other in [good, short, small, silent] { #expect(!scan.contains(other, .lowCache)) }
    }

    @Test("Large calls are judged against sessions of the same tool, and only when there are enough of them")
    func largeCalls() {
        let usual = (0..<9).map { session("s\($0)", tokens: 500_000) }
        let large = session("large", tokens: 3_000_000)
        let elsewhere = session("elsewhere", provider: .claude, tokens: 3_000_000)
        let scan = SessionScan(usual + [large, elsewhere])
        #expect(scan.contains(large, .largeCalls))
        #expect(scan.typicalCall == [.codex: 50_000])
        #expect(!scan.contains(elsewhere, .largeCalls))
        #expect(scan.count(.largeCalls) == 1)
        #expect(scan.reason(.largeCalls, for: large, unit: .english).contains("6.0 倍"))
    }

    @Test("Reasoning is counted once, whether or not the tool folds it into its output")
    func reasoning() {
        let time = Date(timeIntervalSince1970: 1_790_000_000)
        func event(_ id: String, _ provider: ProviderID, output: Int64, included: Bool) -> UsageEvent {
            UsageEvent(eventId: id, provider: provider, accountHash: "a", sourceKind: "t", sessionId: id, turnId: nil, projectPath: nil, modelId: "m",
                       timestamp: time, localDay: PulseDateHelpers.localDayString(from: time), localHour: 0, inputTokens: 100, cachedInputTokens: 0,
                       cacheWriteTokens: 0, outputTokens: output, reasoningOutputTokens: 30, totalTokens: 150, reasoningIncludedInOutput: included)
        }
        let report = AnalyticsEngine(pricing: PricingEngine()).buildReport(
            events: [event("in", .codex, output: 50, included: true), event("out", .opencode, output: 20, included: false)],
            startDate: time.addingTimeInterval(-60), endDate: time.addingTimeInterval(60), isHourly: true, projectGroups: [], subscriptions: [])
        #expect(report.outputTokens == 100)
        #expect(report.reasoningTokens == 60)
        #expect(report.inputTokens + report.outputTokens == report.cost.totalTokens)
        for session in report.sessions { #expect(session.inputTokens + session.outputTokens == session.totalTokens) }
    }
}
