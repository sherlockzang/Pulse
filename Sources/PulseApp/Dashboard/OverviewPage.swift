import AppKit
import PulseCore
import PulseMacServices
import SwiftUI

/// Totals, distribution, trend and heatmap for the selected range.
extension DashboardView {
    // MARK: - Page 1: 总览

    var overviewPage: some View {
        let rows = appState.preferences.dashboardLayout.rows
        return VStack(spacing: 16) {
            ForEach(rows, id: \.self) { row in
                Group {
                    if row.count == 2 {
                        EqualCardPair {
                            overviewModule(row[0], isHalf: true)
                            overviewModule(row[1], isHalf: true)
                        }
                    } else if let module = row.first {
                        overviewModule(module, isHalf: false)
                    }
                }
                // Chart tooltips may reach over the row below.
                .zIndex(row.contains(.trend) || row.contains(.heatmap) ? 1 : 0)
            }
            if ui.showsHiddenDetails, !appState.preferences.dashboardLayout[.details].isVisible {
                lowerDetailCard.id("pulse-models")
            } else if rows.isEmpty {
                ContentUnavailableView {
                    Label(L("总览里没有模块"), systemImage: "square.grid.2x2")
                } description: {
                    Text(L("在「自定义」里勾选想看的内容。"))
                } actions: {
                    Button(L("自定义…")) { ui.showsCustomizer = true }
                }
                .frame(height: 320)
            }
        }
    }

    @ViewBuilder private func overviewModule(_ module: DashboardModule, isHalf: Bool) -> some View {
        switch module {
        case .summary: heroSummaryCard
        case .lifetime: lifetimeOverviewCard
        case .distribution: distributionCardsSection
        case .trend: overviewTrendCard
        case .heatmap: compactHeatmapCard(weeks: isHalf ? 26 : 52)
        case .details: lowerDetailCard.id("pulse-models")
        case .quotas: QuotaSummaryCard(appState: appState, ui: ui)
        case .growth: GrowthCard(appState: appState, ui: ui, isCompact: isHalf)
        case .findings: FindingsCard(appState: appState, ui: ui) { appState.settingsDestination = .pricing; openSettings() }
        }
    }

    var heroSummaryCard: some View {
        let report = appState.activeReport
        let cost = report.cost
        let unit = appState.preferences.tokenUnitStyle
        let cur = appState.preferences.currency
        let isEmpty = report.eventCount == 0

        return GroupBox {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text(appState.selectedProviderFilter.map { L("Token 总量 · \($0.displayName)") } ?? L("Token 总量"))
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                    Text(appState.selectedBucketId.map(PulseDateHelpers.bucketLabel) ?? formattedRangeSubtitle)
                        .font(.caption).monospacedDigit().foregroundStyle(.secondary)
                }

                HStack(alignment: .firstTextBaseline, spacing: 14) {
                    Text(isEmpty ? L("暂无记录") : PulseDateHelpers.formatCompactTokens(cost.totalTokens, unitStyle: unit))
                        .font(isEmpty ? .title2.weight(.bold) : .largeTitle.weight(.bold))
                        .fontDesign(.rounded)
                        .monospacedDigit()
                        .contentTransition(.numericText())
                        .lineLimit(1)
                        .minimumScaleFactor(0.54)
                        .help(isEmpty ? L("当前范围没有可用的本地记录") : "\(cost.totalTokens.formatted()) Token")

                    Button {
                        ui.costSheetGroupMode = ui.heroGroupMode
                        ui.showCostAnalysisSheet = true
                    } label: {
                        HStack(spacing: 4) {
                            Text(cost.estimateLabel(currency: cur, rate: appState.exchangeRates[cur]))
                                .font(.title3.weight(.semibold).monospacedDigit())
                                .fontDesign(.rounded)
                                .lineLimit(1)
                                .minimumScaleFactor(0.65)
                            Image(systemName: "info.circle").font(.subheadline).opacity(0.78)
                        }
                        .foregroundStyle(PulseTheme.costGreen)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(L("按模型单价估算，实际扣费以账单为准。≥ 表示仅统计已定价的用量。点击查看明细。"))
                    .accessibilityHint(L("查看 API 费用估算和模型单价"))
                }

                FlowRow(spacing: 10, lineSpacing: 6) {
                    periodChange
                    cacheSummary
                    Text(isEmpty ? L("请调整日期或筛选条件") : L("\(report.eventCount.formatted()) 次调用 · \(report.models.count) 个模型"))
                        .font(.caption).monospacedDigit().foregroundStyle(.secondary).padding(.vertical, 3)
                }

                Divider()
                HStack(spacing: 12) {
                    usageMetric(L("输入"), report.inputTokens)
                    usageMetric(L("其中缓存命中"), report.cachedInputTokens)
                    usageMetric(L("输出"), report.outputTokens)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(L("定价覆盖率")).font(.caption).foregroundStyle(.secondary)
                        Text(cost.totalTokens == 0 ? "—" : String(format: "%.1f%%", cost.coverageRatio * 100))
                            .font(.headline.monospacedDigit())
                            .foregroundStyle(cost.hasUnpricedUsage ? AnyShapeStyle(PulseTheme.warmAmber) : AnyShapeStyle(.primary))
                    }
                    .help(L("已定价 Token 的占比。未定价部分不计入金额。"))
                }
                Divider()
                if !isEmpty { leaders(report) }
                Spacer(minLength: 0)
                shareStrip
            }
            .padding(6)
            .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    /// The largest model, project and session, one click away from their details.
    private func leaders(_ report: AnalyticsReport) -> some View {
        let total = report.cost.totalTokens
        return VStack(spacing: 2) {
            if let model = report.models.first {
                leader(L("最多模型"), TrendColumns.name(model.modelId), model.totalTokens, total) {
                    ui.lowerTab = .models
                    ui.selectedModelId = model.id
                    ui.showInspector = true
                    ui.requestModelList = true
                }
            }
            if let project = report.projects.first(where: \.isChosenProject) {
                leader(L("最多项目"), project.headline, project.totalTokens, total) { ui.inspectingProject = project }
            }
            if let session = report.sessions.first {
                leader(L("最多会话"), session.headline + " · " + PulseDateHelpers.formatLocalClock(session.lastActive), session.totalTokens, total) {
                    ui.inspectingSession = session
                }
            }
        }
    }

    private func leader(_ kind: String, _ name: String, _ tokens: Int64, _ total: Int64, open: @escaping () -> Void) -> some View {
        Button(action: open) {
            HStack(spacing: 8) {
                Text(kind).foregroundStyle(.secondary)
                Text(name).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 8)
                Text(PulseDateHelpers.formatCompactTokens(tokens, unitStyle: appState.preferences.tokenUnitStyle)).fontWeight(.medium)
                Text(total > 0 ? PulseDateHelpers.shareText(Double(tokens) / Double(total)) : "—")
                    .foregroundStyle(.secondary).frame(width: 36, alignment: .trailing)
                Image(systemName: "chevron.right").font(.caption2.weight(.semibold)).foregroundStyle(.tertiary)
            }
            .font(.callout).monospacedDigit()
            .padding(.vertical, 3)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(L("查看详情：\(name)"))
    }

    @ViewBuilder private var periodChange: some View {
        if let previous = appState.previousPeriod {
            let now = appState.activeReport.cost.totalTokens, before = previous.use.tokens
            let change = before > 0 ? Double(now - before) / Double(before) : nil
            HStack(spacing: 4) {
                if let change {
                    Image(systemName: change >= 0 ? "arrow.up.right" : "arrow.down.right").font(.caption2.weight(.bold))
                    Text(change > 9.99 ? L("约 \(Int((Double(now) / Double(before)).rounded())) 倍") : abs(change).formatted(.percent.precision(.fractionLength(0))))
                        .fontWeight(.semibold)
                    Text(previous.name).foregroundStyle(.secondary)
                } else {
                    Text(L("\(previous.name)无用量")).foregroundStyle(.secondary)
                }
            }
            .font(.caption).monospacedDigit()
            .padding(.vertical, 3)
            .help(L("对比 \(intervalLabel(previous.range.start, previous.range.end))：\(before.formatted()) Token。筛选条件相同，未结束的时段只比到同一时刻。"))
        }
    }

    @ViewBuilder private var shareStrip: some View {
        let base = appState.unfilteredRangeReport.models.isEmpty ? appState.activeReport : appState.unfilteredRangeReport
        let parts: [(id: String, name: String, color: Color, share: Double, active: Bool)] = ui.heroGroupMode == .byTool
            ? base.providerShares.map { ($0.provider.rawValue, $0.provider.displayName, PulseTheme.providerColor($0.provider), $0.share,
                                         appState.selectedProviderFilter == nil || appState.selectedProviderFilter == $0.provider) }
            : base.companyShares().map { ($0.company.rawValue, $0.company.displayName, PulseTheme.companyColor($0.company), $0.share,
                                          appState.selectedCompany == nil || appState.selectedCompany == $0.company) }
        if !parts.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                GeometryReader { geo in
                    HStack(spacing: 1.5) {
                        ForEach(parts, id: \.id) { part in
                            Rectangle().fill(part.color).opacity(part.active ? 1 : 0.25)
                                .frame(width: max(2, (geo.size.width - 1.5 * CGFloat(parts.count - 1)) * part.share))
                        }
                    }
                }
                .frame(height: 6)
                .clipShape(Capsule())
                HStack(spacing: 12) {
                    ForEach(parts.prefix(5), id: \.id) { part in
                        HStack(spacing: 4) {
                            RoundedRectangle(cornerRadius: 2).fill(part.color).frame(width: 7, height: 7)
                            Text(part.name)
                            Text(PulseDateHelpers.shareText(part.share)).monospacedDigit()
                        }
                    }
                    Spacer(minLength: 0)
                }
                .font(.caption2).lineLimit(1).minimumScaleFactor(0.8).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private var cacheSummary: some View {
        let cost = appState.activeReport.cost
        let cur = appState.preferences.currency
        if cost.cacheSavingsUSD > 0 {
            HStack(spacing: 5) {
                Image(systemName: "bolt.fill").font(.caption2)
                Text(L("缓存估省 \(PulseDateHelpers.formatCurrency(cost.cacheSavingsUSD, currency: cur, rateFromUSD: appState.exchangeRates[cur]))"))
                Text(String(format: L("命中率 %.1f%%"), appState.activeReport.cacheHitRate * 100)).opacity(0.85)
            }
            .font(.caption.weight(.medium)).monospacedDigit()
            .foregroundStyle(PulseTheme.cacheTeal)
            .lineLimit(1)
            .padding(.horizontal, 9)
            .padding(.vertical, 3)
            .background(PulseTheme.cacheTeal.opacity(0.13), in: Capsule())
            .help(L("与全部按普通输入计价相比，缓存读取少花的估算金额"))
        }
    }

    private func usageMetric(_ title: String, _ tokens: Int64) -> some View {
        let isEmpty = appState.activeReport.eventCount == 0
        return VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(isEmpty ? "—" : PulseDateHelpers.formatCompactTokens(tokens, unitStyle: appState.preferences.tokenUnitStyle))
                .font(.headline.monospacedDigit())
                .lineLimit(1)
                .minimumScaleFactor(0.6)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .help(isEmpty ? L("暂无记录") : "\(title) · \(tokens.formatted()) Token")
    }

    var lifetimeOverviewCard: some View {
        let stats = appState.lifetimeStats
        let unit = appState.preferences.tokenUnitStyle
        let slots = appState.seriesSlots.assign(stats.topModels.map(\.modelId))
        return GroupBox {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text(L("历史总览")).font(.subheadline.weight(.semibold))
                    Spacer()
                    Text(L("全部工具 · 不随筛选变化")).font(.caption).foregroundStyle(.secondary)
                }
                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 14) {
                    GridRow {
                        lifetimeStat(L("近 7 天"), PulseDateHelpers.formatCompactTokens(stats.tokens7d, unitStyle: unit))
                        lifetimeStat(L("近 30 天"), PulseDateHelpers.formatCompactTokens(stats.tokens30d, unitStyle: unit))
                    }
                    GridRow {
                        lifetimeStat(L("活跃日平均"), PulseDateHelpers.formatCompactTokens(stats.avgDailyTokens, unitStyle: unit))
                        lifetimeStat(L("累计活跃"), L("\(stats.activeDays) 天"))
                    }
                }
                Divider()
                if !stats.topModels.isEmpty {
                    Text(L("用得最多的模型")).font(.caption).foregroundStyle(.secondary)
                    VStack(spacing: 10) {
                        ForEach(stats.topModels) { item in
                            VStack(spacing: 5) {
                                HStack(spacing: 8) {
                                    Text(TrendColumns.name(item.modelId)).lineLimit(1).truncationMode(.middle)
                                    Spacer(minLength: 4)
                                    Text(PulseDateHelpers.formatCompactTokens(item.totalTokens, unitStyle: unit)).fontWeight(.medium)
                                    Text(PulseDateHelpers.shareText(item.share)).foregroundStyle(.secondary).frame(width: 36, alignment: .trailing)
                                }
                                .font(.callout).monospacedDigit()
                                GeometryReader { geo in
                                    Capsule().fill(PulseTheme.insetSurface)
                                    Capsule().fill(PulseTheme.seriesColor(slots[item.modelId])).frame(width: max(2, geo.size.width * item.share))
                                }
                                .frame(height: 4)
                            }
                        }
                    }
                }
                Spacer(minLength: 0)
                HStack {
                    Text(L("始于 \(stats.firstUsedDay ?? "—")"))
                    Spacer()
                    Text(stats.totalSessions > 0 ? L("共 \(stats.totalSessions) 个会话") : L("共 \(stats.totalEvents) 次调用"))
                }
                .font(.caption).monospacedDigit().foregroundStyle(.secondary)
            }
            .padding(6)
            .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    private func lifetimeStat(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.title3.weight(.semibold)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.75)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func modelEstimate(_ models: [ModelSummary]) -> String {
        let currency = appState.preferences.currency
        return models.costLabel(currency: currency, rate: appState.exchangeRates[currency])
    }

    private var hasActiveFilters: Bool {
        appState.selectedProviderFilter != nil || appState.selectedCompany != nil || appState.selectedProject != nil
            || !appState.projectSearchQuery.isEmpty || appState.selectedBucketId != nil
    }

    var distributionCardsSection: some View {
        let baseReport = appState.unfilteredRangeReport.models.isEmpty ? appState.activeReport : appState.unfilteredRangeReport
        let allExpanded = ui.expandedCardKey == "all"
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Text(L("用量分布")).font(.headline)
                Text(L("点击卡片筛选并展开模型明细")).font(.caption).foregroundStyle(.secondary)
                Spacer()
                if hasActiveFilters {
                    Button(L("清除筛选")) {
                        ui.expandedCardKey = nil
                        ui.sessionModel = nil
                        ui.sessionSearchQuery = ""
                        ui.sessionCompanyFilter = nil
                        appState.clearDrilldown()
                        appState.selectedProviderFilter = nil
                        Task { await appState.reloadReports(refreshData: false) }
                    }
                    .buttonStyle(.link).font(.callout)
                }
                Picker(L("分组维度"), selection: $ui.heroGroupMode) {
                    ForEach(HeroGroupMode.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                .onChange(of: ui.heroGroupMode) { _, _ in
                    ui.expandedCardKey = nil
                    ui.showAllDrawerModels = false
                }
            }

            LazyVGrid(columns: [GridItem(.adaptive(minimum: 160, maximum: .infinity), spacing: 12)], spacing: 12) {
                shareCard(
                    isSelected: appState.selectedProviderFilter == nil && appState.selectedCompany == nil,
                    isExpanded: allExpanded, tint: .accentColor, title: L("全部"), tokens: baseReport.cost.totalTokens, share: nil,
                    models: baseReport.models.count, estimate: baseReport.cost.estimateLabel(currency: appState.preferences.currency,
                        rate: appState.exchangeRates[appState.preferences.currency], includeAPI: false)
                ) {
                    Image(systemName: "square.stack.3d.up.fill").font(.callout).foregroundStyle(.secondary)
                } action: {
                    ui.showAllDrawerModels = false
                    ui.expandedCardKey = allExpanded ? nil : "all"
                    if appState.selectedProviderFilter != nil || appState.selectedCompany != nil {
                        appState.selectedCompany = nil
                        appState.selectedProviderFilter = nil
                        appState.selectedBucketId = nil
                        Task { await appState.reloadReports(refreshData: false) }
                    }
                }

                if ui.heroGroupMode == .byTool {
                    ForEach(baseReport.providerShares) { item in
                        let key = "tool:\(item.provider.rawValue)"
                        let models = baseReport.models.filter { $0.provider == item.provider }
                        let isExpanded = ui.expandedCardKey == key
                        shareCard(
                            isSelected: appState.selectedProviderFilter == item.provider, isExpanded: isExpanded,
                            tint: PulseTheme.providerColor(item.provider), title: item.provider.displayName, tokens: item.totalTokens,
                            share: item.share, models: models.count, estimate: modelEstimate(models), badge: primaryQuotaBadge(for: item.provider)
                        ) {
                            ProviderIconView(provider: item.provider, size: 16, colored: true)
                        } action: {
                            ui.showAllDrawerModels = false
                            ui.expandedCardKey = isExpanded ? nil : key
                            appState.selectedProviderFilter = isExpanded ? nil : item.provider
                            appState.selectedBucketId = nil
                            Task { await appState.reloadReports(refreshData: false) }
                        }
                    }
                } else {
                    ForEach(baseReport.companyShares()) { item in
                        let key = "company:\(item.company.rawValue)"
                        let isExpanded = ui.expandedCardKey == key
                        shareCard(
                            isSelected: appState.selectedCompany == item.company, isExpanded: isExpanded,
                            tint: PulseTheme.companyColor(item.company), title: item.company.displayName, tokens: item.totalTokens,
                            share: item.share, models: item.models.count, estimate: modelEstimate(item.models)
                        ) {
                            CompanyIconView(company: item.company, size: 16)
                        } action: {
                            ui.showAllDrawerModels = false
                            ui.expandedCardKey = isExpanded ? nil : key
                            appState.selectedCompany = isExpanded ? nil : item.company
                            Task { await appState.reloadReports(refreshData: false) }
                        }
                    }
                }
            }

            if let expandedKey = ui.expandedCardKey {
                GroupBox {
                    InlineModelBreakdownDrawer(
                        appState: appState,
                        ui: ui,
                        cardKey: expandedKey,
                        tintColor: drawerTint(for: expandedKey)
                    )
                    .padding(6)
                }
            }
        }
    }

    func drawerTint(for key: String) -> Color {
        if key.hasPrefix("company:"), let c = ModelCompany(rawValue: String(key.dropFirst("company:".count))) {
            return PulseTheme.companyColor(c)
        }
        if key.hasPrefix("tool:"), let p = ProviderID(rawValue: String(key.dropFirst("tool:".count))) {
            return PulseTheme.providerColor(p)
        }
        return PulseTheme.sapphire
    }

    private func shareCard(
        isSelected: Bool, isExpanded: Bool, tint: Color, title: String, tokens: Int64, share: Double?, models: Int, estimate: String,
        badge: (text: String, short: String, color: Color)? = nil, @ViewBuilder icon: () -> some View, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    icon().frame(width: 16, height: 16)
                    // The name matters more than the word next to the percentage.
                    ViewThatFits(in: .horizontal) {
                        ForEach(badge.map { [$0.text, $0.short] } ?? [""], id: \.self) { text in
                            HStack(spacing: 6) {
                                Text(title).font(.callout.weight(.medium)).lineLimit(1).minimumScaleFactor(0.85)
                                Spacer(minLength: 2)
                                if let badge {
                                    Text(text).font(.caption2.weight(.medium)).monospacedDigit().foregroundStyle(badge.color).fixedSize()
                                }
                            }
                        }
                    }
                    Image(systemName: "chevron.down").font(.caption2.weight(.semibold)).foregroundStyle(.tertiary)
                        .rotationEffect(.degrees(isExpanded ? 180 : 0))
                }
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(PulseDateHelpers.formatCompactTokens(tokens, unitStyle: appState.preferences.tokenUnitStyle))
                        .font(.title2.weight(.semibold)).fontDesign(.rounded).lineLimit(1).minimumScaleFactor(0.6)
                    if let share {
                        Text(share.formatted(.percent.precision(.fractionLength(1)))).font(.callout).foregroundStyle(.secondary)
                    }
                }
                HStack {
                    Text(L("\(models) 个模型")).fixedSize()
                    Spacer()
                    Text(estimate).lineLimit(1).minimumScaleFactor(0.75)
                }
                .font(.caption).foregroundStyle(.secondary)
                GeometryReader { geo in
                    Capsule().fill(PulseTheme.insetSurface)
                    Capsule().fill(tint).frame(width: max(2, geo.size.width * (share ?? 1)))
                }
                .frame(height: 3)
            }
            .monospacedDigit()
            .padding(12)
            .contentShape(RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(SelectableCardStyle(isSelected: isSelected, tint: tint))
        .help(isExpanded ? L("收起并取消筛选") : L("只看\(title)，并展开模型明细、Token 拆分与单价"))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    func primaryQuotaBadge(for provider: ProviderID) -> (text: String, short: String, color: Color)? {
        guard let w = appState.primaryWindow(for: provider),
              let rem = w.remainingPercent else { return nil }
        if let reset = w.resetsAt, reset <= Date() { return nil }
        let unconfirmed = appState.quotaStates[provider]?.hasRefreshIssue == true
        let left = PulseDateHelpers.percentNumber(rem) + "%"
        return (L("余 \(left)"), left, unconfirmed ? .secondary : UsagePalette.valueTint(usedPercent: 100 - rem))
    }

    var zoomButton: some View {
        Button { ui.showTrend = true } label: {
            Label(L("放大分析"), systemImage: "arrow.up.left.and.arrow.down.right")
        }.controlSize(.small)
    }

    var overviewTrendCard: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text(L("使用趋势")).font(.subheadline.weight(.semibold))
                    Spacer()
                    zoomButton
                    Button(L("完整时段  →")) { ui.activePage = .activity }.buttonStyle(.link).font(.caption)
                }
                UsageTrend(appState: appState, ui: ui, report: appState.activeReport, height: 150)
            }
            .padding(6)
            .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    func compactHeatmapCard(weeks: Int) -> some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text(L("近 \(weeks) 周每日用量")).font(.subheadline.weight(.semibold))
                    Spacer()
                    HeatmapScope(appState: appState)
                }
                PulseCalendarGrid(cells: appState.calendarDays, selectedDay: $ui.selectedHeatmapDay,
                                  unitStyle: appState.preferences.tokenUnitStyle, weeks: weeks, anchor: appState.heatmapAnchor,
                                  range: appState.heatmapRange) { date in
                    ui.inspectDate = date
                    ui.showDay = true
                }
                Spacer(minLength: 0)
                HStack(spacing: 6) {
                    if let day = ui.selectedHeatmapDay {
                        Text(day.day).monospacedDigit()
                        Text(day.eventCount == 0 ? L("无记录") : PulseDateHelpers.formatCompactTokens(day.totalTokens, unitStyle: appState.preferences.tokenUnitStyle))
                            .foregroundStyle(.secondary).monospacedDigit()
                        Spacer()
                        Button(L("按小时查看  →")) { ui.inspectDate = day.date; ui.activePage = .activity }.buttonStyle(.link)
                    } else {
                        Text(L("选择日期查看当天用量")).foregroundStyle(.secondary)
                        Spacer()
                        Button(L("全年热力图  →")) { ui.activePage = .activity }.buttonStyle(.link)
                    }
                }.font(.caption).lineLimit(1)
            }
            .padding(6)
            .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    var lowerDetailCard: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    Picker(L("明细"), selection: $ui.lowerTab) {
                        ForEach(LowerDetailTab.allCases) { tab in
                            Text(tab.title).tag(tab)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .fixedSize()

                    Spacer()

                    if ui.lowerTab == .daily {
                        Text(L("双击任意行查看时段详情"))
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    } else if ui.lowerTab == .models || ui.lowerTab == .projects {
                        Button(L("在检查器查看")) { ui.showInspector = true }
                            .font(.caption)
                            .buttonStyle(.link)
                    }
                }

                switch ui.lowerTab {
                case .daily:
                    dailyBreakdownSection
                case .models:
                    modelsBreakdownSection
                case .projects:
                    projectsBreakdownSection
                case .comparison:
                    UsageComparisonTable(appState: appState, ui: ui)
                }
            }
            .padding(6)
        }
    }
}

/// A card that can be picked. Selection shows as an outline, so its size and position never change.
struct SelectableCardStyle: ButtonStyle {
    let isSelected: Bool
    let tint: Color

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(isSelected ? AnyShapeStyle(tint.opacity(0.10)) : AnyShapeStyle(PulseTheme.insetSurface), in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(isSelected ? tint.opacity(0.75) : .clear, lineWidth: 1.5))
            .opacity(configuration.isPressed ? 0.7 : 1)
    }
}
