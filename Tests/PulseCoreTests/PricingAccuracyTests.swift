import Foundation
import Testing
@testable import PulseCore

@Suite("Estimates never treat missing prices as free")
struct PricingAccuracyTests {
    private func openRouter(_ entries: String) -> [PricingRule] {
        PricingEngine.parseOpenRouterModelsJSON(Data(#"{"data":[\#(entries)]}"#.utf8), updatedAt: "2026-12-20")
    }

    private func event(_ model: String, on day: String = "2026-12-19", input: Int64 = 1_000_000, cached: Int64 = 0,
                       output: Int64 = 0, provider: ProviderID = .codex) -> UsageEvent {
        .fixture(id: UUID().uuidString, at: PulseDateHelpers.parseISO8601(day + "T12:00:00Z")!, provider: provider,
                 model: model, input: input, cached: cached, output: output)
    }

    @Test("A catalog entry without a cache price bills cached tokens at the input price")
    func missingCachePrice() {
        let rules = openRouter(#"{"id":"openai/gpt-x","pricing":{"prompt":"0.00001","completion":"0.00002"}}"#)
        let price = PricingEngine(openRouterRules: rules).estimateCost(for: event("openai/gpt-x", cached: 900_000))
        #expect(abs(price.estimatedUSD - 10) < 1e-9)
        #expect(price.cacheSavingsUSD == 0)
    }

    @Test("Local model names without a vendor prefix find their catalog entry")
    func unprefixedNames() {
        let engine = PricingEngine(openRouterRules: openRouter(#"""
        {"id":"anthropic/claude-sonnet-5.5","pricing":{"prompt":"0.000002","completion":"0.00001","input_cache_read":"0.0000001"}},
        {"id":"openai/gpt-5.5","canonical_slug":"openai/gpt-5.5-20260423","pricing":{"prompt":"0.000005","completion":"0.00003","input_cache_read":"0.0000005"}},
        {"id":"openai/gpt-5.5:batch","canonical_slug":"openai/gpt-5.5-20260423","pricing":{"prompt":"0.0000025","completion":"0.000015"}}
        """#))
        #expect(abs(engine.estimateCost(for: event("gpt-5.5")).estimatedUSD - 5) < 1e-9)
        #expect(abs(engine.estimateCost(for: event("claude-sonnet-5-5-medium")).estimatedUSD - 2) < 1e-9)
        // A discounted batch variant shares its canonical name and must not replace the standard price.
        #expect(abs(engine.estimateCost(for: event("openai/gpt-5.5-20260423")).estimatedUSD - 5) < 1e-9)
        #expect(!engine.estimateCost(for: event("codex-auto-review")).isPriced)
    }

    @Test("A custom price starts on its effective date, and the newest one in force wins")
    func customPriceDates() {
        var engine = PricingEngine(builtInRules: [
            PricingRule(model: "m", inputPerMTok: 1, outputPerMTok: 1, cacheReadPerMTok: 1, cacheWritePerMTok: 1,
                        effectiveDate: "2026-01-01", source: "built in")
        ])
        func custom(_ price: Double, from day: String, model: String = "m") -> CustomPricingRecord {
            CustomPricingRecord(modelPattern: model, inputPerMTok: price, outputPerMTok: price, cacheReadPerMTok: price,
                                effectiveDate: day, sourceNote: "")
        }
        engine.customRules = [custom(5, from: "2026-12-10"), custom(3, from: "2026-12-01"), custom(9, from: "2026-12-10", model: "only-custom")]
        #expect(engine.estimateCost(for: event("m", on: "2026-11-20")).estimatedUSD == 1)
        #expect(engine.estimateCost(for: event("m", on: "2026-12-05")).estimatedUSD == 3)
        #expect(engine.estimateCost(for: event("m", on: "2026-12-15")).estimatedUSD == 5)
        #expect(!engine.estimateCost(for: event("only-custom", on: "2026-12-01")).isPriced)
    }

    @Test("Partly priced groups are marked as a lower bound everywhere")
    func partialCoverage() throws {
        let engine = PricingEngine(builtInRules: [
            PricingRule(model: "gpt-known", inputPerMTok: 1, outputPerMTok: 1, cacheReadPerMTok: 1, cacheWritePerMTok: 1,
                        effectiveDate: "2026-01-01", source: "built in")
        ])
        let start = PulseDateHelpers.parseISO8601("2026-12-19T00:00:00Z")!
        let report = AnalyticsEngine(pricing: engine).buildReport(
            events: [event("gpt-known"), event("gpt-unknown")], startDate: start, endDate: start.addingTimeInterval(86_400),
            isHourly: false, projectGroups: [], subscriptions: [])
        let company = try #require(report.companyShares().first)
        #expect(company.costLabel(currency: .USD, rate: nil) == "≥$1.00")
        #expect(report.models.first { $0.modelId == "gpt-known" }?.costLabel(currency: .USD, rate: nil) == "$1.00")
        #expect(report.models.first { $0.modelId == "gpt-unknown" }?.costLabel(currency: .USD, rate: nil) == "未定价")
        #expect(report.modelEfforts.first { $0.modelId == "gpt-unknown" }?.costPerSessionLabel(currency: .USD, rate: nil) == "未定价")
    }

    @Test("Speed figures use every timed request in the range")
    func performanceUsesAllSamples() {
        let start = PulseDateHelpers.parseISO8601("2026-12-19T00:00:00Z")!
        let events = (0..<3000).map { i in
            UsageEvent(eventId: "\(i)", provider: .deepseek, accountHash: "a", sourceKind: "t", sessionId: "s", turnId: nil,
                       projectPath: nil, modelId: "m", timestamp: start.addingTimeInterval(Double(i)), localDay: "2026-12-19", localHour: 8,
                       inputTokens: 1, cachedInputTokens: 0, outputTokens: 10, totalTokens: 11, reasoningIncludedInOutput: true,
                       ttftMs: i < 2000 ? 1000 : 4000, generationMs: 1000)
        }
        let perf = AnalyticsEngine(pricing: PricingEngine()).buildReport(
            events: events, startDate: start, endDate: start.addingTimeInterval(86_400), isHourly: false,
            projectGroups: [], subscriptions: []).sessionPerf
        #expect(perf.timedEventCount == 3000)
        #expect(perf.avgTTFTMs == 2000)
    }
}
