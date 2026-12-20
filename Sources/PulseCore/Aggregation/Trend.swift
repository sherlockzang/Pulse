import Foundation

public enum TrendScale: String, CaseIterable, Sendable {
    case halfHour = "30 分钟", hour = "小时", day = "日", month = "月"
    public func interval(for date: Date, calendar: Calendar = .current) -> DateInterval {
        if self == .halfHour {
            return DateInterval(start: TrendSample.halfHour(date, calendar: calendar), duration: 1800)
        }
        let unit: Calendar.Component = self == .hour ? .hour : self == .month ? .month : .day
        return calendar.dateInterval(of: unit, for: date) ?? DateInterval(start: date, duration: 1800)
    }

    /// Absolute instants distinguish both occurrences of a repeated wall time.
    public static func slots(on date: Date, calendar: Calendar = .current) -> [Date] {
        guard let day = calendar.dateInterval(of: .day, for: date) else { return [] }
        return stride(from: day.start.timeIntervalSince1970, to: day.end.timeIntervalSince1970, by: 1800)
            .map(Date.init(timeIntervalSince1970:))
    }
}

public struct TrendSample: Equatable, Sendable {
    public private(set) var sessions: Set<String> = []
    public private(set) var models: [String: Int64] = [:]
    public private(set) var tokens: Int64 = 0
    public private(set) var count = 0
    public private(set) var estimate = 0.0
    public private(set) var pricedCount = 0

    static func halfHour(_ date: Date, calendar: Calendar) -> Date {
        let offset = Double(calendar.timeZone.secondsFromGMT(for: date))
        return Date(timeIntervalSince1970: floor((date.timeIntervalSince1970 + offset) / 1800) * 1800 - offset)
    }

    mutating func add(event: UsageEvent, price: Double?) {
        count += 1
        sessions.insert("\(event.provider.rawValue):\(event.sessionId)")
        tokens += event.totalTokens
        models[event.modelId, default: 0] += event.totalTokens
        if let price { estimate += price; pricedCount += 1 }
    }

    mutating func merge(_ sample: TrendSample) {
        sessions.formUnion(sample.sessions)
        count += sample.count
        tokens += sample.tokens
        estimate += sample.estimate
        pricedCount += sample.pricedCount
        for (model, n) in sample.models { models[model, default: 0] += n }
    }
}

public struct TrendBin: Identifiable, Equatable, Sendable {
    public var id: Date { range.start }
    public let range: DateInterval
    public let sample: TrendSample
}

// Adapted from TokenTracker v1.5.62 dashboard/src/lib/trend-stats.js (MIT, see NOTICE).
// Pulse reports total tokens; billable tokens and conversation counts are not interchangeable.
public struct TrendSeries: Sendable {
    public let bins: [TrendBin]
    public let peak: TrendBin?
    public let total: Int64
    public let activeCount: Int

    public init(report: AnalyticsReport, scale: TrendScale, calendar: Calendar = .current) {
        var groups = [Date: TrendSample]()
        for (slot, sample) in report.trendSamples {
            let interval = scale.interval(for: slot, calendar: calendar)
            groups[interval.start, default: TrendSample()].merge(sample)
        }
        bins = groups.keys.sorted().compactMap { date in
            let start = max(date, report.startDate)
            let end = min(scale.interval(for: date, calendar: calendar).end, report.endDate)
            guard start < end, let sample = groups[date] else { return nil }
            return TrendBin(range: DateInterval(start: start, end: end), sample: sample)
        }
        total = bins.reduce(0) { $0 + $1.sample.tokens }
        activeCount = bins.filter { $0.sample.tokens > 0 }.count
        peak = activeCount == 0 ? nil : bins.max { $0.sample.tokens < $1.sample.tokens }
    }
}

public extension SessionSummary {
    func matches(model: String?, company: ModelCompany?, query: String) -> Bool {
        let models = modelsUsed.map(\.modelId) + [primaryModel]
        guard models.contains(where: { id in
            (model == nil || model == id) &&
            (company == nil || ModelCompany.resolve(modelId: id, fallbackProvider: provider) == company)
        }) else { return false }
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return term.isEmpty || ([projectDisplayName, projectPath ?? "", provider.displayName, sessionId] + models)
            .contains { $0.localizedCaseInsensitiveContains(term) }
    }
}

public struct ActivityDays: Sendable {
    private var totals: [Date: (count: Int, tokens: Int64, providers: [ProviderID: Int64])] = [:]
    public init() {}

    mutating func add(day: Date, provider: ProviderID, tokens: Int64) {
        totals[day, default: (0, 0, [:])].count += 1
        totals[day, default: (0, 0, [:])].tokens += tokens
        totals[day, default: (0, 0, [:])].providers[provider, default: 0] += tokens
    }

    func cells(calendar: Calendar) -> [DailyHeatmapCell] {
        let high = max(1, totals.values.map(\.tokens).max() ?? 0)
        return totals.keys.sorted().compactMap { date in
            guard let entry = totals[date] else { return nil }
            let ratio = Double(entry.tokens) / Double(high)
            return DailyHeatmapCell(day: PulseDateHelpers.localDayString(from: date, calendar: calendar),
                date: date, totalTokens: entry.tokens, eventCount: entry.count, providerTotals: entry.providers,
                level: ratio >= 0.65 ? 4 : ratio >= 0.35 ? 3 : ratio >= 0.15 ? 2 : ratio > 0 ? 1 : 0)
        }
    }
}
