import Foundation

public enum TrendScale: String, CaseIterable, Sendable {
    case halfHour = "30 分钟", hour = "小时", day = "日", week = "周", month = "月"
    public var title: String { Localization.text(rawValue) }

    public func interval(for date: Date, calendar: Calendar = .current) -> DateInterval {
        if self == .halfHour {
            return DateInterval(start: TrendSample.halfHour(date, calendar: calendar), duration: 1800)
        }
        if self == .week {
            // Monday, like the calendar heatmap, whatever the region setting says.
            let day = calendar.startOfDay(for: date)
            let start = calendar.date(byAdding: .day, value: -((calendar.component(.weekday, from: day) + 5) % 7), to: day) ?? day
            return DateInterval(start: start, end: calendar.date(byAdding: .day, value: 7, to: start) ?? start.addingTimeInterval(604_800))
        }
        let unit: Calendar.Component = self == .hour ? .hour : self == .month ? .month : .day
        return calendar.dateInterval(of: unit, for: date) ?? DateInterval(start: date, duration: 1800)
    }

    private var approximateLength: TimeInterval {
        switch self {
        case .halfHour: 1800
        case .hour: 3600
        case .day: 86_400
        case .week: 604_800
        case .month: 2_629_800
        }
    }

    public func columns(in range: DateInterval) -> Int { Int((range.duration / approximateLength).rounded(.up)) }

    /// The finest scale that still leaves every column wide enough to see and point at.
    public static func fitting(_ range: DateInterval, columns limit: Int) -> TrendScale {
        allCases.first { $0.columns(in: range) <= limit } ?? .month
    }

    /// Absolute instants distinguish both occurrences of a repeated wall time.
    public static func slots(on date: Date, calendar: Calendar = .current) -> [Date] {
        guard let day = calendar.dateInterval(of: .day, for: date) else { return [] }
        return stride(from: day.start.timeIntervalSince1970, to: day.end.timeIntervalSince1970, by: 1800)
            .map(Date.init(timeIntervalSince1970:))
    }
}

/// What one model used within a period.
public struct ModelUse: Equatable, Sendable {
    public var tokens: Int64 = 0
    public var usd = 0.0
    public var unpricedTokens: Int64 = 0

    public init(tokens: Int64 = 0, usd: Double = 0, unpricedTokens: Int64 = 0) {
        self.tokens = tokens
        self.usd = usd
        self.unpricedTokens = unpricedTokens
    }

    public func costLabel(currency: CurrencyCode, rate: Double?) -> String {
        EstimateText.label(usd: usd, unpricedTokens: unpricedTokens, totalTokens: tokens, currency: currency, rate: rate)
    }
}

public struct TrendSample: Equatable, Sendable {
    public private(set) var sessions: Set<String> = []
    public private(set) var use: [String: ModelUse] = [:]
    public var models: [String: Int64] { use.mapValues(\.tokens) }
    public private(set) var tokens: Int64 = 0
    public private(set) var count = 0
    public private(set) var estimate = 0.0
    public private(set) var pricedCount = 0

    static func halfHour(_ date: Date, calendar: Calendar) -> Date {
        let offset = Double(calendar.timeZone.secondsFromGMT(for: date))
        return Date(timeIntervalSince1970: floor((date.timeIntervalSince1970 + offset) / 1800) * 1800 - offset)
    }

    mutating func add(event: UsageEvent, session: String, price: Double?) {
        count += 1
        sessions.insert(session)
        tokens += event.totalTokens
        func add(_ use: inout ModelUse) {
            use.tokens += event.totalTokens
            if let price { use.usd += price } else { use.unpricedTokens += event.totalTokens }
        }
        add(&use[event.modelId, default: ModelUse()])
        if let price { estimate += price; pricedCount += 1 }
    }

    public func costLabel(currency: CurrencyCode, rate: Double?) -> String {
        guard count > 0 else { return "—" }
        return EstimateText.label(usd: estimate, unpricedTokens: use.values.reduce(0) { $0 + $1.unpricedTokens },
                                  totalTokens: tokens, currency: currency, rate: rate)
    }

    mutating func merge(_ sample: TrendSample) {
        sessions.formUnion(sample.sessions)
        count += sample.count
        tokens += sample.tokens
        estimate += sample.estimate
        pricedCount += sample.pricedCount
        for (model, other) in sample.use {
            func add(_ use: inout ModelUse) {
                use.tokens += other.tokens
                use.usd += other.usd
                use.unpricedTokens += other.unpricedTokens
            }
            add(&use[model, default: ModelUse()])
        }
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
    /// Periods with records.
    public let bins: [TrendBin]
    /// Every period of the range in order. A sample with no calls means nothing was recorded, not zero usage.
    public let axis: [TrendBin]
    public let scale: TrendScale
    public let peak: TrendBin?
    public let total: Int64
    public let activeCount: Int

    public init(report: AnalyticsReport, scale: TrendScale, trimsStart: Bool = false, calendar: Calendar = .current) {
        self.scale = scale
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
        var axis: [TrendBin] = []
        if let first = bins.first {
            let known = Dictionary(uniqueKeysWithValues: bins.map { ($0.range.start, $0) })
            var cursor = trimsStart ? first.range.start : report.startDate
            while cursor < report.endDate, axis.count < Self.axisLimit {
                let end = min(report.endDate, scale == .halfHour && !axis.isEmpty
                    ? cursor.addingTimeInterval(1800) : scale.interval(for: cursor, calendar: calendar).end)
                guard end > cursor else { break }
                axis.append(known[cursor] ?? TrendBin(range: DateInterval(start: cursor, end: end), sample: TrendSample()))
                cursor = end
            }
        }
        self.axis = axis
        total = bins.reduce(0) { $0 + $1.sample.tokens }
        activeCount = bins.filter { $0.sample.tokens > 0 }.count
        peak = activeCount == 0 ? nil : bins.max { $0.sample.tokens < $1.sample.tokens }
    }

    /// About two years of half hours. Longer ranges need a coarser scale.
    public static let axisLimit = 36_000

    /// Everything recorded in a run of periods.
    public func summary(_ range: Range<Int>) -> TrendSample {
        axis[range.clamped(to: axis.indices)].reduce(into: TrendSample()) { $0.merge($1.sample) }
    }
}

/// Shades for the calendar. Each shade holds about a quarter of the days with usage, so a single
/// very busy day cannot wash out all the others.
public struct HeatScale: Equatable, Sendable {
    /// The smallest amount that belongs to shades 2, 3 and 4.
    public let steps: [Int64]

    public init(_ values: [Int64]) {
        let used = values.filter { $0 > 0 }.sorted()
        steps = used.isEmpty ? [] : (1...3).map { used[min(used.count - 1, used.count * $0 / 4)] }
    }

    public func level(_ value: Int64) -> Int {
        guard value > 0, !steps.isEmpty else { return 0 }
        return 1 + steps.filter { value >= $0 }.count
    }
}

/// Gives each model a fixed place in the colour palette, from its rank over all recorded history.
/// Filtering or changing the date must not repaint the models that remain.
public struct SeriesSlots: Equatable, Sendable {
    private let rank: [String: Int]
    private let count: Int

    public init(ranking: [String], count: Int) {
        rank = Dictionary(ranking.enumerated().map { ($0.element, $0.offset) }, uniquingKeysWith: min)
        self.count = max(1, count)
    }

    public func order(_ names: some Sequence<String>) -> [String] {
        names.sorted { a, b in
            let x = rank[a] ?? .max, y = rank[b] ?? .max
            return x == y ? a < b : x < y
        }
    }

    /// Two shown models never share a colour while slots are free; the one used more keeps its own.
    public func assign(_ names: some Sequence<String>) -> [String: Int] {
        var taken = Set<Int>(), slots: [String: Int] = [:]
        for name in order(names) where slots[name] == nil {
            let own = (rank[name] ?? rank.count) % count
            let slot = (0..<count).map { (own + $0) % count }.first { !taken.contains($0) } ?? own
            taken.insert(slot)
            slots[name] = slot
        }
        return slots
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

public extension Sequence where Element == DailyHeatmapCell {
    /// These days with `others` in place of the same dates, and every shade worked out again over the result.
    func replacing(with others: [DailyHeatmapCell]) -> [DailyHeatmapCell] {
        var days = Dictionary(map { ($0.day, $0) }, uniquingKeysWith: { a, _ in a })
        for cell in others { days[cell.day] = cell }
        let scale = HeatScale(days.values.map(\.totalTokens))
        return days.values.sorted { $0.date < $1.date }.map {
            DailyHeatmapCell(day: $0.day, date: $0.date, totalTokens: $0.totalTokens, estimatedUSD: $0.estimatedUSD, eventCount: $0.eventCount,
                             providerTotals: $0.providerTotals, level: scale.level($0.totalTokens))
        }
    }
}

public struct ActivityDays: Sendable {
    private var totals: [Date: (count: Int, tokens: Int64, providers: [ProviderID: Int64])] = [:]
    public init() {}

    mutating func add(day: Date, provider: ProviderID, tokens: Int64) {
        func add(_ entry: inout (count: Int, tokens: Int64, providers: [ProviderID: Int64])) {
            entry.count += 1
            entry.tokens += tokens
            entry.providers[provider, default: 0] += tokens
        }
        add(&totals[day, default: (0, 0, [:])])
    }

    func cells(calendar: Calendar) -> [DailyHeatmapCell] {
        let scale = HeatScale(totals.values.map(\.tokens))
        return totals.keys.sorted().compactMap { date in
            guard let entry = totals[date] else { return nil }
            return DailyHeatmapCell(day: PulseDateHelpers.localDayString(from: date, calendar: calendar),
                date: date, totalTokens: entry.tokens, eventCount: entry.count, providerTotals: entry.providers,
                level: scale.level(entry.tokens))
        }
    }
}
