import AppKit
import PulseCore
import SwiftUI

// MARK: - 1. Real Cost Analysis Content & Sheet (mirrors TokenTracker CostAnalysisModal.jsx)

private struct CostGroup: Identifiable {
    let id: String
    let models: [ModelSummary]
    let tokens: Int64
    let usd: Double
    let unpriced: Bool

    static func rows(_ models: [ModelSummary]) -> [Self] {
        let suffixes = ["-tiered-xhigh", "-tiered-high", "-tiered-medium", "-tiered-low", "-tiered-minimal",
                        "-xhigh", "-high", "-medium", "-low", "-minimal", "-wm"]
        let sorted = models.sorted { $0.estimatedAPIEquivalentUSD > $1.estimatedAPIEquivalentUSD }
        var order: [String] = []
        var buckets: [String: [ModelSummary]] = [:]
        for model in sorted {
            let name = model.modelId
            var key = "single:" + model.id
            if name.lowercased().hasPrefix("gemini-"),
               let suffix = suffixes.first(where: { name.lowercased().hasSuffix($0) }) {
                key = String(name.dropLast(suffix.count))
            }
            if buckets[key] == nil { order.append(key) }
            buckets[key, default: []].append(model)
        }
        return order.map { key in
            let items = buckets[key] ?? []
            return Self(id: items.count == 1 ? "single:" + items[0].id : key, models: items,
                        tokens: items.reduce(Int64(0)) { $0 + $1.totalTokens },
                        usd: items.reduce(0.0) { $0 + $1.estimatedAPIEquivalentUSD },
                        unpriced: items.contains { $0.unpricedTokens > 0 })
        }.sorted { $0.usd > $1.usd }
    }
}

struct CostAnalysisContent: View {
    @Bindable var appState: PulseAppState
    @Bindable var ui: DashboardUIState
    var showHeaderSummary: Bool = true
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let report = appState.unfilteredRangeReport.models.isEmpty ? appState.activeReport : appState.unfilteredRangeReport
        let cur = appState.preferences.currency
        let rate = appState.exchangeRates[cur]
        let unit = appState.preferences.tokenUnitStyle
        let hasUnpriced = report.cost.hasUnpricedUsage
        let totalText: String = {
            if hasUnpriced && report.cost.estimatedAPIEquivalentUSD == 0 {
                return L("未定价")
            }
            let prefix = hasUnpriced ? "≥" : ""
            return prefix + PulseDateHelpers.formatCurrency(report.cost.estimatedAPIEquivalentUSD, currency: cur, rateFromUSD: rate)
        }()

        return VStack(alignment: .leading, spacing: 14) {
            if showHeaderSummary {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .top, spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(hasUnpriced ? L("已定价小计") : L("API 合计"))
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.secondary)
                            Text(totalText)
                                .font(.largeTitle.weight(.bold))
                                .fontDesign(.rounded)
                                .monospacedDigit()
                                .foregroundStyle(PulseTheme.costGreen)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 8)
                        Picker(L("分组"), selection: $ui.costSheetGroupMode) {
                            ForEach(HeroGroupMode.allCases) { m in
                                Text(m.title).tag(m)
                            }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .frame(width: Localization.isEnglish ? 176 : 144)
                    }

                    if report.cost.cacheSavingsUSD > 0 {
                        HStack(spacing: 6) {
                            Image(systemName: "bolt.fill")
                                .font(.caption2.weight(.semibold))
                            Text(L("缓存估省 \(PulseDateHelpers.formatCurrency(report.cost.cacheSavingsUSD, currency: cur, rateFromUSD: rate))"))
                                .monospacedDigit()
                            Text("·")
                                .foregroundStyle(PulseTheme.cacheTeal.opacity(0.6))
                            Text(String(format: L("命中率 %.1f%%"), report.cacheHitRate * 100))
                                .monospacedDigit()
                        }
                        .font(.caption.weight(.medium))
                        .foregroundStyle(PulseTheme.cacheTeal)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(PulseTheme.cacheTeal.opacity(0.13), in: Capsule())
                    }
                }
            } else {
                HStack(alignment: .center, spacing: 12) {
                    Text(L("模型成本明细"))
                        .font(.headline)
                    Spacer()
                    Picker(L("分组"), selection: $ui.costSheetGroupMode) {
                        ForEach(HeroGroupMode.allCases) { m in
                            Text(m.title).tag(m)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: Localization.isEnglish ? 176 : 144)
                }
            }

            Text(hasUnpriced
                ? L("≥ 表示仅计入已定价用量。金额为估算，展开模型可查看单价。")
                : L("金额按模型单价估算，实际扣费以账单为准。展开模型可查看单价。"))
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)

            Divider()

            HStack {
                Text(L("分组 / 模型")).frame(maxWidth: .infinity, alignment: .leading)
                Text(L("Token")).frame(width: 84, alignment: .trailing)
                Text(L("API 估算")).frame(width: 92, alignment: .trailing).help(L("按模型单价估算的 API 费用"))
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 4)

            if ui.costSheetGroupMode == .byCompany {
                let groups = report.companyShares().sorted { $0.estimatedUSD > $1.estimatedUSD }
                ForEach(groups) { g in
                    VStack(alignment: .leading, spacing: 2) {
                        costLine(tokens: g.totalTokens, cost: groupCostText(usd: g.estimatedUSD, hasUnpriced: g.hasUnpricedModels, cur: cur, rate: rate), unit: unit, strong: true) {
                            CompanyIconView(company: g.company, size: 16)
                            Text(g.company.displayName).fontWeight(.semibold)
                        }
                        costRows(g.models, showToolBadge: true, cur: cur, rate: rate, unit: unit)
                    }
                    Divider()
                }
            } else {
                let grouped = Dictionary(grouping: report.models, by: \.provider)
                let sortedProviders = grouped.keys.sorted { p1, p2 in
                    let u1 = (grouped[p1] ?? []).reduce(0.0) { $0 + $1.estimatedAPIEquivalentUSD }
                    let u2 = (grouped[p2] ?? []).reduce(0.0) { $0 + $1.estimatedAPIEquivalentUSD }
                    return u1 > u2
                }
                ForEach(sortedProviders) { pid in
                    let list = (grouped[pid] ?? []).sorted { $0.estimatedAPIEquivalentUSD > $1.estimatedAPIEquivalentUSD }
                    let tok = list.reduce(Int64(0)) { $0 + $1.totalTokens }
                    let usd = list.reduce(0.0) { $0 + $1.estimatedAPIEquivalentUSD }
                    let unpriced = list.contains { $0.unpricedTokens > 0 }
                    VStack(alignment: .leading, spacing: 2) {
                        costLine(tokens: tok, cost: groupCostText(usd: usd, hasUnpriced: unpriced, cur: cur, rate: rate), unit: unit, strong: true) {
                            ProviderIconView(provider: pid, size: 16, colored: true)
                            Text(pid.displayName).fontWeight(.semibold)
                        }
                        costRows(list, showToolBadge: false, cur: cur, rate: rate, unit: unit)
                    }
                    Divider()
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// One line of the list. All levels share the same two number columns.
    private func costLine(tokens: Int64, cost: String, unit: TokenUnitStyle, strong: Bool = false, @ViewBuilder name: () -> some View) -> some View {
        HStack(spacing: 6) {
            name()
            Spacer(minLength: 6)
            Text(PulseDateHelpers.formatCompactTokens(tokens, unitStyle: unit))
                .foregroundStyle(.secondary).frame(width: 84, alignment: .trailing)
            Group {
                if strong { Text(cost).fontWeight(.semibold) } else { EstimateLabel(text: cost) }
            }
            .frame(width: 92, alignment: .trailing)
        }
        .font(.callout).monospacedDigit()
        .padding(.horizontal, 4)
    }

    private func expandable(_ key: String, @ViewBuilder label: () -> some View, @ViewBuilder detail: () -> some View) -> some View {
        let open = ui.expandedCostModelKeys.contains(key)
        return VStack(alignment: .leading, spacing: 4) {
            Button {
                if open { ui.expandedCostModelKeys.remove(key) } else { ui.expandedCostModelKeys.insert(key) }
            } label: {
                HStack(spacing: 2) {
                    Image(systemName: "chevron.right").font(.caption2.weight(.semibold)).foregroundStyle(.tertiary)
                        .rotationEffect(.degrees(open ? 90 : 0)).frame(width: 12)
                    label()
                }
                .frame(minHeight: 26)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(open ? L("已展开") : L("已收起"))
            if open { detail().padding(.leading, 18) }
        }
    }

    private func costRows(_ models: [ModelSummary], showToolBadge: Bool, cur: CurrencyCode, rate: Double?, unit: TokenUnitStyle) -> some View {
        ForEach(CostGroup.rows(models)) { group in
            if group.id.hasPrefix("single:"), let model = group.models.first {
                costModelRow(m: model, showToolBadge: showToolBadge, cur: cur, rate: rate, unit: unit)
            } else {
                let scope = showToolBadge ? "company" : (group.models.first?.provider.rawValue ?? "")
                expandable("family:\(scope):\(group.id)") {
                    costLine(tokens: group.tokens, cost: groupCostText(usd: group.usd, hasUnpriced: group.unpriced, cur: cur, rate: rate), unit: unit) {
                        Text(group.id).lineLimit(1)
                        Text(L("\(group.models.count) 档")).font(.caption).foregroundStyle(.secondary)
                    }
                } detail: {
                    VStack(spacing: 0) {
                        ForEach(group.models) { model in
                            costModelRow(m: model, showToolBadge: showToolBadge, cur: cur, rate: rate, unit: unit)
                        }
                    }
                }
            }
        }
    }

    private func groupCostText(usd: Double, hasUnpriced: Bool, cur: CurrencyCode, rate: Double?) -> String {
        if hasUnpriced && usd == 0 { return L("未定价") }
        let prefix = hasUnpriced ? "≥" : ""
        return prefix + PulseDateHelpers.formatCurrency(usd, currency: cur, rateFromUSD: rate)
    }

    @ViewBuilder
    private func costModelRow(m: ModelSummary, showToolBadge: Bool, cur: CurrencyCode, rate: Double?, unit: TokenUnitStyle) -> some View {
        let key = "cost:\(m.id)"
        let fresh = max(0, m.inputTokens - m.cachedInputTokens - m.cacheWriteTokens)
        let rule = appState.pricingEngine.resolveRule(for: m.modelId, provider: m.provider, at: Date())

        expandable(key) {
            costLine(tokens: m.totalTokens, cost: m.costLabel(currency: cur, rate: rate), unit: unit) {
                Text(TrendColumns.name(m.modelId)).lineLimit(1).truncationMode(.middle)
                if showToolBadge { Text(m.provider.displayName).font(.caption).foregroundStyle(.secondary) }
            }
        } detail: {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 12) {
                    tokenMini(L("新输入"), fresh, unit)
                    tokenMini(L("缓存读"), m.cachedInputTokens, unit)
                    tokenMini(L("缓存写"), m.cacheWriteTokens, unit)
                    tokenMini(L("输出"), m.outputTokens, unit)
                    tokenMini(L("其中推理"), m.reasoningTokens, unit)
                }
                if let r = rule {
                    Text(String(format: L("每百万 Token：输入 $%.3f · 缓存读 $%.4f · 输出 $%.3f（%@）"),
                                r.inputPerMTok, r.cacheReadPerMTok, r.outputPerMTok, Localization.display(r.source)))
                        .foregroundStyle(.secondary)
                } else {
                    Text(L("没有这个模型的价格。可在设置的「模型价格」中补充或同步 OpenRouter。")).foregroundStyle(PulseTheme.warmAmber)
                }
                Text(L("缓存估省 \(PulseDateHelpers.formatCurrency(m.cacheSavingsUSD, currency: cur, rateFromUSD: rate)) · \(m.sessionCount) 个会话 · \(m.eventCount.formatted()) 次调用"))
                    .foregroundStyle(.secondary)
            }
            .font(.caption).monospacedDigit()
            .padding(.horizontal, 10).padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(PulseTheme.insetSurface, in: PulseTheme.concentricShape)
            .padding(.bottom, 6)
        }
    }

    private func tokenMini(_ label: String, _ val: Int64, _ unit: TokenUnitStyle) -> some View {
        HStack(spacing: 3) {
            Text(label).foregroundStyle(.tertiary)
            Text(PulseDateHelpers.formatCompactTokens(val, unitStyle: unit))
                .monospacedDigit()
                .foregroundStyle(.primary)
        }
        .font(.caption2)
    }
}

struct CostAnalysisSheet: View {
    @Bindable var appState: PulseAppState
    @Bindable var ui: DashboardUIState
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Label(L("API 明细"), systemImage: "dollarsign.circle.fill")
                    .font(.headline)
                Spacer()
                Button(L("完成")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            Divider()
            ScrollView(.vertical) {
                CostAnalysisContent(appState: appState, ui: ui)
                    .padding(20)
            }
        }
        .frame(width: 640, height: 640)
    }
}

// MARK: - 2. Inline Expandable Model Breakdown Drawer (mirrors TokenTracker UsageOverview.jsx)

struct InlineModelBreakdownDrawer: View {
    @Bindable var appState: PulseAppState
    @Bindable var ui: DashboardUIState
    let cardKey: String
    let tintColor: Color

    var body: some View {
        let baseReport = appState.unfilteredRangeReport.models.isEmpty ? appState.activeReport : appState.unfilteredRangeReport
        let cur = appState.preferences.currency
        let rate = appState.exchangeRates[cur]
        let unit = appState.preferences.tokenUnitStyle

        let resolved = resolveSelection(in: baseReport)
        let denom = max(Int64(1), resolved.totalTokens)
        let inputTotal = resolved.freshInput + resolved.cachedInput + resolved.cacheWrite
        let hitRate = inputTotal > 0 ? (Double(resolved.cachedInput) / Double(inputTotal) * 100) : 0
        let visibleModels = ui.showAllDrawerModels ? resolved.models : Array(resolved.models.prefix(8))
        let hiddenCount = max(0, resolved.models.count - visibleModels.count)

        return VStack(alignment: .leading, spacing: 10) {
            Divider()

            HStack(spacing: 8) {
                if let company = resolved.company {
                    CompanyIconView(company: company, size: 15)
                } else if let provider = resolved.provider {
                    ProviderIconView(provider: provider, size: 15, colored: true)
                } else {
                    Image(systemName: "square.stack.3d.up.fill")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                Text(resolved.title)
                    .font(.subheadline.weight(.semibold))
                Text(L("\(resolved.models.count) 个模型"))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(PulseTheme.insetSurface, in: Capsule())
                Spacer()
                Button(L("收起")) {
                    ui.expandedCardKey = nil
                }
                .font(.caption)
                .buttonStyle(.borderless)
            }

            if inputTotal > 0 {
                Text(String(
                    format: L("缓存命中率 %.1f%% · 复用 %@ / 总输入 %@ · 缓存节省 %@"),
                    hitRate,
                    PulseDateHelpers.formatCompactTokens(resolved.cachedInput, unitStyle: unit),
                    PulseDateHelpers.formatCompactTokens(inputTotal, unitStyle: unit),
                    PulseDateHelpers.formatCurrency(resolved.cacheSavingsUSD, currency: cur, rateFromUSD: rate)
                ))
                .font(.caption2)
                .foregroundStyle(.secondary)
                .monospacedDigit()
            }

            VStack(spacing: 8) {
                ForEach(visibleModels) { m in
                    let rowKey = "ov:\(cardKey):\(m.id)"
                    let pct = Double(m.totalTokens) / Double(denom) * 100
                    let fresh = max(0, m.inputTokens - m.cachedInputTokens - m.cacheWriteTokens)
                    let rule = appState.pricingEngine.resolveRule(for: m.modelId, provider: m.provider, at: Date())

                    VStack(alignment: .leading, spacing: 5) {
                        DisclosureGroup(isExpanded: ui.modelExpansion(rowKey)) {
                            VStack(alignment: .leading, spacing: 4) {
                                HStack(spacing: 12) {
                                    splitItem(L("新输入"), fresh, unit)
                                    splitItem(L("缓存读"), m.cachedInputTokens, unit)
                                    splitItem(L("缓存写"), m.cacheWriteTokens, unit)
                                    splitItem(L("输出"), m.outputTokens, unit)
                                    splitItem(L("其中推理"), m.reasoningTokens, unit)
                                }
                                if let r = rule {
                                    Text(String(
                                        format: L("每百万 Token · 输入 $%.3f · 缓存读 $%.4f · 输出 $%.3f（%@）· 省 %@"),
                                        r.inputPerMTok, r.cacheReadPerMTok, r.outputPerMTok, r.source,
                                        PulseDateHelpers.formatCurrency(m.cacheSavingsUSD, currency: cur, rateFromUSD: rate)
                                    ))
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                } else {
                                    Text(L("未定价。可在「设置 → 模型价格」补充或同步 OpenRouter。"))
                                        .font(.caption2)
                                        .foregroundStyle(.orange)
                                }
                            }
                            .padding(.vertical, 6)
                            .padding(.horizontal, 8)
                            .background(PulseTheme.insetSurface, in: PulseTheme.concentricShape)
                        } label: {
                            HStack(spacing: 8) {
                                Text(m.modelId)
                                    .font(.caption.monospaced().weight(.medium))
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                if resolved.showToolBadge {
                                    Text(m.provider.displayName)
                                        .font(.caption2.weight(.medium))
                                        .foregroundStyle(.secondary)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 1.5)
                                        .background(PulseTheme.insetSurface, in: Capsule())
                                }
                                Spacer(minLength: 8)
                                Text(PulseDateHelpers.formatCompactTokens(m.totalTokens, unitStyle: unit))
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                                    .frame(width: 72, alignment: .trailing)
                                EstimateLabel(text: m.costLabel(currency: cur, rate: rate))
                                    .foregroundStyle(.secondary)
                                    .frame(width: 76, alignment: .trailing)
                                Text(String(format: "%.1f%%", pct))
                                    .font(.caption.monospacedDigit().weight(.semibold))
                                    .frame(width: 46, alignment: .trailing)
                            }
                            .padding(.vertical, 3)
                            .padding(.horizontal, 4)
                            .contentShape(Rectangle())
                        }
                        ProgressView(value: min(1, max(0, pct / 100)))
                            .progressViewStyle(.linear).controlSize(.mini).tint(tintColor)
                    }
                }

                if resolved.models.count > 8 {
                    HStack {
                        Spacer()
                        Button(ui.showAllDrawerModels ? L("仅显示前 8 个模型") : L("展开其余 \(hiddenCount) 个模型（共 \(resolved.models.count)）")) {
                            ui.showAllDrawerModels.toggle()
                        }
                        .font(.caption)
                        .buttonStyle(.link)
                        Spacer()
                    }
                    .padding(.top, 2)
                }
            }
        }
        .padding(.top, 4)
    }

    private struct ResolvedGroup {
        let title: String
        let company: ModelCompany?
        let provider: ProviderID?
        let models: [ModelSummary]
        let totalTokens: Int64
        let freshInput: Int64
        let cachedInput: Int64
        let cacheWrite: Int64
        let cacheSavingsUSD: Double
        let showToolBadge: Bool
    }

    private func resolveSelection(in report: AnalyticsReport) -> ResolvedGroup {
        if cardKey.hasPrefix("company:"),
           let raw = Optional(String(cardKey.dropFirst("company:".count))),
           let company = ModelCompany(rawValue: raw),
           let group = report.companyShares().first(where: { $0.company == company }) {
            return ResolvedGroup(
                title: L("\(company.displayName) 模型明细"),
                company: company,
                provider: nil,
                models: group.models,
                totalTokens: group.totalTokens,
                freshInput: group.freshInputTokens,
                cachedInput: group.cachedInputTokens,
                cacheWrite: group.cacheWriteTokens,
                cacheSavingsUSD: group.cacheSavingsUSD,
                showToolBadge: true
            )
        }
        if cardKey.hasPrefix("tool:"),
           let raw = Optional(String(cardKey.dropFirst("tool:".count))),
           let pid = ProviderID(rawValue: raw) {
            let list = report.models.filter { $0.provider == pid }.sorted { $0.totalTokens > $1.totalTokens }
            let total = list.reduce(Int64(0)) { $0 + $1.totalTokens }
            let fresh = list.reduce(Int64(0)) { $0 + max(0, $1.inputTokens - $1.cachedInputTokens - $1.cacheWriteTokens) }
            let cached = list.reduce(Int64(0)) { $0 + $1.cachedInputTokens }
            let cacheWrite = list.reduce(Int64(0)) { $0 + $1.cacheWriteTokens }
            let savings = list.reduce(0.0) { $0 + $1.cacheSavingsUSD }
            return ResolvedGroup(
                title: L("\(pid.displayName) 模型明细"),
                company: nil,
                provider: pid,
                models: list,
                totalTokens: total,
                freshInput: fresh,
                cachedInput: cached,
                cacheWrite: cacheWrite,
                cacheSavingsUSD: savings,
                showToolBadge: false
            )
        }
        let all = report.models.sorted { $0.totalTokens > $1.totalTokens }
        return ResolvedGroup(
            title: L("全部模型明细（跨工具汇总）"),
            company: nil,
            provider: nil,
            models: all,
            totalTokens: report.cost.totalTokens,
            freshInput: max(0, report.inputTokens - report.cachedInputTokens - report.cacheWriteTokens),
            cachedInput: report.cachedInputTokens,
            cacheWrite: report.cacheWriteTokens,
            cacheSavingsUSD: report.cost.cacheSavingsUSD,
            showToolBadge: true
        )
    }

    private func splitItem(_ label: String, _ val: Int64, _ unit: TokenUnitStyle) -> some View {
        HStack(spacing: 3) {
            Text(label).foregroundStyle(.tertiary)
            Text(PulseDateHelpers.formatCompactTokens(val, unitStyle: unit)).monospacedDigit()
        }
        .font(.caption2)
    }
}

// MARK: - 3. Sortable Comparison Table (mirrors TokenTracker UsageAnalysisTable.jsx)

struct ComparisonRow: Identifiable, Sendable {
    let id: String
    let name: String
    let company: ModelCompany?
    let provider: ProviderID?
    let tokens: Int64
    let output: Int64
    let cacheHitRate: Double?
    let cacheHitSortValue: Double
    let cacheSavingsUSD: Double
    let costUSD: Double
    let isPartial: Bool
    let events: Int
}

struct UsageComparisonTable: View {
    @Bindable var appState: PulseAppState
    @Bindable var ui: DashboardUIState

    var body: some View {
        let cur = appState.preferences.currency
        let rate = appState.exchangeRates[cur]
        let unit = appState.preferences.tokenUnitStyle
        let rows = sortedRows()

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Picker(L("对比维度"), selection: $ui.analysisGroupMode) {
                    ForEach(AnalysisGroupMode.allCases) { m in
                        Text(m.title).tag(m)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: Localization.isEnglish ? 270 : 210)

                Spacer()

                Toggle(L("缓存命中"), isOn: $ui.analysisShowCache)
                    .toggleStyle(.checkbox)
                    .controlSize(.small)

                Button(L("复制 CSV"), systemImage: "doc.on.doc") {
                    copyCSV(rows)
                }
                .controlSize(.small)
            }

            if rows.isEmpty {
                ContentUnavailableView(L("当前时间范围暂无对比数据"), systemImage: "tablecells")
                    .frame(maxWidth: .infinity, minHeight: 120)
            } else {
                Table(rows, selection: $ui.selectedComparisonId, sortOrder: $ui.comparisonSortOrder) {
                    TableColumn(L("名称"), value: \.name) { r in
                        HStack(spacing: 6) {
                            if let c = r.company {
                                CompanyIconView(company: c, size: 13)
                            } else if let p = r.provider {
                                ProviderIconView(provider: p, size: 13, colored: true)
                            }
                            Text(r.name)
                                .font(ui.analysisGroupMode == .model ? .caption.monospaced() : .caption.weight(.medium))
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                    }
                    .width(min: 140, ideal: 220)

                    TableColumn(L("总 Token"), value: \.tokens) { r in
                        Text(PulseDateHelpers.formatCompactTokens(r.tokens, unitStyle: unit))
                            .font(.caption.monospacedDigit().weight(.semibold))
                    }
                    .width(min: 76, ideal: 90)
                    .alignment(.trailing)

                    TableColumn(L("输出"), value: \.output) { r in
                        Text(PulseDateHelpers.formatCompactTokens(r.output, unitStyle: unit))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    .width(min: 66, ideal: 78)
                    .alignment(.trailing)

                    if ui.analysisShowCache {
                        TableColumn(L("缓存命中"), value: \.cacheHitSortValue) { r in
                            Text(r.cacheHitRate.map { String(format: "%.1f%%", $0 * 100) } ?? "—")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        .width(min: 66, ideal: 78)
                        .alignment(.trailing)
                    }

                    TableColumn(L("缓存节省"), value: \.cacheSavingsUSD) { r in
                        Text(r.cacheSavingsUSD > 0 ? PulseDateHelpers.formatCurrency(r.cacheSavingsUSD, currency: cur, rateFromUSD: rate) : "—")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(PulseTheme.cacheTeal)
                    }
                    .width(min: 72, ideal: 86)
                    .alignment(.trailing)

                    TableColumn("API", value: \.costUSD) { r in
                        if r.isPartial && r.costUSD == 0 {
                            Text(L("未定价"))
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(PulseTheme.warmAmber)
                        } else {
                            let prefix = r.isPartial ? "≥" : ""
                            Text(prefix + PulseDateHelpers.formatCurrency(r.costUSD, currency: cur, rateFromUSD: rate))
                                .font(.caption.monospacedDigit())
                        }
                    }
                    .width(min: 72, ideal: 88)
                    .alignment(.trailing)

                    TableColumn(L("调用数"), value: \.events) { r in
                        Text("\(r.events)")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    .width(min: 54, ideal: 68)
                    .alignment(.trailing)
                }
                .contextMenu(forSelectionType: String.self) { ids in
                    if let id = ids.first, let r = rows.first(where: { $0.id == id }) {
                        Button(L("拷贝此行摘要")) {
                            let summary = L("\(r.name) · \(r.tokens.formatted()) Token · \(r.events) 次调用")
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(summary, forType: .string)
                            ui.statusBanner = StatusNote(L("已拷贝摘要"))
                        }
                    }
                    Button(L("复制全部 CSV")) { copyCSV(rows) }
                }
                .frame(height: PulseTheme.tableHeight(rows: rows.count, limit: 380))
            }
        }
    }

    private func sortedRows() -> [ComparisonRow] {
        let report = appState.activeReport
        let base: [ComparisonRow]
        switch ui.analysisGroupMode {
        case .company:
            base = report.companyShares().map { g in
                let hit = (g.freshInputTokens + g.cachedInputTokens + g.cacheWriteTokens) > 0 ? g.cacheHitRate : nil
                return ComparisonRow(
                    id: "c:\(g.company.rawValue)",
                    name: g.company.displayName,
                    company: g.company,
                    provider: nil,
                    tokens: g.totalTokens,
                    output: g.outputTokens,
                    cacheHitRate: hit,
                    cacheHitSortValue: hit ?? -1,
                    cacheSavingsUSD: g.cacheSavingsUSD,
                    costUSD: g.estimatedUSD,
                    isPartial: g.hasUnpricedModels,
                    events: g.eventCount
                )
            }
        case .tool:
            let grouped = Dictionary(grouping: report.models, by: \.provider)
            base = grouped.map { pid, list in
                let tok = list.reduce(Int64(0)) { $0 + $1.totalTokens }
                let out = list.reduce(Int64(0)) { $0 + $1.outputTokens }
                let inp = list.reduce(Int64(0)) { $0 + $1.inputTokens }
                let cached = list.reduce(Int64(0)) { $0 + $1.cachedInputTokens }
                let savings = list.reduce(0.0) { $0 + $1.cacheSavingsUSD }
                let usd = list.reduce(0.0) { $0 + $1.estimatedAPIEquivalentUSD }
                let evs = list.reduce(0) { $0 + $1.eventCount }
                let partial = list.contains { $0.unpricedTokens > 0 }
                let hit = inp > 0 ? Double(cached) / Double(inp) : nil
                return ComparisonRow(
                    id: "t:\(pid.rawValue)",
                    name: pid.displayName,
                    company: nil,
                    provider: pid,
                    tokens: tok,
                    output: out,
                    cacheHitRate: hit,
                    cacheHitSortValue: hit ?? -1,
                    cacheSavingsUSD: savings,
                    costUSD: usd,
                    isPartial: partial,
                    events: evs
                )
            }
        case .model:
            base = report.models.map { m in
                let hit = m.inputTokens > 0 ? Double(m.cachedInputTokens) / Double(m.inputTokens) : nil
                return ComparisonRow(
                    id: "m:\(m.id)",
                    name: m.modelId,
                    company: nil,
                    provider: m.provider,
                    tokens: m.totalTokens,
                    output: m.outputTokens,
                    cacheHitRate: hit,
                    cacheHitSortValue: hit ?? -1,
                    cacheSavingsUSD: m.cacheSavingsUSD,
                    costUSD: m.estimatedAPIEquivalentUSD,
                    isPartial: m.unpricedTokens > 0,
                    events: m.eventCount
                )
            }
        }
        return base.sorted(using: ui.comparisonSortOrder)
    }

    private func copyCSV(_ rows: [ComparisonRow]) {
        var lines = [L("名称,总Token,输出,缓存命中率,缓存节省USD,估算成本USD,调用数")]
        for r in rows {
            let safeName = r.name.replacingOccurrences(of: "\"", with: "\"\"")
            let cacheStr = r.cacheHitRate.map { String(format: "%.1f%%", $0 * 100) } ?? ""
            lines.append("\"\(safeName)\",\(r.tokens),\(r.output),\(cacheStr),\(String(format: "%.4f", r.cacheSavingsUSD)),\(String(format: "%.4f", r.costUSD)),\(r.events)")
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(lines.joined(separator: "\n"), forType: .string)
        ui.statusBanner = StatusNote(L("已复制对比表 CSV（共 \(rows.count) 行）到剪贴板。"))
    }
}

// MARK: - 4. Session Master-Detail Inspector Panel & Modal Sheet
