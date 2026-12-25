import Foundation

/// What a period consisted of. Two of these are enough to say where a change came from.
public struct UsageProfile: Equatable, Sendable {
    public struct Part: Equatable, Sendable {
        public var use = ModelUse()
        public var calls = 0
        public var name = ""
    }

    public private(set) var use = ModelUse()
    public private(set) var calls = 0
    public private(set) var inputTokens: Int64 = 0
    public private(set) var cachedTokens: Int64 = 0
    public private(set) var models: [String: Part] = [:]
    public private(set) var projects: [String: Part] = [:]
    /// By session identifier, including the tool.
    public private(set) var sessions: [String: Part] = [:]
    /// Calls charged at the higher price for a long context, and what that added to the estimate.
    public private(set) var longContextCalls = 0
    public private(set) var longContextUSD = 0.0

    public init() {}

    public var tokensPerCall: Double { calls > 0 ? Double(use.tokens) / Double(calls) : 0 }
    public var callsPerSession: Double { sessions.isEmpty ? 0 : Double(calls) / Double(sessions.count) }

    mutating func add(_ event: UsageEvent, price: PricedTokenResult, surcharge: Double, project: (id: String, name: String)) {
        func add(to part: inout Part) {
            part.calls += 1
            part.use.tokens += event.totalTokens
            if price.isPriced { part.use.usd += price.estimatedUSD } else { part.use.unpricedTokens += event.totalTokens }
        }
        var all = Part(use: use, calls: calls)
        add(to: &all)
        use = all.use
        calls = all.calls
        inputTokens += event.inputTokens
        cachedTokens += event.cachedInputTokens
        add(to: &models[event.modelId, default: Part(name: event.modelId)])
        add(to: &projects[project.id, default: Part(name: project.name)])
        add(to: &sessions["\(event.provider.rawValue):\(event.sessionId)", default: Part()])
        if price.usedLongContextTier {
            longContextCalls += 1
            longContextUSD += surcharge
        }
    }
}

/// Splits the change between two periods into parts that add up to it exactly. Every number is measured.
/// It shows which part of the usage grew. It does not claim to know why the user worked that way.
public struct GrowthAnalysis: Equatable, Sendable {
    public enum Factor: String, CaseIterable, Sendable, Identifiable {
        case sessions, callsPerSession, tokensPerCall
        public var id: String { rawValue }
        public var title: String {
            switch self {
            case .sessions: L("会话数")
            case .callsPerSession: L("每个会话的调用次数")
            case .tokensPerCall: L("每次调用的 Token")
            }
        }
    }

    public struct Effect: Equatable, Sendable, Identifiable {
        public var id: Factor { factor }
        public let factor: Factor
        public let before: Double
        public let after: Double
        /// The part of the token change that belongs to this factor.
        public let tokens: Int64
    }

    /// One model or project before and after.
    public struct Shift: Equatable, Sendable, Identifiable {
        public let id: String
        public let name: String
        public let before: ModelUse
        public let after: ModelUse
        /// The folder of a project that is not in a group, because two of them can share a name.
        public var fullName: String { ProjectChoice(id: id, displayName: name).menuLabel }
        public var change: Int64 { after.tokens - before.tokens }
        public var isNew: Bool { before.tokens == 0 && after.tokens > 0 }
        public var isGone: Bool { before.tokens > 0 && after.tokens == 0 }
    }

    public let before: UsageProfile
    public let after: UsageProfile
    /// Empty when one of the periods has no usage, because there is nothing to compare then.
    public let effects: [Effect]
    /// Largest change first.
    public let models: [Shift]
    public let projects: [Shift]

    public var change: Int64 { after.use.tokens - before.use.tokens }
    public var ratio: Double? { before.use.tokens > 0 ? Double(change) / Double(before.use.tokens) : nil }

    public init(before: UsageProfile, after: UsageProfile) {
        self.before = before
        self.after = after
        effects = Self.effects(before, after)
        models = Self.shifts(before.models, after.models)
        projects = Self.shifts(before.projects, after.projects)
    }

    /// The change in the estimate, split into using more or fewer tokens and paying more or less per token.
    /// Only usage with a price takes part, and `leavesOut` says whether there was any without.
    public var cost: (change: Double, volume: Double, rate: Double, leavesOut: Bool)? {
        let tokensBefore = before.use.tokens - before.use.unpricedTokens, tokensAfter = after.use.tokens - after.use.unpricedTokens
        guard before.use.usd > 0, after.use.usd > 0, tokensBefore > 0, tokensAfter > 0 else { return nil }
        let change = after.use.usd - before.use.usd
        let volume = Self.logMean(after.use.usd, before.use.usd) * log(Double(tokensAfter) / Double(tokensBefore))
        return (change, volume, change - volume, before.use.unpricedTokens + after.use.unpricedTokens > 0)
    }

    /// The effect that explains most of the change, in the direction of the change.
    public var mainEffect: Effect? {
        effects.filter { change >= 0 ? $0.tokens > 0 : $0.tokens < 0 }.max { abs($0.tokens) < abs($1.tokens) }
    }

    /// Usage is sessions × calls per session × tokens per call. The logarithmic mean divides a change in such a
    /// product between its factors without leaving a rest, whichever order they are looked at in.
    private static func effects(_ before: UsageProfile, _ after: UsageProfile) -> [Effect] {
        guard before.use.tokens > 0, after.use.tokens > 0 else { return [] }
        let values: [(Factor, Double, Double)] = [
            (.sessions, Double(before.sessions.count), Double(after.sessions.count)),
            (.callsPerSession, before.callsPerSession, after.callsPerSession),
            (.tokensPerCall, before.tokensPerCall, after.tokensPerCall)
        ]
        let mean = logMean(Double(after.use.tokens), Double(before.use.tokens))
        var rest = after.use.tokens - before.use.tokens
        return values.enumerated().map { index, value in
            let part = index == values.count - 1 ? rest : Int64((mean * log(value.2 / value.1)).rounded())
            rest -= part
            return Effect(factor: value.0, before: value.1, after: value.2, tokens: part)
        }
    }

    private static func logMean(_ a: Double, _ b: Double) -> Double {
        abs(a - b) < max(a, b) * 1e-9 ? a : (a - b) / log(a / b)
    }

    private static func shifts(_ before: [String: UsageProfile.Part], _ after: [String: UsageProfile.Part]) -> [Shift] {
        Set(before.keys).union(after.keys).map { id in
            Shift(id: id, name: after[id]?.name ?? before[id]?.name ?? id, before: before[id]?.use ?? ModelUse(), after: after[id]?.use ?? ModelUse())
        }
        .filter { $0.change != 0 }
        .sorted { abs($0.change) == abs($1.change) ? $0.id < $1.id : abs($0.change) > abs($1.change) }
    }
}

/// Something the user could change, with the numbers it rests on. Savings assume the same number of tokens.
public enum UsageAdvice: Equatable, Sendable, Identifiable {
    /// Sessions whose input was rarely served from cache.
    /// `savingUSD` is what they would have cost less at the hit rate of the user's other sessions, if that can be worked out.
    case lowCache(sessions: Int, input: Int64, rate: Double, usual: Double?, savingUSD: Double?)
    /// Sessions that send far more per call than usual for their tool.
    case largeCalls(sessions: Int, tokens: Int64)
    case longContext(calls: Int, extraUSD: Double)
    /// A model with a large part of the cost, next to a cheaper one from the same company.
    case expensiveModel(model: String, usd: Double, share: Double, other: String, otherUSD: Double)
    /// One session made up a large part of the period.
    case dominantSession(id: String, project: String, tokens: Int64, share: Double)
    case unpriced(models: [String], share: Double)

    public var id: String {
        switch self {
        case .lowCache: "lowCache"
        case .largeCalls: "largeCalls"
        case .longContext: "longContext"
        case .expensiveModel: "expensiveModel"
        case .dominantSession: "dominantSession"
        case .unpriced: "unpriced"
        }
    }

    static let minimumSavingUSD = 0.5

    /// - Parameter alternatives: what the usage of a model would have cost with others, cheapest first.
    public static func find(report: AnalyticsReport, scan: SessionScan, profile: UsageProfile?,
                            alternative: (model: String, usd: Double, other: String, otherUSD: Double)?) -> [UsageAdvice] {
        var found: [UsageAdvice] = []
        let total = report.cost.totalTokens
        guard total > 0 else { return [] }

        if let alternative, report.cost.estimatedAPIEquivalentUSD > 0 {
            let share = alternative.usd / report.cost.estimatedAPIEquivalentUSD
            if share >= 0.3, alternative.usd - alternative.otherUSD >= max(minimumSavingUSD, alternative.usd * 0.25) {
                found.append(.expensiveModel(model: alternative.model, usd: alternative.usd, share: share,
                                             other: alternative.other, otherUSD: alternative.otherUSD))
            }
        }
        if let profile, profile.longContextCalls > 0, profile.longContextUSD >= minimumSavingUSD {
            found.append(.longContext(calls: profile.longContextCalls, extraUSD: profile.longContextUSD))
        }
        let low = report.sessions.filter { scan.contains($0, .lowCache) }
        if !low.isEmpty {
            let input = low.reduce(Int64(0)) { $0 + $1.inputTokens }
            let cached = low.reduce(Int64(0)) { $0 + $1.cachedInputTokens }
            let tools = Set(low.map(\.provider)), ids = Set(low.map(\.id))
            let others = report.sessions.filter { tools.contains($0.provider) && !ids.contains($0.id) && $0.eventCount >= SessionScan.minimumCalls && $0.inputTokens > 0 }
            let usual = others.count >= SessionScan.minimumPeers ? others.map(\.cacheHitRate).sorted()[others.count / 2] : nil
            var saving: Double?
            if let usual, low.allSatisfy({ $0.unpricedTokens == 0 && $0.cachedInputTokens > 0 }) {
                saving = low.reduce(0) { sum, session in
                    let perToken = session.cacheSavingsUSD / Double(session.cachedInputTokens)
                    return sum + max(0, usual - session.cacheHitRate) * Double(session.inputTokens) * perToken
                }
            }
            found.append(.lowCache(sessions: low.count, input: input, rate: input > 0 ? Double(cached) / Double(input) : 0,
                                   usual: usual, savingUSD: saving.flatMap { $0 >= minimumSavingUSD ? $0 : nil }))
        }
        let large = report.sessions.filter { scan.contains($0, .largeCalls) }
        if !large.isEmpty { found.append(.largeCalls(sessions: large.count, tokens: large.reduce(0) { $0 + $1.totalTokens })) }
        if report.sessions.count >= 4, let top = report.sessions.first, Double(top.totalTokens) >= Double(total) * 0.25 {
            found.append(.dominantSession(id: top.id, project: top.headline, tokens: top.totalTokens, share: Double(top.totalTokens) / Double(total)))
        }
        if report.cost.unpricedTokens > 0 {
            found.append(.unpriced(models: report.cost.unpricedModels, share: Double(report.cost.unpricedTokens) / Double(total)))
        }
        return found
    }
}
