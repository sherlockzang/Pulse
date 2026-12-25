import Foundation

public struct WidgetMetricsBundle: Sendable {
    public let todayTokens: Int64
    public let yesterdayTokens: Int64
    public let todayDeltaPercent: Double?
    public let todayCostUSD: Double
    public let todayCacheSavingsUSD: Double
    public let todayHasUnpricedUsage: Bool
    public let last7dTokens: Int64
    public let last7dCostUSD: Double
    public let last7dHasUnpricedUsage: Bool
    public let last30dTokens: Int64
    public let last30dCostUSD: Double
    public let last30dHasUnpricedUsage: Bool
    public let allTimeTokens: Int64
    public let modelRanking: [String]
    public let todayProviders: [(provider: ProviderID, tokens: Int64, sharePercent: Double)]
    public let todayModels: [(modelId: String, provider: ProviderID, tokens: Int64, sharePercent: Double)]
    public let topModelsPeriodLabel: String
    public let topModels: [(modelId: String, provider: ProviderID, tokens: Int64, sharePercent: Double)]
    public let dailyTrend: [(day: String, tokens: Int64)]
    public let heatmapWeeks: [[Int]]
    public let activeDays: Int
    public let streakDays: Int
}

public struct AnalyticsEngine: Sendable {
    public let pricing: PricingEngine
    public let calendar: Calendar

    public init(pricing: PricingEngine, calendar: Calendar = .current) {
        self.pricing = pricing
        self.calendar = calendar
    }

    public func buildTodaySummary(
        store: PulseSQLiteStore,
        startDate: Date,
        endDate: Date
    ) async throws -> TodayMenuSummary {
        var prices = PriceBook(pricing)
        var totalTokens: Int64 = 0
        var estimatedUSD = 0.0
        var cacheSavingsUSD = 0.0
        var unpricedModels = Set<String>()
        var eventCount = 0
        var hourly = [Int64](repeating: 0, count: 24)
        var models: [String: Int64] = [:]
        var byProv: [ProviderID: (total: Int64, usd: Double, cached: Int64, input: Int64, count: Int, missing: Int, models: [String: Int64])] = [:]

        try await store.streamUsageEvents(from: startDate, to: endDate) { ev in
            let priced = prices.price(ev)
            totalTokens += ev.totalTokens
            eventCount += 1
            hourly[calendar.component(.hour, from: ev.timestamp)] += ev.totalTokens
            models[ev.modelId, default: 0] += ev.totalTokens
            var p = byProv[ev.provider] ?? (0, 0, 0, 0, 0, 0, [:])
            p.total += ev.totalTokens
            p.cached += ev.cachedInputTokens
            p.input += ev.inputTokens
            p.count += 1
            p.models[ev.modelId, default: 0] += ev.totalTokens
            if priced.isPriced {
                estimatedUSD += priced.estimatedUSD
                cacheSavingsUSD += priced.cacheSavingsUSD
                p.usd += priced.estimatedUSD
            } else {
                p.missing += 1
                unpricedModels.insert(ev.modelId)
            }
            byProv[ev.provider] = p
        }

        let mapped = byProv.mapValues { entry -> ProviderTodaySummary in
            let top = entry.models.max { $0.value < $1.value }?.key
            return ProviderTodaySummary(
                totalTokens: entry.total,
                estimatedUSD: entry.usd,
                cachedInputTokens: entry.cached,
                inputTokens: entry.input,
                topModel: top,
                eventCount: entry.count, unpricedEvents: entry.missing
            )
        }
        return TodayMenuSummary(
            totalTokens: totalTokens,
            estimatedAPIEquivalentUSD: estimatedUSD,
            hasUnpricedUsage: !unpricedModels.isEmpty,
            unpricedModels: unpricedModels.sorted(),
            eventCount: eventCount,
            byProvider: mapped,
            cacheSavingsUSD: cacheSavingsUSD,
            hourly: hourly,
            topModels: models.filter { $0.value > 0 }.sorted { ($0.value, $1.key) > ($1.value, $0.key) }.prefix(5).map {
                TopModelRank(modelId: $0.key, totalTokens: $0.value, share: Double($0.value) / Double(max(1, totalTokens)))
            }
        )
    }

    public func buildReport(
        store: PulseSQLiteStore,
        startDate: Date,
        endDate: Date,
        isHourly: Bool,
        projectGroups: [ProjectGroup],
        subscriptions: [SubscriptionConfig],
        selectedBucketId: String? = nil,
        projectSearchQuery: String = "",
        projectID: String? = nil,
        providerFilter: ProviderID? = nil,
        company: ModelCompany? = nil,
        currencyRatesFromUSD: [CurrencyCode: Double] = [:]
    ) async throws -> AnalyticsReport {
        var acc = Accumulator(
            pricing: pricing,
            calendar: calendar,
            startDate: startDate,
            endDate: endDate,
            isHourly: isHourly,
            projectGroups: projectGroups,
            subscriptions: subscriptions,
            selectedBucketId: selectedBucketId,
            projectSearchQuery: projectSearchQuery,
            projectID: projectID,
            providerFilter: providerFilter,
            company: company,
            currencyRatesFromUSD: currencyRatesFromUSD
        )
        let providers: Set<ProviderID>? = providerFilter.map { [$0] }
        try await store.streamUsageEvents(from: startDate, to: endDate, providers: providers) { ev in
            acc.ingest(ev)
        }
        // The range query already includes the overlap. Price only the missing
        // portions of each current billing cycle without changing chart totals.
        let cycles = acc.cycleRanges
        for (provider, cycle) in cycles {
            if let providerFilter, providerFilter != provider { continue }
            for (lo, hi) in [(cycle.start, min(startDate, cycle.end)), (max(endDate, cycle.start), cycle.end)] where lo < hi {
                try Task.checkCancellation()
                try await store.streamUsageEvents(from: lo, to: hi, providers: [provider]) { event in
                    let price = acc.prices.price(event)
                    if price.isPriced { acc.providerCycleSpend[provider, default: 0] += price.estimatedUSD }
                }
            }
        }
        return acc.finalize()
    }

    public func buildReport(
        events: [UsageEvent],
        startDate: Date,
        endDate: Date,
        isHourly: Bool,
        projectGroups: [ProjectGroup],
        subscriptions: [SubscriptionConfig],
        selectedBucketId: String? = nil,
        projectSearchQuery: String = "",
        projectID: String? = nil,
        providerFilter: ProviderID? = nil,
        company: ModelCompany? = nil,
        currencyRatesFromUSD: [CurrencyCode: Double] = [:]
    ) -> AnalyticsReport {
        var acc = Accumulator(
            pricing: pricing,
            calendar: calendar,
            startDate: startDate,
            endDate: endDate,
            isHourly: isHourly,
            projectGroups: projectGroups,
            subscriptions: subscriptions,
            selectedBucketId: selectedBucketId,
            projectSearchQuery: projectSearchQuery,
            projectID: projectID,
            providerFilter: providerFilter,
            company: company,
            currencyRatesFromUSD: currencyRatesFromUSD
        )
        for ev in events {
            if let providerFilter, ev.provider != providerFilter { continue }
            acc.ingest(ev)
        }
        return acc.finalize()
    }

    /// What a period consisted of, for comparing it with another one under the same filters.
    public func profile(store: PulseSQLiteStore, in range: DateInterval, selection: UsageSelection,
                        projectGroups: [ProjectGroup]) async throws -> UsageProfile {
        var groups: [String: ProjectGroup] = [:]
        for group in projectGroups { for path in group.paths { groups[path] = group } }
        var prices = PriceBook(pricing), profile = UsageProfile(), projects: [String: (id: String, name: String)] = [:]
        try await store.streamUsageEvents(from: range.start, to: range.end, providers: selection.provider.map { [$0] }) { event in
            let path = event.projectPath?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let group = groups[path]
            guard selection.includes(event, group: group) else { return }
            let price = prices.price(event)
            let project = projects[path] ?? group.map { (id: "group:\($0.id)", name: $0.displayName) }
                ?? (path.isEmpty || ProjectFolder.isDefault(path) ? (id: "__unclassified__", name: L("未归类用量")) : (id: "path:\(path)", name: ProjectFolder.name(path)))
            projects[path] = project
            profile.add(event, price: price, surcharge: prices.longContextSurcharge(event, price: price), project: project)
        }
        return profile
    }

    /// Calendar facts shared by every event within one wall-clock hour.
    private struct HourContext {
        let interval: DateInterval
        let dayStart: Date
        let day: String
        let hour: Int
        let weekday: Int // 0=Mon..6=Sun
        let zoneOffset: Double
        let bucketKey: String
        let bucketLabel: String
        let bucketStart: Date

        init(_ date: Date, calendar: Calendar, hourly: Bool) {
            interval = calendar.dateInterval(of: .hour, for: date) ?? DateInterval(start: date, duration: 0)
            dayStart = calendar.startOfDay(for: date)
            day = PulseDateHelpers.localDayString(from: date, calendar: calendar)
            hour = calendar.component(.hour, from: date)
            weekday = (calendar.component(.weekday, from: date) + 5) % 7
            zoneOffset = Double(calendar.timeZone.secondsFromGMT(for: date))
            bucketStart = hourly ? interval.start : dayStart
            bucketKey = hourly ? day + String(format: " %02d:00", hour) + "@" + String(Int(bucketStart.timeIntervalSince1970)) : day
            bucketLabel = hourly ? String(format: L("%02d时"), hour) : String(day.suffix(5))
        }

        func contains(_ date: Date) -> Bool { date >= interval.start && date < interval.end }
        func halfHour(_ date: Date) -> Date {
            Date(timeIntervalSince1970: floor((date.timeIntervalSince1970 + zoneOffset) / 1800) * 1800 - zoneOffset)
        }
    }

    private struct ProjectIdentity {
        let key: String
        let name: String
        let group: ProjectGroup?
        let isUnclassified: Bool
    }

    private struct Accumulator {
        var prices: PriceBook
        private var hourContext: HourContext?
        private var identities: [String: ProjectIdentity] = [:]
        let calendar: Calendar
        let startDate: Date
        let endDate: Date
        let isHourly: Bool
        let pathToGroup: [String: ProjectGroup]
        let subscriptions: [SubscriptionConfig]
        let selectedBucketId: String?
        let selection: UsageSelection
        let providerFilter: ProviderID?
        let currencyRatesFromUSD: [CurrencyCode: Double]

        var activity = ActivityDays()
        var trendSamples: [Date: TrendSample] = [:]
        var bucketMap: [String: BucketAcc] = [:]
        var modelMap: [ModelKey: ModelAcc] = [:]
        var providerMap: [ProviderID: (total: Int64, usd: Double, count: Int)] = [:]
        var projectMap: [String: ProjectAcc] = [:]
        var projectOptions: [String: ProjectChoice] = [:]
        var sessionMap: [String: SessionAcc] = [:]
        var effortMap: [EffortKey: EffortAcc] = [:]
        var activeDaySet = Set<String>()
        var hourly24 = Array(repeating: Int64(0), count: 24)
        var weekday7 = Array(repeating: Int64(0), count: 7) // 0=Mon..6=Sun
        var knownModelTokens: Int64 = 0
        var ttftSamples: [Double] = []
        var tpsSamples: [Double] = []
        var providerCycleSpend: [ProviderID: Double] = [:]
        var cycleRanges: [ProviderID: (start: Date, end: Date, feeUSD: Double)] = [:]

        var overallIn: Int64 = 0
        var overallCached: Int64 = 0
        var overallCacheWrite: Int64 = 0
        var overallOut: Int64 = 0
        var overallReasoning: Int64 = 0
        var overallTotal: Int64 = 0
        var overallPriced: Int64 = 0
        var overallUnpriced: Int64 = 0
        var overallEstimatedUSD = 0.0
        var overallCacheSavingsUSD = 0.0
        var overallActualBillUSD = 0.0
        var unpricedModels = Set<String>()
        var totalEventsSeen = 0

        init(
            pricing: PricingEngine,
            calendar: Calendar,
            startDate: Date,
            endDate: Date,
            isHourly: Bool,
            projectGroups: [ProjectGroup],
            subscriptions: [SubscriptionConfig],
            selectedBucketId: String?,
            projectSearchQuery: String,
            projectID: String?,
            providerFilter: ProviderID?,
            company: ModelCompany?,
            currencyRatesFromUSD: [CurrencyCode: Double]
        ) {
            self.prices = PriceBook(pricing)
            self.calendar = calendar
            self.startDate = startDate
            self.endDate = endDate
            self.isHourly = isHourly
            var map: [String: ProjectGroup] = [:]
            for group in projectGroups {
                for p in group.paths { map[p] = group }
            }
            self.pathToGroup = map
            self.subscriptions = subscriptions.filter { providerFilter == nil || $0.provider == providerFilter }
            self.selectedBucketId = selectedBucketId
            self.selection = UsageSelection(bucketID: selectedBucketId, query: projectSearchQuery, projectID: projectID, company: company, calendar: calendar)
            self.providerFilter = providerFilter
            self.currencyRatesFromUSD = currencyRatesFromUSD

            // Precompute current billing cycle for enabled subscriptions
            let now = Date()
            for sub in subscriptions where sub.enabled {
                let rate = currencyRatesFromUSD[sub.currency] ?? sub.currency.defaultRateFromUSD
                let feeUSD = rate > 0 ? sub.monthlyAmount / rate : 0
                let (cs, ce) = Self.currentBillingCycle(billingDay: sub.billingDay, now: now, calendar: calendar)
                cycleRanges[sub.provider] = (cs, ce, feeUSD)
            }
        }

        private mutating func identity(of path: String?) -> ProjectIdentity {
            let raw = path ?? ""
            if let known = identities[raw] { return known }
            let path = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            let made: ProjectIdentity
            if path.isEmpty {
                made = ProjectIdentity(key: "__unclassified__", name: L("未归类用量"), group: nil, isUnclassified: true)
            } else if let group = pathToGroup[path] {
                made = ProjectIdentity(key: "group:\(group.id)", name: group.displayName, group: group, isUnclassified: false)
            } else {
                made = ProjectIdentity(key: "path:\(path)", name: (path as NSString).lastPathComponent, group: nil, isUnclassified: false)
            }
            identities[raw] = made
            return made
        }

        private mutating func context(of date: Date) -> HourContext {
            if let hourContext, hourContext.contains(date) { return hourContext }
            let made = HourContext(date, calendar: calendar, hourly: isHourly)
            hourContext = made
            return made
        }

        /// Totals are changed in place: copying a summary out and back would copy its session set per event.
        mutating func ingest(_ ev: UsageEvent) {
            let priced = prices.price(ev)

            if let cycle = cycleRanges[ev.provider], ev.timestamp >= cycle.start && ev.timestamp < cycle.end && priced.isPriced {
                providerCycleSpend[ev.provider, default: 0] += priced.estimatedUSD
            }

            guard ev.timestamp >= startDate, ev.timestamp < endDate, selection.matchesScope(ev) else { return }
            let project = identity(of: ev.projectPath)
            // Keep the menu current even when a selected project has no events in the new range.
            if projectOptions[project.key] == nil {
                projectOptions[project.key] = ProjectChoice(id: project.key, displayName: project.name)
            }
            guard selection.matchesProject(ev, group: project.group) else { return }
            totalEventsSeen += 1
            let time = context(of: ev.timestamp)
            let sessionKey = "\(ev.provider.rawValue):\(ev.sessionId)"
            activity.add(day: time.dayStart, provider: ev.provider, tokens: ev.totalTokens)
            trendSamples[time.halfHour(ev.timestamp), default: TrendSample()]
                .add(event: ev, session: sessionKey, price: priced.isPriced ? priced.estimatedUSD : nil)

            update(&bucketMap[time.bucketKey, default: BucketAcc(id: time.bucketKey, label: time.bucketLabel, startDate: time.bucketStart)]) { b in
                b.total += ev.totalTokens
                b.input += ev.inputTokens
                b.cached += ev.cachedInputTokens
                b.cacheWrite += ev.cacheWriteTokens
                b.output += ev.generatedTokens
                b.reasoning += ev.reasoningOutputTokens
                b.fresh += ev.freshInputTokens
                b.count += 1
                b.models[ev.modelId, default: 0] += ev.totalTokens
                if priced.isPriced {
                    b.estimatedUSD += priced.estimatedUSD
                } else {
                    b.unpriced += ev.totalTokens
                }
            }

            overallTotal += ev.totalTokens
            overallIn += ev.inputTokens
            overallCached += ev.cachedInputTokens
            overallCacheWrite += ev.cacheWriteTokens
            overallOut += ev.generatedTokens
            overallReasoning += ev.reasoningOutputTokens
            activeDaySet.insert(time.day)
            hourly24[time.hour] += ev.totalTokens
            weekday7[time.weekday] += ev.totalTokens
            if !ev.modelId.isEmpty && ev.modelId.lowercased() != "unknown" {
                knownModelTokens += ev.totalTokens
            }

            if let actual = ev.actualCostUSD, ev.isAPIBilled {
                overallActualBillUSD += actual
            }
            if priced.isPriced {
                overallPriced += ev.totalTokens
                overallEstimatedUSD += priced.estimatedUSD
                overallCacheSavingsUSD += priced.cacheSavingsUSD
            } else {
                overallUnpriced += ev.totalTokens
                unpricedModels.insert(ev.modelId)
            }

            update(&providerMap[ev.provider, default: (0, 0, 0)]) { p in
                p.total += ev.totalTokens
                p.count += 1
                if priced.isPriced { p.usd += priced.estimatedUSD }
            }

            // Performance samples (TTFT & tokens/sec)
            let generated = Double(ev.generatedTokens)
            let speed = ev.generationMs.flatMap { $0 > 0 ? generated / (Double($0) / 1000) : nil }
            if let ttft = ev.ttftMs { ttftSamples.append(Double(ttft)) }
            if let speed, speed.isFinite, speed > 0, speed < 10_000 { tpsSamples.append(speed) }

            let modelKey = ModelKey(provider: ev.provider, model: ev.modelId)
            update(&modelMap[modelKey, default: ModelAcc(provider: ev.provider, modelId: ev.modelId, isPriced: priced.isPriced, priceSource: priced.source)]) { m in
                m.total += ev.totalTokens
                m.input += ev.inputTokens
                m.cached += ev.cachedInputTokens
                m.cacheWrite += ev.cacheWriteTokens
                m.output += ev.generatedTokens
                m.reasoning += ev.reasoningOutputTokens
                m.count += 1
                m.sessions.insert(ev.sessionId)
                if priced.isPriced {
                    m.isPriced = true
                    m.priceSource = priced.source
                    m.estimatedUSD += priced.estimatedUSD
                    m.cacheSavingsUSD += priced.cacheSavingsUSD
                } else {
                    m.unpriced += ev.totalTokens
                }
            }

            update(&projectMap[project.key, default: ProjectAcc(id: project.key, displayName: project.name,
                                                                isUnclassified: project.isUnclassified, isGrouped: project.group != nil)]) { p in
                if let path = ev.projectPath, !path.isEmpty { p.paths.insert(path) }
                p.total += ev.totalTokens
                p.fresh += ev.freshInputTokens
                p.cached += ev.cachedInputTokens
                p.cacheWrite += ev.cacheWriteTokens
                p.output += ev.generatedTokens
                p.reasoning += ev.reasoningOutputTokens
                p.count += 1
                p.turns += ev.turnCount
                p.compactions += ev.compactionCount
                p.sessions.insert(sessionKey)
                if ev.provider.recordsCompaction { p.compactionSessions.insert(sessionKey) }
                if ev.provider.recordsTurns { p.turnSessions.insert(sessionKey) }
                p.activeDays.insert(time.dayStart)
                if priced.isPriced { p.estimatedUSD += priced.estimatedUSD } else { p.unpriced += 1 }
            }

            update(&sessionMap[sessionKey, default: SessionAcc(
                provider: ev.provider, sessionId: ev.sessionId, projectDisplayName: project.name, projectPath: ev.projectPath, isGrouped: project.group != nil,
                primaryModel: ev.modelId, firstActive: ev.timestamp, lastActive: ev.timestamp
            )]) { s in
                s.total += ev.totalTokens
                s.fresh += ev.freshInputTokens
                s.cached += ev.cachedInputTokens
                s.cacheWrite += ev.cacheWriteTokens
                s.output += ev.generatedTokens
                s.reasoning += ev.reasoningOutputTokens
                s.count += 1
                s.turns += ev.turnCount
                s.compactions += ev.compactionCount
                update(&s.models[ev.modelId, default: ModelUse()]) { use in
                    use.tokens += ev.totalTokens
                    if priced.isPriced { use.usd += priced.estimatedUSD } else { use.unpricedTokens += ev.totalTokens }
                }
                if ev.timestamp < s.firstActive { s.firstActive = ev.timestamp }
                if ev.timestamp >= s.lastActive {
                    s.lastActive = ev.timestamp
                    s.primaryModel = ev.modelId
                }
                if priced.isPriced {
                    s.estimatedUSD += priced.estimatedUSD
                    s.cacheSavingsUSD += priced.cacheSavingsUSD
                } else {
                    s.unpriced += ev.totalTokens
                }
                if let ttft = ev.ttftMs {
                    s.ttftSum += Double(ttft)
                    s.ttftCount += 1
                }
                if let speed {
                    s.tpsSum += speed
                    s.tpsCount += 1
                }
            }

            let effort = ev.reasoningEffort.flatMap { $0.isEmpty ? nil : $0 } ?? "default"
            update(&effortMap[EffortKey(model: modelKey, effort: effort), default: EffortAcc(provider: ev.provider, modelId: ev.modelId, effort: effort)]) { e in
                e.total += ev.totalTokens
                e.fresh += ev.freshInputTokens
                e.cached += ev.cachedInputTokens
                e.output += ev.generatedTokens
                e.reasoning += ev.reasoningOutputTokens
                e.projects.insert(project.key)
                e.sessionTokens[ev.sessionId, default: 0] += ev.totalTokens
                if priced.isPriced { e.usd += priced.estimatedUSD } else { e.unpriced += ev.totalTokens }
            }
        }

        func finalize() -> AnalyticsReport {
            let subMonthlyUSD = subscriptions.filter(\.enabled).reduce(0.0) { acc, sub in
                let rate = currencyRatesFromUSD[sub.currency] ?? sub.currency.defaultRateFromUSD
                return acc + (rate > 0 ? sub.monthlyAmount / rate : 0)
            }

            let buckets = bucketMap.values
                .sorted { $0.startDate < $1.startDate }
                .map {
                    TimeBucketSummary(
                        id: $0.id,
                        label: $0.label,
                        startDate: $0.startDate,
                        totalTokens: $0.total,
                        inputTokens: $0.input,
                        cachedInputTokens: $0.cached,
                        outputTokens: $0.output,
                        estimatedAPIEquivalentUSD: $0.estimatedUSD,
                        unpricedTokens: $0.unpriced,
                        eventCount: $0.count,
                        isHourly: isHourly,
                        cacheWriteTokens: $0.cacheWrite,
                        reasoningTokens: $0.reasoning,
                        freshInputTokens: $0.fresh
                    )
                }

            let models = modelMap.values
                .sorted { $0.total > $1.total }
                .map {
                    ModelSummary(
                        provider: $0.provider,
                        modelId: $0.modelId,
                        totalTokens: $0.total,
                        inputTokens: $0.input,
                        cachedInputTokens: $0.cached,
                        outputTokens: $0.output,
                        reasoningTokens: $0.reasoning,
                        eventCount: $0.count,
                        isPriced: $0.isPriced,
                        estimatedAPIEquivalentUSD: $0.estimatedUSD,
                        priceSource: $0.priceSource,
                        sessionCount: $0.sessions.count,
                        cacheWriteTokens: $0.cacheWrite,
                        cacheSavingsUSD: $0.cacheSavingsUSD,
                        unpricedTokens: $0.unpriced
                    )
                }

            // Stacked-by-model segments (top 5 models + "其他")
            var seriesTotals: [String: Int64] = [:]
            for model in models { seriesTotals[model.modelId, default: 0] += model.totalTokens }
            let topModelIds = seriesTotals.keys.filter { $0 != "其他" }.sorted {
                let l = seriesTotals[$0] ?? 0, r = seriesTotals[$1] ?? 0
                return l == r ? $0 < $1 : l > r
            }.prefix(5)
            var stacked: [StackedBucketSegment] = []
            for b in buckets {
                guard let mTokens = bucketMap[b.id]?.models else { continue }
                var otherTotal = b.totalTokens
                for mid in topModelIds {
                    guard let tok = mTokens[mid], tok > 0 else { continue }
                    stacked.append(StackedBucketSegment(bucketId: b.id, bucketLabel: b.label, seriesKey: mid, tokens: tok))
                    otherTotal -= tok
                }
                if otherTotal > 0 {
                    stacked.append(StackedBucketSegment(bucketId: b.id, bucketLabel: b.label, seriesKey: "其他", tokens: otherTotal))
                }
            }

            let providerShares = providerMap.map { (pid, stats) in
                ProviderShareSummary(
                    provider: pid,
                    totalTokens: stats.total,
                    estimatedUSD: stats.usd,
                    eventCount: stats.count,
                    share: overallTotal > 0 ? Double(stats.total) / Double(overallTotal) : 0
                )
            }.sorted { $0.totalTokens > $1.totalTokens }

            let projects = projectMap.values
                .sorted {
                    if $0.isUnclassified != $1.isUnclassified { return !$0.isUnclassified }
                    return $0.total > $1.total
                }
                .map {
                    ProjectSummary(
                        id: $0.id,
                        displayName: $0.displayName,
                        paths: $0.paths.sorted(),
                        isUnclassified: $0.isUnclassified,
                        isGrouped: $0.isGrouped,
                        totalTokens: $0.total,
                        cachedInputTokens: $0.cached,
                        outputTokens: $0.output,
                        eventCount: $0.count,
                        estimatedAPIEquivalentUSD: $0.estimatedUSD,
                        freshInputTokens: $0.fresh,
                        cacheWriteTokens: $0.cacheWrite,
                        reasoningTokens: $0.reasoning,
                        sessionCount: $0.sessions.count,
                        activeDays: $0.activeDays.count,
                        unpricedEvents: $0.unpriced
                    )
                }

            let projectHabits = projectMap.values
                .filter { !$0.isUnclassified && !$0.sessions.isEmpty }
                .map { p -> ProjectHabitSummary in
                    let avgTurns = Double(p.turns) / Double(max(1, p.turnSessions.count))
                    let rate = Double(p.compactions) / Double(max(1, p.compactionSessions.count))
                    let risk: CompactionRiskLevel
                    if rate >= 0.5 && p.compactions >= 2 { risk = .frequent }
                    else if avgTurns >= 30 { risk = .longRunning }
                    else if p.compactionSessions.count == p.sessions.count && p.sessions.count >= 3 && avgTurns <= 12 && p.compactions == 0 { risk = .wellSplit }
                    else { risk = .healthy }
                    return ProjectHabitSummary(
                        id: p.id,
                        displayName: p.displayName,
                        sessions: p.sessions.count,
                        turns: p.turns,
                        totalTokens: p.total,
                        avgTurnsPerSession: avgTurns,
                        compactionCount: p.compactions,
                        compactionRate: rate,
                        compactionSessions: p.compactionSessions.count,
                        turnSessions: p.turnSessions.count,
                        riskLevel: risk
                    )
                }
                .sorted { $0.totalTokens > $1.totalTokens }

            let sessions = sessionMap.values
                .sorted {
                    if $0.total != $1.total { return $0.total > $1.total }
                    return ($0.provider.rawValue, $0.sessionId) < ($1.provider.rawValue, $1.sessionId)
                }
                .map { s in
                    let denom = Double(max(Int64(1), s.total))
                    let sortedModels = s.models.sorted { ($0.value.tokens, $1.key) > ($1.value.tokens, $0.key) }
                    let primary = sortedModels.first?.key ?? s.primaryModel
                    let shares = sortedModels.map {
                        SessionModelShare(modelId: $0.key, use: $0.value, share: Double($0.value.tokens) / denom)
                    }
                    return SessionSummary(
                        provider: s.provider,
                        sessionId: s.sessionId,
                        projectDisplayName: s.projectDisplayName,
                        projectPath: s.projectPath,
                        isGrouped: s.isGrouped,
                        primaryModel: primary,
                        lastActive: s.lastActive,
                        totalTokens: s.total,
                        eventCount: s.count,
                        estimatedAPIEquivalentUSD: s.estimatedUSD,
                        avgTTFTMs: s.ttftCount > 0 ? (s.ttftSum / Double(s.ttftCount)) : nil,
                        avgTokensPerSec: s.tpsCount > 0 ? (s.tpsSum / Double(s.tpsCount)) : nil,
                        firstActive: s.firstActive,
                        freshInputTokens: s.fresh,
                        cachedInputTokens: s.cached,
                        cacheWriteTokens: s.cacheWrite,
                        outputTokens: s.output,
                        reasoningTokens: s.reasoning,
                        cacheSavingsUSD: s.cacheSavingsUSD,
                        turnCount: s.turns,
                        compactionCount: s.compactions,
                        unpricedTokens: s.unpriced,
                        modelsUsed: shares
                    )
                }

            let modelEfforts = effortMap.values.map { ea -> ModelEffortSummary in
                let vals = ea.sessionTokens.values.sorted()
                let sc = max(1, vals.count)
                return ModelEffortSummary(
                    provider: ea.provider,
                    modelId: ea.modelId,
                    effort: ea.effort,
                    sessions: vals.count,
                    projects: ea.projects.count,
                    totalTokens: ea.total,
                    avgPerSession: ea.total / Int64(sc),
                    p50Tokens: Self.percentile(vals, 0.5),
                    p90Tokens: Self.percentile(vals, 0.9),
                    maxTokens: vals.last ?? 0,
                    freshInputTokens: ea.fresh,
                    cachedInputTokens: ea.cached,
                    outputTokens: ea.output,
                    reasoningTokens: ea.reasoning,
                    estimatedUSD: ea.usd,
                    costPerSessionUSD: ea.usd / Double(sc),
                    unpricedTokens: ea.unpriced
                )
            }.sorted { $0.totalTokens > $1.totalTokens }

            // Circadian 4 time-of-day periods
            let morning = hourly24[6..<12].reduce(0, +)
            let afternoon = hourly24[12..<18].reduce(0, +)
            let evening = hourly24[18..<24].reduce(0, +)
            let night = hourly24[0..<6].reduce(0, +)
            let denom = max(1.0, Double(overallTotal))
            let periods = [
                CircadianPeriodSummary(id: "morning", label: L("上午"), rangeText: "06:00–12:00", tokens: morning, share: Double(morning) / denom),
                CircadianPeriodSummary(id: "afternoon", label: L("下午"), rangeText: "12:00–18:00", tokens: afternoon, share: Double(afternoon) / denom),
                CircadianPeriodSummary(id: "evening", label: L("晚上"), rangeText: "18:00–24:00", tokens: evening, share: Double(evening) / denom),
                CircadianPeriodSummary(id: "night", label: L("深夜"), rangeText: "00:00–06:00", tokens: night, share: Double(night) / denom)
            ]

            let (currStreak, longStreak) = Self.computeStreaks(activeDaySet, calendar: calendar)

            // Subscription ROI
            let now = Date()
            let rois: [SubscriptionROISummary] = subscriptions.filter(\.enabled).compactMap { sub in
                guard let cycle = cycleRanges[sub.provider] else { return nil }
                let spend = providerCycleSpend[sub.provider] ?? 0
                let totalLen = max(1, cycle.end.timeIntervalSince(cycle.start))
                let progress = min(max(now.timeIntervalSince(cycle.start) / totalLen, 0), 1)
                let daysLeft = max(0, Int(ceil(cycle.end.timeIntervalSince(now) / 86_400)))
                let roi = cycle.feeUSD > 0 ? (spend / cycle.feeUSD) : 0
                return SubscriptionROISummary(
                    provider: sub.provider,
                    planName: sub.planName,
                    monthlyFeeUSD: cycle.feeUSD,
                    cycleStart: cycle.start,
                    cycleEnd: cycle.end,
                    daysRemaining: daysLeft,
                    cycleProgress: progress,
                    cycleAPIEquivalentUSD: spend,
                    roiMultiplier: roi,
                    savedUSD: spend - cycle.feeUSD
                )
            }

            let perf: SessionPerfSummary
            if ttftSamples.isEmpty && tpsSamples.isEmpty {
                perf = .empty
            } else {
                let avgTTFT = ttftSamples.isEmpty ? nil : ttftSamples.reduce(0, +) / Double(ttftSamples.count)
                let medTTFT = Self.median(ttftSamples)
                let avgTPS = tpsSamples.isEmpty ? nil : tpsSamples.reduce(0, +) / Double(tpsSamples.count)
                let medTPS = Self.median(tpsSamples)
                perf = SessionPerfSummary(
                    timedEventCount: max(ttftSamples.count, tpsSamples.count),
                    avgTTFTMs: avgTTFT,
                    medianTTFTMs: medTTFT,
                    avgTokensPerSec: avgTPS,
                    medianTokensPerSec: medTPS
                )
            }

            let cost = CostBreakdown(
                actualAPIBillUSD: overallActualBillUSD,
                estimatedAPIEquivalentUSD: overallEstimatedUSD,
                fixedSubscriptionMonthlyUSD: subMonthlyUSD,
                totalTokens: overallTotal,
                pricedTokens: overallPriced,
                unpricedTokens: overallUnpriced,
                unpricedModels: unpricedModels.sorted(),
                cacheSavingsUSD: overallCacheSavingsUSD
            )

            var report = AnalyticsReport(
                startDate: startDate,
                endDate: endDate,
                isHourly: isHourly,
                buckets: buckets,
                models: models,
                projects: projects,
                sessions: Array(sessions),
                cost: cost,
                inputTokens: overallIn,
                cachedInputTokens: overallCached,
                outputTokens: overallOut,
                reasoningTokens: overallReasoning,
                eventCount: totalEventsSeen,
                cacheWriteTokens: overallCacheWrite,
                providerShares: providerShares,
                stackedByModel: stacked,
                hourly24: hourly24,
                weekday7: weekday7,
                circadianPeriods: periods,
                activeDays: activeDaySet.count,
                currentStreak: currStreak,
                longestStreak: longStreak,
                modelEfforts: modelEfforts,
                projectHabits: projectHabits,
                subscriptionROIs: rois,
                sessionPerf: perf,
                modelIdCoverage: overallTotal > 0 ? Double(knownModelTokens) / Double(overallTotal) : 1.0
            )
            report.projectOptions = projectOptions.values.sorted {
                let order = $0.displayName.localizedStandardCompare($1.displayName)
                return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
            }
            report.days = activity.cells(calendar: calendar)
            report.trendSamples = trendSamples
            return report
        }

        private static func percentile(_ sorted: [Int64], _ p: Double) -> Int64 {
            guard !sorted.isEmpty else { return 0 }
            let idx = min(sorted.count - 1, max(0, Int((Double(sorted.count - 1) * p).rounded())))
            return sorted[idx]
        }

        private static func median(_ values: [Double]) -> Double? {
            guard !values.isEmpty else { return nil }
            let s = values.sorted()
            let mid = s.count / 2
            return s.count % 2 == 0 ? (s[mid - 1] + s[mid]) / 2.0 : s[mid]
        }

        private static func computeStreaks(_ daySet: Set<String>, calendar: Calendar) -> (current: Int, longest: Int) {
            guard !daySet.isEmpty else { return (0, 0) }
            let df = DateFormatter()
            df.locale = Locale(identifier: "en_US_POSIX")
            df.calendar = calendar
            df.timeZone = calendar.timeZone
            df.dateFormat = "yyyy-MM-dd"
            let dates = daySet.compactMap { df.date(from: $0) }.sorted()
            guard !dates.isEmpty else { return (0, 0) }

            var longest = 1
            var run = 1
            for i in 1..<dates.count {
                let diff = calendar.dateComponents([.day], from: dates[i - 1], to: dates[i]).day ?? 0
                if diff == 1 {
                    run += 1
                    longest = max(longest, run)
                } else if diff > 1 {
                    run = 1
                }
            }
            let todayStr = df.string(from: Date())
            let yestStr = df.string(from: calendar.date(byAdding: .day, value: -1, to: Date()) ?? Date())
            var current = 0
            if daySet.contains(todayStr) || daySet.contains(yestStr) {
                var cursor = daySet.contains(todayStr) ? Date() : (calendar.date(byAdding: .day, value: -1, to: Date()) ?? Date())
                while daySet.contains(df.string(from: cursor)) {
                    current += 1
                    cursor = calendar.date(byAdding: .day, value: -1, to: cursor) ?? cursor
                }
            }
            return (current, longest)
        }

        private static func currentBillingCycle(billingDay: Int, now: Date, calendar: Calendar) -> (Date, Date) {
            let month = calendar.dateInterval(of: .month, for: now)?.start ?? calendar.startOfDay(for: now)
            func anchor(_ offset: Int) -> Date {
                let first = calendar.date(byAdding: .month, value: offset, to: month) ?? month
                let count = calendar.range(of: .day, in: .month, for: first)?.count ?? 28
                return calendar.date(byAdding: .day, value: min(count, max(1, billingDay)) - 1, to: first) ?? first
            }
            let current = anchor(0)
            return now < current ? (anchor(-1), current) : (current, anchor(1))
        }
    }

    private struct ModelKey: Hashable { let provider: ProviderID; let model: String }
    private struct EffortKey: Hashable { let model: ModelKey; let effort: String }

    private struct BucketAcc {
        var models: [String: Int64] = [:]
        let id: String
        let label: String
        let startDate: Date
        var total: Int64 = 0
        var input: Int64 = 0
        var fresh: Int64 = 0
        var cached: Int64 = 0
        var cacheWrite: Int64 = 0
        var output: Int64 = 0
        var reasoning: Int64 = 0
        var estimatedUSD: Double = 0
        var unpriced: Int64 = 0
        var count: Int = 0
    }

    private struct ModelAcc {
        let provider: ProviderID
        let modelId: String
        var isPriced: Bool
        var unpriced: Int64 = 0
        var priceSource: String?
        var total: Int64 = 0
        var input: Int64 = 0
        var cached: Int64 = 0
        var cacheWrite: Int64 = 0
        var output: Int64 = 0
        var reasoning: Int64 = 0
        var estimatedUSD: Double = 0
        var cacheSavingsUSD: Double = 0
        var count: Int = 0
        var sessions = Set<String>()
    }

    private struct ProjectAcc {
        var unpriced = 0
        let id: String
        let displayName: String
        let isUnclassified: Bool
        let isGrouped: Bool
        var paths = Set<String>()
        var total: Int64 = 0
        var fresh: Int64 = 0
        var cached: Int64 = 0
        var cacheWrite: Int64 = 0
        var output: Int64 = 0
        var reasoning: Int64 = 0
        var estimatedUSD: Double = 0
        var count: Int = 0
        var turns: Int = 0
        var compactions: Int = 0
        var sessions = Set<String>()
        var compactionSessions = Set<String>()
        var turnSessions = Set<String>()
        var activeDays = Set<Date>()
    }

    private struct SessionAcc {
        let provider: ProviderID
        let sessionId: String
        let projectDisplayName: String
        let projectPath: String?
        let isGrouped: Bool
        var primaryModel: String
        var unpriced: Int64 = 0
        var firstActive: Date
        var lastActive: Date
        var total: Int64 = 0
        var fresh: Int64 = 0
        var cached: Int64 = 0
        var cacheWrite: Int64 = 0
        var output: Int64 = 0
        var reasoning: Int64 = 0
        var estimatedUSD: Double = 0
        var cacheSavingsUSD: Double = 0
        var count: Int = 0
        var turns: Int = 0
        var compactions: Int = 0
        var ttftSum: Double = 0
        var ttftCount: Int = 0
        var tpsSum: Double = 0
        var tpsCount: Int = 0
        var models: [String: ModelUse] = [:]
    }

    private struct EffortAcc {
        let provider: ProviderID
        let modelId: String
        let effort: String
        var total: Int64 = 0
        var fresh: Int64 = 0
        var cached: Int64 = 0
        var output: Int64 = 0
        var reasoning: Int64 = 0
        var usd: Double = 0
        var unpriced: Int64 = 0
        var projects = Set<String>()
        var sessionTokens: [String: Int64] = [:]
    }

    // MARK: - Widget Metrics (constant-RAM single streaming pass)

    public func buildWidgetMetrics(
        store: PulseSQLiteStore,
        now: Date = Date()
    ) async throws -> WidgetMetricsBundle {
        let cal = self.calendar
        var prices = PriceBook(pricing)
        let startOfToday = cal.startOfDay(for: now)
        let startOfYesterday = cal.date(byAdding: .day, value: -1, to: startOfToday) ?? startOfToday
        let startOf7d = cal.date(byAdding: .day, value: -6, to: startOfToday) ?? startOfToday
        let startOf30d = cal.date(byAdding: .day, value: -29, to: startOfToday) ?? startOfToday
        let endOfToday = cal.date(byAdding: .day, value: 1, to: startOfToday) ?? now
        let sameTimeYesterday = cal.date(byAdding: .day, value: -1, to: now) ?? startOfToday

        var todayTokens: Int64 = 0
        var yesterdayTokens: Int64 = 0
        var yesterdaySoFar: Int64 = 0
        var last7dUnpriced = false
        var last30dUnpriced = false
        var todayCostUSD = 0.0
        var todayCacheSavingsUSD = 0.0
        var todayUnpriced = false
        var last7dTokens: Int64 = 0
        var last7dCostUSD = 0.0
        var last30dTokens: Int64 = 0
        var last30dCostUSD = 0.0
        var todayProvTokens: [ProviderID: Int64] = [:]
        var modelsToday: [String: (provider: ProviderID, modelId: String, tokens: Int64)] = [:]
        var models7d: [String: (provider: ProviderID, modelId: String, tokens: Int64)] = [:]
        var models30d: [String: (provider: ProviderID, modelId: String, tokens: Int64)] = [:]

        try await store.streamUsageEvents(from: startOf30d, to: endOfToday) { ev in
            let priced = prices.price(ev)
            let cost = priced.isPriced ? priced.estimatedUSD : 0.0
            last30dTokens += ev.totalTokens
            last30dCostUSD += cost
            if !priced.isPriced { last30dUnpriced = true }

            let mKey = "\(ev.provider.rawValue):\(ev.modelId)"
            var m30 = models30d[mKey] ?? (ev.provider, ev.modelId, 0)
            m30.tokens += ev.totalTokens
            models30d[mKey] = m30

            if ev.timestamp >= startOf7d {
                last7dTokens += ev.totalTokens
                last7dCostUSD += cost
                if !priced.isPriced { last7dUnpriced = true }
                var m7 = models7d[mKey] ?? (ev.provider, ev.modelId, 0)
                m7.tokens += ev.totalTokens
                models7d[mKey] = m7
            }

            if ev.timestamp >= startOfToday {
                var current = modelsToday[mKey] ?? (ev.provider, ev.modelId, 0)
                current.tokens += ev.totalTokens
                modelsToday[mKey] = current
                todayTokens += ev.totalTokens
                todayCostUSD += cost
                if priced.isPriced {
                    todayCacheSavingsUSD += priced.cacheSavingsUSD
                } else {
                    todayUnpriced = true
                }
                todayProvTokens[ev.provider, default: 0] += ev.totalTokens
            } else if ev.timestamp >= startOfYesterday {
                yesterdayTokens += ev.totalTokens
                if ev.timestamp <= sameTimeYesterday { yesterdaySoFar += ev.totalTokens }
            }
        }

        // An unfinished day is compared with the same stretch of yesterday, not with all of it.
        let todayDeltaPercent: Double? = yesterdaySoFar > 0
            ? Double(todayTokens - yesterdaySoFar) / Double(yesterdaySoFar) * 100.0
            : nil

        let todayProviders = todayProvTokens
            .map { pid, tok -> (provider: ProviderID, tokens: Int64, sharePercent: Double) in
                let share = todayTokens > 0 ? (Double(tok) / Double(todayTokens) * 100.0) : 0.0
                return (pid, tok, share)
            }
            .sorted { $0.tokens > $1.tokens }

        let use7dModels = !models7d.isEmpty
        let modelSource = use7dModels ? models7d : models30d
        let modelDenom = max(use7dModels ? last7dTokens : last30dTokens, 1)
        // Written to the widget file, so it stays Chinese.
        let topModelsPeriodLabel = use7dModels ? "近 7 天" : "近 30 天"
        func ranked(_ models: [String: (provider: ProviderID, modelId: String, tokens: Int64)], total: Int64)
            -> [(modelId: String, provider: ProviderID, tokens: Int64, sharePercent: Double)] {
            guard total > 0 else { return [] }
            return models.sorted { lhs, rhs in
                if lhs.value.tokens == rhs.value.tokens { return lhs.key < rhs.key }
                return lhs.value.tokens > rhs.value.tokens
            }.prefix(6).map { _, item in
                (item.modelId, item.provider, item.tokens, Double(item.tokens) * 100 / Double(total))
            }
        }

        let lifetime = try await store.fetchLifetimeOverviewStats(now: now, calendar: cal)

        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.calendar = cal
        df.timeZone = cal.timeZone
        df.dateFormat = "yyyy-MM-dd"

        let startHeatmapQuery = cal.date(byAdding: .day, value: -210, to: startOfToday) ?? startOf30d
        let dailyCells = try await store.fetchDailyTotals(since: startHeatmapQuery, calendar: cal)
        var levelByDay: [String: Int] = [:]
        var tokensByDay: [String: Int64] = [:]
        for cell in dailyCells {
            levelByDay[cell.day] = cell.level
            tokensByDay[cell.day] = cell.totalTokens
        }

        // Exact 14-day trend ending today
        var dailyTrend: [(day: String, tokens: Int64)] = []
        for offset in stride(from: -13, through: 0, by: 1) {
            let d = cal.date(byAdding: .day, value: offset, to: startOfToday) ?? startOfToday
            let key = df.string(from: d)
            dailyTrend.append((day: key, tokens: tokensByDay[key] ?? 0))
        }

        // Match the dashboard: 28 full calendar weeks (Mon=0..Sun=6) ending with today's week
        let weekday = cal.component(.weekday, from: startOfToday) // 1=Sun .. 7=Sat
        let startOfCurrentWeek = cal.date(byAdding: .day, value: -((weekday + 5) % 7), to: startOfToday) ?? startOfToday
        let firstWeekStart = cal.date(byAdding: .day, value: -(27 * 7), to: startOfCurrentWeek) ?? startOfCurrentWeek
        var heatmapWeeks: [[Int]] = []
        heatmapWeeks.reserveCapacity(28)
        for w in 0..<28 {
            var col: [Int] = []
            col.reserveCapacity(7)
            for d in 0..<7 {
                let dayDate = cal.date(byAdding: .day, value: w * 7 + d, to: firstWeekStart) ?? firstWeekStart
                if dayDate > startOfToday {
                    col.append(0)
                } else {
                    col.append(levelByDay[df.string(from: dayDate)] ?? 0)
                }
            }
            heatmapWeeks.append(col)
        }

        // Active streak walking backward from today (or yesterday if today has 0 tokens yet)
        var streakDays = 0
        var cursor = startOfToday
        let todayKey = df.string(from: cursor)
        if (tokensByDay[todayKey] ?? 0) <= 0 {
            cursor = cal.date(byAdding: .day, value: -1, to: cursor) ?? cursor
        }
        while (tokensByDay[df.string(from: cursor)] ?? 0) > 0 {
            streakDays += 1
            guard let prev = cal.date(byAdding: .day, value: -1, to: cursor) else { break }
            cursor = prev
        }

        return WidgetMetricsBundle(
            todayTokens: todayTokens,
            yesterdayTokens: yesterdayTokens,
            todayDeltaPercent: todayDeltaPercent,
            todayCostUSD: todayCostUSD,
            todayCacheSavingsUSD: todayCacheSavingsUSD,
            todayHasUnpricedUsage: todayUnpriced,
            last7dTokens: last7dTokens,
            last7dCostUSD: last7dCostUSD,
            last7dHasUnpricedUsage: last7dUnpriced,
            last30dTokens: last30dTokens,
            last30dCostUSD: last30dCostUSD,
            last30dHasUnpricedUsage: last30dUnpriced,
            allTimeTokens: lifetime.allTimeTokens,
            modelRanking: lifetime.modelRanking,
            todayProviders: todayProviders,
            todayModels: ranked(modelsToday, total: todayTokens),
            topModelsPeriodLabel: topModelsPeriodLabel,
            topModels: ranked(modelSource, total: modelDenom),
            dailyTrend: dailyTrend,
            heatmapWeeks: heatmapWeeks,
            activeDays: lifetime.activeDays,
            streakDays: streakDays
        )
    }
}


/// A shared predicate for totals, time buckets and exports. Exact projects use
/// their group/path ID so two folders with the same display name stay distinct.
public struct UsageSelection: Sendable, Equatable {
    public let provider: ProviderID?
    public let bucketID: String?
    public let query: String
    public let projectID: String?
    public let sessionIDs: Set<String>?
    public let company: ModelCompany?
    let calendar: Calendar?

    public init(provider: ProviderID? = nil, bucketID: String? = nil, query: String = "",
                projectID: String? = nil, sessionIDs: Set<String>? = nil, company: ModelCompany? = nil, calendar: Calendar? = nil) {
        self.company = company
        self.calendar = calendar
        self.provider = provider
        self.bucketID = bucketID
        self.query = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        self.projectID = projectID
        self.sessionIDs = sessionIDs
    }

    public func includes(_ event: UsageEvent, group: ProjectGroup?) -> Bool {
        matchesScope(event) && matchesProject(event, group: group)
    }

    func matchesScope(_ event: UsageEvent) -> Bool {
        if let provider, event.provider != provider { return false }
        if let company, ModelCompany.resolve(modelId: event.modelId, fallbackProvider: event.provider) != company { return false }
        if let bucketID {
            let day = calendar.map { PulseDateHelpers.localDayString(from: event.timestamp, calendar: $0) } ?? event.localDay
            let hour = calendar?.component(.hour, from: event.timestamp) ?? event.localHour
            let key = String(format: "%@ %02d:00", day, hour)
            if bucketID != day && bucketID != key {
                guard let instant = (calendar ?? .current).dateInterval(of: .hour, for: event.timestamp)?.start,
                      bucketID == key + "@" + String(Int(instant.timeIntervalSince1970)) else { return false }
            }
        }
        if let sessionIDs, !sessionIDs.contains("\(event.provider.rawValue):\(event.sessionId)") { return false }
        return true
    }

    func matchesProject(_ event: UsageEvent, group: ProjectGroup?) -> Bool {
        if projectID == nil && query.isEmpty { return true }
        let path = event.projectPath?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let key = group.map { "group:\($0.id)" } ?? (path.isEmpty ? "__unclassified__" : "path:\(path)")
        if let projectID, key != projectID { return false }
        if query.isEmpty { return true }
        let name = group?.displayName ?? (path.isEmpty ? L("未归类用量") : (path as NSString).lastPathComponent)
        return "\(name) \(path) \(event.modelId)".lowercased().contains(query)
    }
}

/// Changes a stored value in place, without the copy that `var x = map[key]; map[key] = x` makes.
@inline(__always)
private func update<Value>(_ value: inout Value, _ change: (inout Value) -> Void) { change(&value) }
