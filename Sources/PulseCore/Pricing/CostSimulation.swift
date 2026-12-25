import Foundation

/// What recorded usage would cost at the list prices of other models.
///
/// The token counts stay as they were recorded. A different model would split text into other tokens, answer at another
/// length and cache differently, so the result compares prices and does not predict a bill.
public struct CostSimulation: Equatable, Sendable {
    public struct Row: Equatable, Sendable, Identifiable {
        public var id: String { model }
        public let model: String
        /// Nil when there is no public price for the model.
        public let rule: PricingRule?
        public let usd: Double
        public var company: ModelCompany { ModelCompany.resolve(modelId: model, fallbackProvider: rule?.providerFilter ?? .doubao) }
    }

    /// The usage that was priced again, as Pulse estimates it everywhere else.
    public var actual = ModelUse()
    public var calls = 0
    /// Cheapest first. Models without a price come last.
    public var rows: [Row] = []

    /// The difference to what was used, or nil if either side has no complete price.
    public func difference(_ row: Row) -> Double? {
        row.rule == nil || actual.unpricedTokens > 0 || actual.tokens == 0 ? nil : row.usd - actual.usd
    }
}

extension PricingEngine {
    /// Every model with a price that applies on a day, for choosing what to compare. The list from OpenRouter is separate because it is long.
    public func pricedModels(at date: Date) -> (known: [String], catalog: [String]) {
        var seen = Set<String>(), known: [String] = []
        for rule in allDisplayRules() where seen.insert(rule.model.lowercased()).inserted && resolveRule(for: rule.model, at: date) != nil { known.append(rule.model) }
        return (known, openRouterRules.map(\.model).filter { seen.insert($0.lowercased()).inserted }.sorted())
    }
}

extension PricingEngine {
    /// A short list to start a comparison with: the models that cost most so far, and the newest one of each large company.
    public func suggestedTargets(for used: [ModelSummary], at date: Date, limit: Int = 8) -> [String] {
        var out: [String] = []
        func add(_ name: String) { if out.count < limit, !out.contains(name) { out.append(name) } }
        for model in used.sorted(by: { ($0.estimatedAPIEquivalentUSD, $1.id) > ($1.estimatedAPIEquivalentUSD, $0.id) }) where out.count < limit / 2 {
            if let rule = resolveRule(for: model.modelId, provider: model.provider, at: date) { add(rule.model) }
        }
        let current = pricedModels(at: date).known.compactMap { resolveRule(for: $0, at: date) }
        for company in [ModelCompany.openai, .anthropic, .google, .deepseek] {
            let own = current.filter { ModelCompany.resolve(modelId: $0.model, fallbackProvider: .doubao) == company }
            if let newest = own.max(by: { ($0.effectiveDate, $0.inputPerMTok, $1.model) < ($1.effectiveDate, $1.inputPerMTok, $0.model) }) { add(newest.model) }
        }
        return out
    }
}

extension AnalyticsEngine {
    /// - Parameters:
    ///   - replacing: the models whose usage is priced again. Nil means all of it.
    ///   - targets: the models to compare. They are priced as listed on `now`, without the surcharge of a faster service tier.
    public func simulate(store: PulseSQLiteStore, in range: DateInterval, selection: UsageSelection, projectGroups: [ProjectGroup],
                         replacing: Set<String>? = nil, targets: [String], now: Date = Date()) async throws -> CostSimulation {
        var groups: [String: ProjectGroup] = [:]
        for group in projectGroups { for path in group.paths { groups[path] = group } }
        let rules = targets.map { pricing.resolveRule(for: $0, at: now) }
        var prices = PriceBook(pricing), sums = [Double](repeating: 0, count: targets.count), result = CostSimulation()
        try await store.streamUsageEvents(from: range.start, to: range.end, providers: selection.provider.map { [$0] }) { event in
            if let replacing, !replacing.contains(event.modelId) { return }
            let path = event.projectPath?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard selection.includes(event, group: groups[path]) else { return }
            let price = prices.price(event)
            result.calls += 1
            result.actual.tokens += event.totalTokens
            if price.isPriced { result.actual.usd += price.estimatedUSD } else { result.actual.unpricedTokens += event.totalTokens }
            for (index, rule) in rules.enumerated() {
                guard let rule else { continue }
                sums[index] += PricingEngine.estimateCost(for: event, rule: rule, asListed: true).estimatedUSD
            }
        }
        result.rows = targets.indices.map { CostSimulation.Row(model: targets[$0], rule: rules[$0], usd: sums[$0]) }
            .sorted { a, b in (a.rule == nil ? 1 : 0, a.usd, a.model) < (b.rule == nil ? 1 : 0, b.usd, b.model) }
        return result
    }

    /// The model that cost most, and the cheapest current model of the same company for the same tokens.
    public func cheaperAlternative(store: PulseSQLiteStore, in range: DateInterval, selection: UsageSelection, projectGroups: [ProjectGroup],
                                   report: AnalyticsReport, now: Date = Date()) async throws -> (model: String, usd: Double, other: String, otherUSD: Double)? {
        var costs: [String: ModelUse] = [:]
        for model in report.models {
            costs[model.modelId, default: ModelUse()].usd += model.estimatedAPIEquivalentUSD
            costs[model.modelId, default: ModelUse()].unpricedTokens += model.unpricedTokens
        }
        guard let top = costs.filter({ $0.value.unpricedTokens == 0 }).max(by: { ($0.value.usd, $1.key) < ($1.value.usd, $0.key) }), top.value.usd > 0 else { return nil }
        let company = ModelCompany.resolve(modelId: top.key, fallbackProvider: .doubao)
        // Only models the user already works with. Pulse cannot judge whether another one is good enough for the task.
        // Tools also run models of their own, such as codex-auto-review. They have no published price and cannot be chosen.
        let targets = costs.filter { $0.key != top.key && $0.value.unpricedTokens == 0 && $0.value.usd > 0 && pricing.hasPublishedPrice(for: $0.key)
            && ModelCompany.resolve(modelId: $0.key, fallbackProvider: .doubao) == company }.map(\.key)
        guard company != .other, !targets.isEmpty else { return nil }
        let result = try await simulate(store: store, in: range, selection: selection, projectGroups: projectGroups, replacing: [top.key], targets: targets, now: now)
        guard let best = result.rows.first, best.rule != nil else { return nil }
        return (top.key, result.actual.usd, best.model, best.usd)
    }
}
