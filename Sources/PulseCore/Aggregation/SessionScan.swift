import Foundation

/// Why a session stands out. Each reason is a count or a ratio over the listed sessions, not a guess at the cause.
public enum SessionFlag: String, CaseIterable, Sendable, Identifiable {
    /// One of the largest sessions, which together hold half of all tokens.
    case heavy
    /// Plenty of input, little of it served from cache.
    case lowCache
    /// Each call is far larger than usual for this tool.
    case largeCalls
    /// Some usage has no price, so the estimate is a lower bound.
    case unpriced
    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .heavy: L("用量最大")
        case .lowCache: L("缓存命中低")
        case .largeCalls: L("单次调用偏大")
        case .unpriced: L("含未定价")
        }
    }
}

/// Finds the sessions worth a look in a list of sessions.
public struct SessionScan: Equatable, Sendable {
    static let minimumCalls = 5
    static let minimumPeers = 8
    static let lowCacheInput: Int64 = 1_000_000
    static let lowCacheRate = 0.5
    static let largeCallFactor = 3.0
    static let largeCallTokens: Int64 = 100_000

    private let members: [SessionFlag: Set<String>]
    /// The usual size of a call per tool. Missing when there are too few sessions to say.
    public let typicalCall: [ProviderID: Int64]
    public let heavyShare: Double

    public init(_ sessions: [SessionSummary] = []) {
        var found: [SessionFlag: Set<String>] = [:]
        let total = sessions.reduce(Int64(0)) { $0 + $1.totalTokens }
        var share = 0.0
        if sessions.count >= 4, total > 0 {
            var sum: Int64 = 0
            var heavy = Set<String>()
            for session in sessions.sorted(by: { $0.totalTokens == $1.totalTokens ? $0.id < $1.id : $0.totalTokens > $1.totalTokens }) {
                guard Double(sum) < Double(total) / 2 else { break }
                sum += session.totalTokens
                heavy.insert(session.id)
            }
            found[.heavy] = heavy
            share = Double(sum) / Double(total)
        }

        let steady = sessions.filter { $0.eventCount >= Self.minimumCalls }
        let typical = Dictionary(grouping: steady, by: \.provider).compactMapValues { peers -> Int64? in
            guard peers.count >= Self.minimumPeers else { return nil }
            return peers.map(\.tokensPerCall).sorted()[peers.count / 2]
        }
        // A tool that never reports cached input says nothing about caching.
        let reportsCache = Set(sessions.lazy.filter { $0.cachedInputTokens > 0 }.map(\.provider))
        for session in steady {
            if let usual = typical[session.provider], session.tokensPerCall >= Self.largeCallTokens,
               Double(session.tokensPerCall) >= Double(usual) * Self.largeCallFactor {
                found[.largeCalls, default: []].insert(session.id)
            }
            if reportsCache.contains(session.provider), session.inputTokens >= Self.lowCacheInput, session.cacheHitRate < Self.lowCacheRate {
                found[.lowCache, default: []].insert(session.id)
            }
        }
        for session in sessions where session.unpricedTokens > 0 { found[.unpriced, default: []].insert(session.id) }
        members = found
        typicalCall = typical
        heavyShare = share
    }

    public func count(_ flag: SessionFlag) -> Int { members[flag]?.count ?? 0 }
    public func contains(_ session: SessionSummary, _ flag: SessionFlag) -> Bool { members[flag]?.contains(session.id) == true }
    public func flags(_ session: SessionSummary) -> [SessionFlag] { SessionFlag.allCases.filter { contains(session, $0) } }

    /// What the flag means for the whole list.
    public func summary(_ flag: SessionFlag) -> String {
        switch flag {
        case .heavy: L("用量最大的 \(count(.heavy)) 个会话，合计占当前范围 Token 的 \(Self.percent(heavyShare))")
        case .lowCache: L("输入超过 100 万 Token，但缓存命中率低于 50%")
        case .largeCalls: L("平均每次调用的 Token 达到同一工具会话中位数的 3 倍以上")
        case .unpriced: L("部分模型没有单价，费用只是下限")
        }
    }

    /// The numbers behind a flag for one session.
    public func reason(_ flag: SessionFlag, for session: SessionSummary, unit: TokenUnitStyle) -> String {
        func amount(_ value: Int64) -> String { PulseDateHelpers.formatCompactTokens(value, unitStyle: unit) }
        switch flag {
        case .heavy:
            return L("属于用量最大的 \(count(.heavy)) 个会话，它们合计占当前范围的 \(Self.percent(heavyShare))")
        case .lowCache:
            return L("\(amount(session.inputTokens)) 输入中只有 \(Self.percent(session.cacheHitRate)) 命中缓存")
        case .largeCalls:
            let usual = typicalCall[session.provider] ?? 0
            let times = usual > 0 ? (Double(session.tokensPerCall) / Double(usual)).formatted(.number.precision(.fractionLength(1))) : "—"
            return L("平均每次调用 \(amount(session.tokensPerCall))，是 \(session.provider.displayName) 会话中位数 \(amount(usual)) 的 \(times) 倍")
        case .unpriced:
            return L("\(amount(session.unpricedTokens)) Token 所用模型没有单价，未计入费用估算")
        }
    }

    private static func percent(_ value: Double) -> String { value.formatted(.percent.precision(.fractionLength(0))) }
}

public extension SessionSummary {
    var inputTokens: Int64 { freshInputTokens + cachedInputTokens + cacheWriteTokens }
    var tokensPerCall: Int64 { eventCount > 0 ? totalTokens / Int64(eventCount) : 0 }
}
