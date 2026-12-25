import Foundation

public enum RecapPeriod: String, CaseIterable, Sendable, Identifiable {
    case week, month, year
    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .week: L("周报")
        case .month: L("月报")
        case .year: L("年度报告")
        }
    }

    var component: Calendar.Component {
        switch self {
        case .week: .day
        case .month: .month
        case .year: .year
        }
    }

    /// The calendar week from Monday, month or year that contains a day.
    public func interval(containing date: Date, calendar: Calendar = .current) -> DateInterval {
        switch self {
        case .week: TrendScale.week.interval(for: date, calendar: calendar)
        case .month: TrendScale.month.interval(for: date, calendar: calendar)
        case .year: calendar.dateInterval(of: .year, for: date) ?? DateInterval(start: date, duration: 0)
        }
    }

    /// The period that is `count` steps after this one. Negative numbers go back.
    public func moved(_ interval: DateInterval, by count: Int, calendar: Calendar = .current) -> DateInterval {
        let start = calendar.date(byAdding: component, value: self == .week ? count * 7 : count, to: interval.start) ?? interval.start
        return self.interval(containing: start, calendar: calendar)
    }
}

/// A week, month or year of usage, together with how much of it was recorded.
public struct UsageRecap: Equatable, Sendable {
    public struct Bar: Equatable, Sendable, Identifiable {
        public var id: Date { range.start }
        public let range: DateInterval
        /// Nil when nothing could have been recorded: before the first record or in the future.
        public let tokens: Int64?
    }

    public struct Ranked: Equatable, Sendable, Identifiable {
        public let id: String
        public let name: String
        public let tokens: Int64
        public let share: Double
        /// The folder of a project that is not in a group, because two of them can share a name.
        public var fullName: String { ProjectChoice(id: id, displayName: name).menuLabel }
    }

    public let period: RecapPeriod
    public let interval: DateInterval
    /// The part of the period that the records cover.
    public let covered: DateInterval
    /// The records begin after the period did.
    public let startsLate: Bool
    public let isInProgress: Bool

    public let use: ModelUse
    public let cacheSavingsUSD: Double
    public let cacheHitRate: Double
    public let outputTokens: Int64
    public let calls: Int
    public let sessions: Int
    public let activeDays: Int
    public let longestStreak: Int
    public let busiestDay: (date: Date, tokens: Int64)?
    /// The three hours in a row with the most tokens, by the hour they start.
    public let busiestHours: Int?
    public let bars: [Bar]
    public let models: [Ranked]
    public let tools: [Ranked]
    public let projects: [Ranked]
    public let modelCount: Int
    /// The same stretch of the period before. Nil when the records do not reach back that far.
    public let previous: ModelUse?

    public var change: Double? {
        previous.flatMap { $0.tokens > 0 ? Double(use.tokens - $0.tokens) / Double($0.tokens) : nil }
    }

    public static func == (a: UsageRecap, b: UsageRecap) -> Bool {
        a.period == b.period && a.interval == b.interval && a.covered == b.covered && a.use == b.use && a.calls == b.calls && a.bars == b.bars
            && a.models == b.models && a.tools == b.tools && a.projects == b.projects && a.previous == b.previous
    }

    private static func busiestStart(_ hours: [Int64]) -> Int? {
        guard hours.count == 24 else { return nil }
        var best: (start: Int, tokens: Int64) = (0, 0)
        for start in 0..<24 {
            let tokens = hours[start] + hours[(start + 1) % 24] + hours[(start + 2) % 24]
            if tokens > best.tokens { best = (start, tokens) }
        }
        return best.tokens > 0 ? best.start : nil
    }

    /// Nil when nothing was recorded in the period.
    init?(period: RecapPeriod, interval: DateInterval, report: AnalyticsReport, firstDay: Date, previous: ModelUse?, now: Date, calendar: Calendar) {
        guard report.eventCount > 0 else { return nil }
        self.period = period
        self.interval = interval
        let start = max(interval.start, firstDay), end = max(start, min(interval.end, now))
        covered = DateInterval(start: start, end: end)
        startsLate = firstDay > interval.start
        isInProgress = now < interval.end
        use = ModelUse(tokens: report.cost.totalTokens, usd: report.cost.estimatedAPIEquivalentUSD, unpricedTokens: report.cost.unpricedTokens)
        cacheSavingsUSD = report.cost.cacheSavingsUSD
        cacheHitRate = report.cacheHitRate
        outputTokens = report.outputTokens
        calls = report.eventCount
        sessions = report.sessions.count
        activeDays = report.activeDays
        longestStreak = report.longestStreak
        busiestDay = report.buckets.max { $0.totalTokens < $1.totalTokens }.map { ($0.startDate, $0.totalTokens) }
        busiestHours = Self.busiestStart(report.hourly24)

        let scale: TrendScale = period == .year ? .month : .day
        var totals: [Date: Int64] = [:]
        for bucket in report.buckets { totals[scale.interval(for: bucket.startDate, calendar: calendar).start, default: 0] += bucket.totalTokens }
        var made: [Bar] = [], day = interval.start
        while day < interval.end {
            let range = scale.interval(for: day, calendar: calendar)
            guard range.end > day else { break }
            made.append(Bar(range: range, tokens: range.end <= start || range.start >= end ? nil : totals[range.start] ?? 0))
            day = range.end
        }
        bars = made

        let total = Double(max(1, report.cost.totalTokens))
        func ranked(_ values: [String: (name: String, tokens: Int64)]) -> [Ranked] {
            values.filter { $0.value.tokens > 0 }.sorted { ($0.value.tokens, $1.key) > ($1.value.tokens, $0.key) }.prefix(5)
                .map { Ranked(id: $0.key, name: $0.value.name, tokens: $0.value.tokens, share: Double($0.value.tokens) / total) }
        }
        let byModel = Dictionary(report.models.map { ($0.modelId, (name: $0.modelId, tokens: $0.totalTokens)) }) { ($0.name, $0.tokens + $1.tokens) }
        models = ranked(byModel)
        modelCount = byModel.values.count { $0.tokens > 0 }
        tools = ranked(Dictionary(uniqueKeysWithValues: report.providerShares.map { ($0.provider.rawValue, (name: $0.provider.displayName, tokens: $0.totalTokens)) }))
        projects = ranked(Dictionary(uniqueKeysWithValues: report.projects.filter(\.isChosenProject).map { ($0.id, (name: $0.headline, tokens: $0.totalTokens)) }))
        self.previous = previous
    }
}

extension AnalyticsEngine {
    /// - Parameter firstDay: the local day of the first record, as `YYYY-MM-DD`.
    public func buildRecap(store: PulseSQLiteStore, period: RecapPeriod, interval: DateInterval, firstDay: String,
                           projectGroups: [ProjectGroup], now: Date = Date()) async throws -> UsageRecap? {
        let parts = firstDay.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3, let first = calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2])) else { return nil }
        let report = try await buildReport(store: store, startDate: interval.start, endDate: interval.end, isHourly: false,
                                           projectGroups: projectGroups, subscriptions: [])
        let before = period.moved(interval, by: -1, calendar: calendar)
        var previous: ModelUse?
        if first <= before.start {
            // A period that is still running is compared with as much of the one before.
            var end = before.end
            if now < interval.end {
                let days = calendar.dateComponents([.day, .second], from: interval.start, to: now)
                end = min(before.end, calendar.date(byAdding: days, to: before.start) ?? before.end)
            }
            previous = try await profile(store: store, in: DateInterval(start: before.start, end: end), selection: UsageSelection(), projectGroups: []).use
        }
        return UsageRecap(period: period, interval: interval, report: report, firstDay: first, previous: previous, now: now, calendar: calendar)
    }
}
