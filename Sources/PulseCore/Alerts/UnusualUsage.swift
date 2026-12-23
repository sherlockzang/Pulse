import Foundation

/// How far above the ordinary the last hour has to be before Pulse says something.
public enum UnusualUsageLevel: String, CaseIterable, Codable, Sendable, Identifiable {
    /// Above 95% of the hours in which the tool was used.
    case high
    /// Above every hour of the past four weeks.
    case highest
    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .high: L("高于平时 95% 的时段")
        case .highest: L("超过近 28 天的最高值")
        }
    }
}

/// The last hour of one tool next to its own past. Nothing here says why usage is high, only that it is.
public struct UnusualUsage: Equatable, Sendable {
    public static let historyDays = 28
    /// Without enough history "unusual" means nothing, so nothing is reported.
    static let minimumDays = 7
    static let minimumHours = 20
    /// Small amounts are not worth an interruption, however rare they are.
    static let minimumTokens: Int64 = 5_000_000
    static let minimumFactor = 3.0

    public let provider: ProviderID
    public let tokens: Int64
    /// The middle value of the hours in which the tool was used.
    public let typical: Int64
    public var factor: Double { typical > 0 ? Double(tokens) / Double(typical) : 0 }

    /// - Parameter hours: tokens by the number of full hours before now. 0 is the hour that ends now, and hours without use are missing.
    public init?(provider: ProviderID, hours: [Int: Int64], level: UnusualUsageLevel) {
        let now = hours[0] ?? 0
        let past = hours.filter { $0.key > 0 && $0.value > 0 }
        let days = Set(past.keys.map { $0 / 24 })
        guard now >= Self.minimumTokens, past.count >= Self.minimumHours, days.count >= Self.minimumDays else { return nil }
        let sorted = past.values.sorted()
        let middle = sorted[sorted.count / 2]
        let bar = switch level {
        case .high: sorted[min(sorted.count - 1, Int(Double(sorted.count) * 0.95))]
        case .highest: sorted[sorted.count - 1]
        }
        guard now > bar, Double(now) >= Double(middle) * Self.minimumFactor else { return nil }
        self.provider = provider
        tokens = now
        typical = middle
    }

    /// Once per tool and day, because a busy day has many busy hours.
    public func notification(on day: String, unit: TokenUnitStyle) -> AlertNotificationPayload {
        func amount(_ value: Int64) -> String { PulseDateHelpers.formatCompactTokens(value, unitStyle: unit) }
        let times = factor.formatted(.number.precision(.fractionLength(factor < 10 ? 1 : 0)))
        return AlertNotificationPayload(
            id: Self.key(provider, day: day),
            provider: provider, accountHash: "", poolId: "", windowId: "", kind: AlertKind.unusualUsage.rawValue,
            title: L("\(provider.displayName) · 用量明显高于平时"),
            body: L("过去一小时用了 \(amount(tokens)) Token，是近 28 天活跃时段中位数 \(amount(typical)) 的 \(times) 倍。")
        )
    }

    public static func key(_ provider: ProviderID, day: String) -> String { "unusual:\(provider.rawValue):\(day)" }
}
