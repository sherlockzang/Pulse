import Foundation

public struct AnalyticsEngine: Sendable {
    public static let maxReturnedSessions = 150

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
        let pricing = self.pricing
        var totalTokens: Int64 = 0
        var estimatedUSD = 0.0
        var unpricedModels = Set<String>()
        var eventCount = 0

        try await store.streamUsageEvents(from: startDate, to: endDate) { ev in
            let priced = pricing.estimateCost(for: ev)
            totalTokens += ev.totalTokens
            eventCount += 1
            if priced.isPriced {
                estimatedUSD += priced.estimatedUSD
            } else {
                unpricedModels.insert(ev.modelId)
            }
        }

        return TodayMenuSummary(
            totalTokens: totalTokens,
            estimatedAPIEquivalentUSD: estimatedUSD,
            hasUnpricedUsage: !unpricedModels.isEmpty,
            unpricedModels: unpricedModels.sorted(),
            eventCount: eventCount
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
            currencyRatesFromUSD: currencyRatesFromUSD
        )
        try await store.streamUsageEvents(from: startDate, to: endDate) { ev in
            acc.ingest(ev)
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
            currencyRatesFromUSD: currencyRatesFromUSD
        )
        for ev in events {
            acc.ingest(ev)
        }
        return acc.finalize()
    }

    private struct Accumulator {
        let pricing: PricingEngine
        let calendar: Calendar
        let startDate: Date
        let endDate: Date
        let isHourly: Bool
        let pathToGroup: [String: ProjectGroup]
        let subscriptions: [SubscriptionConfig]
        let selectedBucketId: String?
        let trimmedSearch: String
        let currencyRatesFromUSD: [CurrencyCode: Double]

        var bucketMap: [String: BucketAcc] = [:]
        var modelMap: [String: ModelAcc] = [:]
        var projectMap: [String: ProjectAcc] = [:]
        var sessionMap: [String: SessionAcc] = [:]

        var overallIn: Int64 = 0
        var overallCached: Int64 = 0
        var overallOut: Int64 = 0
        var overallReasoning: Int64 = 0
        var overallTotal: Int64 = 0
        var overallPriced: Int64 = 0
        var overallUnpriced: Int64 = 0
        var overallEstimatedUSD = 0.0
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
            currencyRatesFromUSD: [CurrencyCode: Double]
        ) {
            self.pricing = pricing
            self.calendar = calendar
            self.startDate = startDate
            self.endDate = endDate
            self.isHourly = isHourly
            var map: [String: ProjectGroup] = [:]
            for group in projectGroups {
                for p in group.paths { map[p] = group }
            }
            self.pathToGroup = map
            self.subscriptions = subscriptions
            self.selectedBucketId = selectedBucketId
            self.trimmedSearch = projectSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            self.currencyRatesFromUSD = currencyRatesFromUSD
        }

        mutating func ingest(_ ev: UsageEvent) {
            totalEventsSeen += 1
            let bucketKey = isHourly
                ? String(format: "%@ %02d:00", ev.localDay, ev.localHour)
                : ev.localDay
            let bucketLabel = isHourly
                ? String(format: "%02d时", ev.localHour)
                : String(ev.localDay.suffix(5))
            let bucketStart = isHourly
                ? startOfHour(for: ev.timestamp)
                : calendar.startOfDay(for: ev.timestamp)

            let priced = pricing.estimateCost(for: ev)
            var b = bucketMap[bucketKey] ?? BucketAcc(id: bucketKey, label: bucketLabel, startDate: bucketStart)
            b.total += ev.totalTokens
            b.input += ev.inputTokens
            b.cached += ev.cachedInputTokens
            b.output += ev.outputTokens
            b.count += 1
            if priced.isPriced {
                b.estimatedUSD += priced.estimatedUSD
            } else {
                b.unpriced += ev.totalTokens
            }
            bucketMap[bucketKey] = b

            if let selectedBucketId, selectedBucketId != bucketKey {
                return
            }

            let resolvedGroup: ProjectGroup?
            let projectKey: String
            let projectName: String
            let isUnclassified: Bool
            if let path = ev.projectPath?.trimmingCharacters(in: .whitespacesAndNewlines), !path.isEmpty {
                if let g = pathToGroup[path] {
                    resolvedGroup = g
                    projectKey = "group:\(g.id)"
                    projectName = g.displayName
                    isUnclassified = false
                } else {
                    resolvedGroup = nil
                    projectKey = "path:\(path)"
                    projectName = (path as NSString).lastPathComponent
                    isUnclassified = false
                }
            } else {
                resolvedGroup = nil
                projectKey = "__unclassified__"
                projectName = "未归类用量"
                isUnclassified = true
            }

            if !trimmedSearch.isEmpty {
                let hay = "\(projectName) \(ev.projectPath ?? "") \(ev.modelId)".lowercased()
                if !hay.contains(trimmedSearch) {
                    return
                }
            }

            overallTotal += ev.totalTokens
            overallIn += ev.inputTokens
            overallCached += ev.cachedInputTokens
            overallOut += ev.outputTokens
            overallReasoning += ev.reasoningOutputTokens
            if let actual = ev.actualCostUSD, ev.isAPIBilled {
                overallActualBillUSD += actual
            }
            if priced.isPriced {
                overallPriced += ev.totalTokens
                overallEstimatedUSD += priced.estimatedUSD
            } else {
                overallUnpriced += ev.totalTokens
                unpricedModels.insert(ev.modelId)
            }

            let mKey = "\(ev.provider.rawValue):\(ev.modelId)"
            var m = modelMap[mKey] ?? ModelAcc(provider: ev.provider, modelId: ev.modelId, isPriced: priced.isPriced, priceSource: priced.source)
            m.total += ev.totalTokens
            m.input += ev.inputTokens
            m.cached += ev.cachedInputTokens
            m.output += ev.outputTokens
            m.reasoning += ev.reasoningOutputTokens
            m.count += 1
            if priced.isPriced {
                m.isPriced = true
                m.priceSource = priced.source
                m.estimatedUSD += priced.estimatedUSD
            }
            modelMap[mKey] = m

            var p = projectMap[projectKey] ?? ProjectAcc(
                id: projectKey,
                displayName: projectName,
                isUnclassified: isUnclassified,
                isGrouped: resolvedGroup != nil
            )
            if let path = ev.projectPath, !path.isEmpty {
                p.paths.insert(path)
            }
            p.total += ev.totalTokens
            p.cached += ev.cachedInputTokens
            p.output += ev.outputTokens
            p.count += 1
            if priced.isPriced {
                p.estimatedUSD += priced.estimatedUSD
            }
            projectMap[projectKey] = p

            let sKey = "\(ev.provider.rawValue):\(ev.sessionId)"
            var s = sessionMap[sKey] ?? SessionAcc(
                provider: ev.provider,
                sessionId: ev.sessionId,
                projectDisplayName: projectName,
                projectPath: ev.projectPath,
                primaryModel: ev.modelId,
                lastActive: ev.timestamp
            )
            s.total += ev.totalTokens
            s.count += 1
            if ev.timestamp >= s.lastActive {
                s.lastActive = ev.timestamp
                s.primaryModel = ev.modelId
            }
            if priced.isPriced {
                s.estimatedUSD += priced.estimatedUSD
            }
            sessionMap[sKey] = s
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
                        isHourly: isHourly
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
                        priceSource: $0.priceSource
                    )
                }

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
                        estimatedAPIEquivalentUSD: $0.estimatedUSD
                    )
                }

            let sessions = sessionMap.values
                .sorted { $0.total > $1.total }
                .prefix(AnalyticsEngine.maxReturnedSessions)
                .map {
                    SessionSummary(
                        provider: $0.provider,
                        sessionId: $0.sessionId,
                        projectDisplayName: $0.projectDisplayName,
                        projectPath: $0.projectPath,
                        primaryModel: $0.primaryModel,
                        lastActive: $0.lastActive,
                        totalTokens: $0.total,
                        eventCount: $0.count,
                        estimatedAPIEquivalentUSD: $0.estimatedUSD
                    )
                }

            let cost = CostBreakdown(
                actualAPIBillUSD: overallActualBillUSD,
                estimatedAPIEquivalentUSD: overallEstimatedUSD,
                fixedSubscriptionMonthlyUSD: subMonthlyUSD,
                totalTokens: overallTotal,
                pricedTokens: overallPriced,
                unpricedTokens: overallUnpriced,
                unpricedModels: unpricedModels.sorted()
            )

            return AnalyticsReport(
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
                eventCount: totalEventsSeen
            )
        }

        private func startOfHour(for date: Date) -> Date {
            let comps = calendar.dateComponents([.year, .month, .day, .hour], from: date)
            return calendar.date(from: comps) ?? date
        }
    }

    private struct BucketAcc {
        let id: String
        let label: String
        let startDate: Date
        var total: Int64 = 0
        var input: Int64 = 0
        var cached: Int64 = 0
        var output: Int64 = 0
        var estimatedUSD: Double = 0
        var unpriced: Int64 = 0
        var count: Int = 0
    }

    private struct ModelAcc {
        let provider: ProviderID
        let modelId: String
        var isPriced: Bool
        var priceSource: String?
        var total: Int64 = 0
        var input: Int64 = 0
        var cached: Int64 = 0
        var output: Int64 = 0
        var reasoning: Int64 = 0
        var estimatedUSD: Double = 0
        var count: Int = 0
    }

    private struct ProjectAcc {
        let id: String
        let displayName: String
        let isUnclassified: Bool
        let isGrouped: Bool
        var paths = Set<String>()
        var total: Int64 = 0
        var cached: Int64 = 0
        var output: Int64 = 0
        var estimatedUSD: Double = 0
        var count: Int = 0
    }

    private struct SessionAcc {
        let provider: ProviderID
        let sessionId: String
        let projectDisplayName: String
        let projectPath: String?
        var primaryModel: String
        var lastActive: Date
        var total: Int64 = 0
        var estimatedUSD: Double = 0
        var count: Int = 0
    }
}
