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
            return Self(id: key, models: items,
                        tokens: items.reduce(Int64(0)) { $0 + $1.totalTokens },
                        usd: items.reduce(0.0) { $0 + $1.estimatedAPIEquivalentUSD },
                        unpriced: items.contains { !$0.isPriced && $0.totalTokens > 0 })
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
                return "未定价"
            }
            let prefix = hasUnpriced ? "≥" : ""
            return prefix + PulseDateHelpers.formatCurrency(report.cost.estimatedAPIEquivalentUSD, currency: cur, rateFromUSD: rate)
        }()

        return VStack(alignment: .leading, spacing: 14) {
            if showHeaderSummary {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .top, spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(hasUnpriced ? "已定价小计" : "API 合计")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.secondary)
                            Text(totalText)
                                .font(.system(size: 30, weight: .bold, design: .rounded))
                                .monospacedDigit()
                                .foregroundStyle(PulseTheme.costGreen)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 8)
                        Picker("分组", selection: $ui.costSheetGroupMode) {
                            ForEach(HeroGroupMode.allCases) { m in
                                Text(m.rawValue).tag(m)
                            }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .frame(width: 144)
                    }

                    if report.cost.cacheSavingsUSD > 0 {
                        HStack(spacing: 6) {
                            Image(systemName: "bolt.fill")
                                .font(.system(size: 10, weight: .semibold))
                            Text("缓存已省 \(PulseDateHelpers.formatCurrency(report.cost.cacheSavingsUSD, currency: cur, rateFromUSD: rate))")
                                .monospacedDigit()
                            Text("·")
                                .foregroundStyle(PulseTheme.cacheTeal.opacity(0.6))
                            Text(String(format: "命中率 %.1f%%", report.cacheHitRate * 100))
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
                    Text("模型成本明细")
                        .font(.headline)
                    Spacer()
                    Picker("分组", selection: $ui.costSheetGroupMode) {
                        ForEach(HeroGroupMode.allCases) { m in
                            Text(m.rawValue).tag(m)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 144)
                }
            }

            Text(hasUnpriced
                ? "≥ 表示仅计入已定价用量。金额为估算，展开模型可查看单价。"
                : "金额按模型单价估算，实际扣费以账单为准。展开模型可查看单价。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)

            Divider()

            HStack {
                Text("分组 / 模型").frame(maxWidth: .infinity, alignment: .leading)
                Text("Tokens").frame(width: 78, alignment: .trailing)
                Text("API").frame(width: 82, alignment: .trailing).help("按模型单价估算的 API 费用")
            }
            .font(.caption2.weight(.semibold))
            .foregroundStyle(.tertiary)
            .padding(.horizontal, 4)

            if ui.costSheetGroupMode == .byCompany {
                let groups = report.companyShares().sorted { $0.estimatedUSD > $1.estimatedUSD }
                ForEach(groups) { g in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 8) {
                            CompanyIconView(company: g.company, size: 15)
                            Text(g.company.displayName)
                                .font(.subheadline.weight(.semibold))
                            Spacer()
                            Text(PulseDateHelpers.formatCompactTokens(g.totalTokens, unitStyle: unit))
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                                .frame(width: 78, alignment: .trailing)
                            Text(groupCostText(usd: g.estimatedUSD, hasUnpriced: g.hasUnpricedModels, cur: cur, rate: rate))
                                .font(.subheadline.weight(.semibold))
                                .monospacedDigit()
                                .frame(width: 82, alignment: .trailing)
                        }
                        .padding(.horizontal, 4)
                        .padding(.top, 4)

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
                    let unpriced = list.contains { !$0.isPriced && $0.totalTokens > 0 }
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 8) {
                            ProviderIconView(provider: pid, size: 15, colored: true)
                            Text(pid.displayName)
                                .font(.subheadline.weight(.semibold))
                            Spacer()
                            Text(PulseDateHelpers.formatCompactTokens(tok, unitStyle: unit))
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                                .frame(width: 78, alignment: .trailing)
                            Text(groupCostText(usd: usd, hasUnpriced: unpriced, cur: cur, rate: rate))
                                .font(.subheadline.weight(.semibold))
                                .monospacedDigit()
                                .frame(width: 82, alignment: .trailing)
                        }
                        .padding(.horizontal, 4)
                        .padding(.top, 4)

                        costRows(list, showToolBadge: false, cur: cur, rate: rate, unit: unit)
                    }
                    Divider()
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func costExpansion(_ key: String) -> Binding<Bool> {
        Binding(
            get: { ui.expandedCostModelKeys.contains(key) },
            set: { show in
                if show { ui.expandedCostModelKeys.insert(key) }
                else { ui.expandedCostModelKeys.remove(key) }
            }
        )
    }

    private func costRows(_ models: [ModelSummary], showToolBadge: Bool, cur: CurrencyCode, rate: Double?, unit: TokenUnitStyle) -> some View {
        ForEach(CostGroup.rows(models)) { group in
            if group.id.hasPrefix("single:"), let model = group.models.first {
                costModelRow(m: model, showToolBadge: showToolBadge, cur: cur, rate: rate, unit: unit)
            } else {
                let scope = showToolBadge ? "company" : (group.models.first?.provider.rawValue ?? "")
                let key = "family:\(scope):\(group.id)"
                DisclosureGroup(isExpanded: costExpansion(key)) {
                    ForEach(group.models) { model in
                        costModelRow(m: model, showToolBadge: showToolBadge, cur: cur, rate: rate, unit: unit)
                    }
                } label: {
                    HStack(spacing: 6) {
                        Text(group.id).font(.caption.monospaced()).lineLimit(1)
                        Spacer()
                        Text(PulseDateHelpers.formatCompactTokens(group.tokens, unitStyle: unit))
                            .foregroundStyle(.secondary).frame(width: 78, alignment: .trailing)
                        Text(groupCostText(usd: group.usd, hasUnpriced: group.unpriced, cur: cur, rate: rate))
                            .frame(width: 82, alignment: .trailing)
                    }
                    .font(.caption.monospacedDigit())
                    .padding(.vertical, 4).padding(.horizontal, 6).contentShape(Rectangle())
                }
            }
        }
    }

    private func groupCostText(usd: Double, hasUnpriced: Bool, cur: CurrencyCode, rate: Double?) -> String {
        if hasUnpriced && usd == 0 { return "未定价" }
        let prefix = hasUnpriced ? "≥" : ""
        return prefix + PulseDateHelpers.formatCurrency(usd, currency: cur, rateFromUSD: rate)
    }

    @ViewBuilder
    private func costModelRow(m: ModelSummary, showToolBadge: Bool, cur: CurrencyCode, rate: Double?, unit: TokenUnitStyle) -> some View {
        let key = "cost:\(m.id)"
        let fresh = max(0, m.inputTokens - m.cachedInputTokens - m.cacheWriteTokens)
        let rule = appState.pricingEngine.resolveRule(for: m.modelId, provider: m.provider, at: Date())

        DisclosureGroup(isExpanded: costExpansion(key)) {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 12) {
                    tokenMini("新输入", fresh, unit)
                    tokenMini("缓存读", m.cachedInputTokens, unit)
                    tokenMini("缓存写", m.cacheWriteTokens, unit)
                    tokenMini("输出", m.outputTokens, unit)
                    tokenMini("推理", m.reasoningTokens, unit)
                }
                if let r = rule {
                    Text(String(
                        format: "每百万 Token · 输入 $%.3f · 缓存读 $%.4f · 输出 $%.3f（%@）",
                        r.inputPerMTok, r.cacheReadPerMTok, r.outputPerMTok, r.source
                    ))
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                } else {
                    Text("未定价。可在「设置 → 模型价格」补充或同步 OpenRouter。")
                        .font(.system(size: 10))
                        .foregroundStyle(.orange)
                }
                HStack(spacing: 12) {
                    Text("缓存节省：\(PulseDateHelpers.formatCurrency(m.cacheSavingsUSD, currency: cur, rateFromUSD: rate))")
                    Text("会话 \(m.sessionCount) · 调用 \(m.eventCount)")
                }
                .font(.system(size: 10).monospacedDigit())
                .foregroundStyle(.tertiary)
            }
            .padding(.leading, 4)
            .padding(.trailing, 8)
            .padding(.vertical, 6)
            .background(PulseTheme.insetSurface(for: colorScheme), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        } label: {
            HStack(spacing: 6) {
                Text(m.modelId)
                    .font(.caption.monospaced())
                    .lineLimit(1)
                    .truncationMode(.middle)
                if showToolBadge {
                    Text(m.provider.displayName)
                        .font(.system(size: 9, weight: .medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(.quaternary.opacity(0.6), in: Capsule())
                }
                Spacer(minLength: 6)
                Text(PulseDateHelpers.formatCompactTokens(m.totalTokens, unitStyle: unit))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(width: 78, alignment: .trailing)
                if m.isPriced {
                    Text(PulseDateHelpers.formatCurrency(m.estimatedAPIEquivalentUSD, currency: cur, rateFromUSD: rate))
                        .font(.caption.monospacedDigit())
                        .frame(width: 82, alignment: .trailing)
                } else {
                    Text("未定价")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.orange)
                        .frame(width: 82, alignment: .trailing)
                }
            }
            .padding(.vertical, 4)
            .padding(.horizontal, 6)
            .contentShape(Rectangle())
        }
    }

    private func tokenMini(_ label: String, _ val: Int64, _ unit: TokenUnitStyle) -> some View {
        HStack(spacing: 3) {
            Text(label).foregroundStyle(.tertiary)
            Text(PulseDateHelpers.formatCompactTokens(val, unitStyle: unit))
                .monospacedDigit()
                .foregroundStyle(.primary)
        }
        .font(.system(size: 10))
    }
}

struct CostAnalysisSheet: View {
    @Bindable var appState: PulseAppState
    @Bindable var ui: DashboardUIState
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Label("API 明细", systemImage: "dollarsign.circle.fill")
                    .font(.headline)
                Spacer()
                Button("完成") { dismiss() }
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
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                }
                Text(resolved.title)
                    .font(.subheadline.weight(.semibold))
                Text("\(resolved.models.count) 个模型")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1.5)
                    .background(.quaternary.opacity(0.6), in: Capsule())
                Spacer()
                Button("收起") {
                    ui.expandedCardKey = nil
                }
                .font(.caption)
                .buttonStyle(.borderless)
            }

            if inputTotal > 0 {
                Text(String(
                    format: "缓存命中率 %.1f%% · 复用 %@ / 总输入 %@ · 缓存节省 %@",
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
                                    splitItem("新输入", fresh, unit)
                                    splitItem("缓存读", m.cachedInputTokens, unit)
                                    splitItem("缓存写", m.cacheWriteTokens, unit)
                                    splitItem("输出", m.outputTokens, unit)
                                    splitItem("推理", m.reasoningTokens, unit)
                                }
                                if let r = rule {
                                    Text(String(
                                        format: "每百万 Token · 输入 $%.3f · 缓存读 $%.4f · 输出 $%.3f（%@）· 省 %@",
                                        r.inputPerMTok, r.cacheReadPerMTok, r.outputPerMTok, r.source,
                                        PulseDateHelpers.formatCurrency(m.cacheSavingsUSD, currency: cur, rateFromUSD: rate)
                                    ))
                                    .font(.system(size: 10))
                                    .foregroundStyle(.secondary)
                                } else {
                                    Text("未定价。可在「设置 → 模型价格」补充或同步 OpenRouter。")
                                        .font(.system(size: 10))
                                        .foregroundStyle(.orange)
                                }
                            }
                            .padding(.vertical, 5)
                            .padding(.horizontal, 8)
                            .background(.quaternary.opacity(0.28), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                        } label: {
                            HStack(spacing: 8) {
                                Text(m.modelId)
                                    .font(.caption.monospaced().weight(.medium))
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                if resolved.showToolBadge {
                                    Text(m.provider.displayName)
                                        .font(.system(size: 9, weight: .medium))
                                        .foregroundStyle(.secondary)
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 1)
                                        .background(.quaternary.opacity(0.6), in: Capsule())
                                }
                                Spacer(minLength: 8)
                                Text(PulseDateHelpers.formatCompactTokens(m.totalTokens, unitStyle: unit))
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                                    .frame(width: 72, alignment: .trailing)
                                if m.isPriced {
                                    Text(PulseDateHelpers.formatCurrency(m.estimatedAPIEquivalentUSD, currency: cur, rateFromUSD: rate))
                                        .font(.caption.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                        .frame(width: 68, alignment: .trailing)
                                } else {
                                    Text("未定价")
                                        .font(.system(size: 10, weight: .semibold))
                                        .foregroundStyle(.orange)
                                        .frame(width: 68, alignment: .trailing)
                                }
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
                        Button(ui.showAllDrawerModels ? "仅显示前 8 个模型" : "展开其余 \(hiddenCount) 个模型（共 \(resolved.models.count)）") {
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
                title: "\(company.displayName) 模型明细",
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
                title: "\(pid.displayName) 模型明细",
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
            title: "全部模型明细（跨工具汇总）",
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
        .font(.system(size: 10))
    }
}

// MARK: - 3. Sortable Comparison Table (mirrors TokenTracker UsageAnalysisTable.jsx)

struct UsageComparisonTable: View {
    @Bindable var appState: PulseAppState
    @Bindable var ui: DashboardUIState

    private struct ComparisonRow: Identifiable {
        let id: String
        let name: String
        let company: ModelCompany?
        let provider: ProviderID?
        let tokens: Int64
        let output: Int64
        let cacheHitRate: Double?
        let cacheSavingsUSD: Double
        let costUSD: Double
        let isPartial: Bool
        let events: Int
    }

    var body: some View {
        let cur = appState.preferences.currency
        let rate = appState.exchangeRates[cur]
        let unit = appState.preferences.tokenUnitStyle
        let rows = sortedRows()

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Picker("对比维度", selection: $ui.analysisGroupMode) {
                    ForEach(AnalysisGroupMode.allCases) { m in
                        Text(m.rawValue).tag(m)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 210)

                Spacer()

                Toggle("缓存命中", isOn: $ui.analysisShowCache)
                    .toggleStyle(.checkbox)
                    .controlSize(.small)

                Button {
                    copyCSV(rows)
                } label: {
                    Label("复制 CSV", systemImage: "doc.on.doc")
                        .font(.caption)
                }
                .controlSize(.small)
            }

            if rows.isEmpty {
                Text("当前时间范围暂无对比数据。")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 80)
            } else {
                HStack(spacing: 8) {
                    colHeader("名称", key: "name", width: nil, alignment: .leading)
                    colHeader("总 Token", key: "tokens", width: 78, alignment: .trailing)
                    colHeader("输出", key: "output", width: 68, alignment: .trailing)
                    if ui.analysisShowCache {
                        colHeader("缓存命中", key: "cache", width: 68, alignment: .trailing)
                    }
                    colHeader("缓存节省", key: "savings", width: 78, alignment: .trailing)
                    colHeader("API", key: "cost", width: 80, alignment: .trailing)
                    colHeader("调用数", key: "events", width: 58, alignment: .trailing)
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 4)
                Divider()

                ForEach(rows) { r in
                    let rowKey = "cmp:\(r.id)"
                    let isHovered = ui.hoveredRowID == rowKey
                    HStack(spacing: 8) {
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
                        .frame(maxWidth: .infinity, alignment: .leading)

                        Text(PulseDateHelpers.formatCompactTokens(r.tokens, unitStyle: unit))
                            .font(.caption.monospacedDigit().weight(.semibold))
                            .frame(width: 78, alignment: .trailing)

                        Text(PulseDateHelpers.formatCompactTokens(r.output, unitStyle: unit))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .frame(width: 68, alignment: .trailing)

                        if ui.analysisShowCache {
                            Text(r.cacheHitRate.map { String(format: "%.1f%%", $0 * 100) } ?? "—")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                                .frame(width: 68, alignment: .trailing)
                        }

                        Text(r.cacheSavingsUSD > 0 ? PulseDateHelpers.formatCurrency(r.cacheSavingsUSD, currency: cur, rateFromUSD: rate) : "—")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.teal)
                            .frame(width: 78, alignment: .trailing)

                        if r.isPartial && r.costUSD == 0 {
                            Text("未定价")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(.orange)
                                .frame(width: 80, alignment: .trailing)
                        } else {
                            let prefix = r.isPartial ? "≥" : ""
                            Text(prefix + PulseDateHelpers.formatCurrency(r.costUSD, currency: cur, rateFromUSD: rate))
                                .font(.caption.monospacedDigit())
                                .frame(width: 80, alignment: .trailing)
                        }

                        Text("\(r.events)")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .frame(width: 58, alignment: .trailing)
                    }
                    .padding(.vertical, 6)
                    .padding(.horizontal, 6)
                    .background(isHovered ? Color.primary.opacity(0.05) : Color.clear, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .onHover { hovering in
                        if hovering {
                            ui.hoveredRowID = rowKey
                        } else if ui.hoveredRowID == rowKey {
                            ui.hoveredRowID = nil
                        }
                    }
                    Divider()
                }
            }
        }
    }

    private func colHeader(_ title: String, key: String, width: CGFloat?, alignment: Alignment) -> some View {
        let active = ui.analysisSortColumn == key
        return Button {
            if active {
                ui.analysisSortAsc.toggle()
            } else {
                ui.analysisSortColumn = key
                ui.analysisSortAsc = (key == "name")
            }
        } label: {
            HStack(spacing: 2) {
                if alignment == .trailing { Spacer(minLength: 0) }
                Text(title)
                if active {
                    Image(systemName: ui.analysisSortAsc ? "chevron.up" : "chevron.down")
                        .font(.system(size: 8, weight: .bold))
                }
                if alignment == .leading { Spacer(minLength: 0) }
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(active ? Color.primary : Color.secondary)
            .frame(maxWidth: width == nil ? .infinity : nil, alignment: alignment)
            .frame(width: width, alignment: alignment)
        }
        .buttonStyle(.plain)
    }

    private func sortedRows() -> [ComparisonRow] {
        let report = appState.activeReport
        let base: [ComparisonRow]
        switch ui.analysisGroupMode {
        case .company:
            base = report.companyShares().map { g in
                ComparisonRow(
                    id: "c:\(g.company.rawValue)",
                    name: g.company.displayName,
                    company: g.company,
                    provider: nil,
                    tokens: g.totalTokens,
                    output: g.outputTokens,
                    cacheHitRate: (g.freshInputTokens + g.cachedInputTokens + g.cacheWriteTokens) > 0 ? g.cacheHitRate : nil,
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
                let partial = list.contains { !$0.isPriced && $0.totalTokens > 0 }
                return ComparisonRow(
                    id: "t:\(pid.rawValue)",
                    name: pid.displayName,
                    company: nil,
                    provider: pid,
                    tokens: tok,
                    output: out,
                    cacheHitRate: inp > 0 ? Double(cached) / Double(inp) : nil,
                    cacheSavingsUSD: savings,
                    costUSD: usd,
                    isPartial: partial,
                    events: evs
                )
            }
        case .model:
            base = report.models.map { m in
                ComparisonRow(
                    id: "m:\(m.id)",
                    name: m.modelId,
                    company: nil,
                    provider: m.provider,
                    tokens: m.totalTokens,
                    output: m.outputTokens,
                    cacheHitRate: m.inputTokens > 0 ? Double(m.cachedInputTokens) / Double(m.inputTokens) : nil,
                    cacheSavingsUSD: m.cacheSavingsUSD,
                    costUSD: m.estimatedAPIEquivalentUSD,
                    isPartial: !m.isPriced && m.totalTokens > 0,
                    events: m.eventCount
                )
            }
        }

        let asc = ui.analysisSortAsc
        return base.sorted { a, b in
            switch ui.analysisSortColumn {
            case "name": return asc ? a.name < b.name : a.name > b.name
            case "output": return asc ? a.output < b.output : a.output > b.output
            case "cache": return asc ? (a.cacheHitRate ?? -1) < (b.cacheHitRate ?? -1) : (a.cacheHitRate ?? -1) > (b.cacheHitRate ?? -1)
            case "savings": return asc ? a.cacheSavingsUSD < b.cacheSavingsUSD : a.cacheSavingsUSD > b.cacheSavingsUSD
            case "cost": return asc ? a.costUSD < b.costUSD : a.costUSD > b.costUSD
            case "events": return asc ? a.events < b.events : a.events > b.events
            default: return asc ? a.tokens < b.tokens : a.tokens > b.tokens
            }
        }
    }

    private func copyCSV(_ rows: [ComparisonRow]) {
        var lines = ["名称,总Token,输出,缓存命中率,缓存节省USD,估算成本USD,调用数"]
        for r in rows {
            let safeName = r.name.replacingOccurrences(of: "\"", with: "\"\"")
            let cacheStr = r.cacheHitRate.map { String(format: "%.1f%%", $0 * 100) } ?? ""
            lines.append("\"\(safeName)\",\(r.tokens),\(r.output),\(cacheStr),\(String(format: "%.4f", r.cacheSavingsUSD)),\(String(format: "%.4f", r.costUSD)),\(r.events)")
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(lines.joined(separator: "\n"), forType: .string)
        ui.statusBanner = "已复制对比表 CSV（共 \(rows.count) 行）到剪贴板。"
    }
}

// MARK: - 4. Session Master-Detail Inspector Panel & Modal Sheet

struct SessionInspectorPanel: View {
    let session: SessionSummary
    let currency: CurrencyCode
    let exchangeRate: Double?
    let unitStyle: TokenUnitStyle
    var onCopyNotice: ((String) -> Void)? = nil
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let company = ModelCompany.resolve(modelId: session.primaryModel, fallbackProvider: session.provider)
        let splitTotal = max(Int64(1), session.freshInputTokens + session.cachedInputTokens + session.cacheWriteTokens + session.outputTokens + session.reasoningTokens)
        let hasSplit = (session.freshInputTokens + session.cachedInputTokens + session.cacheWriteTokens + session.outputTokens + session.reasoningTokens) > 0

        VStack(alignment: .leading, spacing: 14) {
            // Header
            HStack(alignment: .top, spacing: 10) {
                ProviderIconView(provider: session.provider, size: 22, colored: true)
                    .padding(.top, 2)
                VStack(alignment: .leading, spacing: 3) {
                    Text(session.projectDisplayName)
                        .font(.headline)
                        .lineLimit(2)
                    HStack(spacing: 5) {
                        Text(session.provider.displayName)
                        Text("·")
                        CompanyIconView(company: company, size: 11)
                        Text(company.displayName)
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
                Spacer(minLength: 4)
                if let path = session.projectPath, !path.isEmpty {
                    HStack(spacing: 4) {
                        Button {
                            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
                        } label: {
                            Image(systemName: "folder")
                        }
                        .help("在访达中显示项目目录")
                        Button {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(path, forType: .string)
                            onCopyNotice?("已拷贝项目路径")
                        } label: {
                            Image(systemName: "doc.on.doc")
                        }
                        .help("拷贝项目路径")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }

            if let path = session.projectPath, !path.isEmpty {
                Text(path)
                    .font(.system(size: 10.5).monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .truncationMode(.middle)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(.quaternary.opacity(0.32), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .textSelection(.enabled)
            }

            // 2×3 KPI Grid
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                kpiTile("总 Token", PulseDateHelpers.formatCompactTokens(session.totalTokens, unitStyle: unitStyle), .primary)
                kpiTile("API", session.costLabel(currency: currency, rate: exchangeRate), PulseTheme.costGreen)
                kpiTile("缓存命中率", hasSplit ? String(format: "%.1f%%", session.cacheHitRate * 100) : "—", PulseTheme.cacheTeal)
                kpiTile("缓存已节省", session.cacheSavingsUSD > 0 ? PulseDateHelpers.formatCurrency(session.cacheSavingsUSD, currency: currency, rateFromUSD: exchangeRate) : "—", PulseTheme.cacheTeal)
                kpiTile("调用 / 轮次", session.turnCount > 0 ? "\(session.eventCount) / \(session.turnCount)" : "\(session.eventCount)", .primary)
                kpiTile("活跃时段", activeSpanText, .secondary)
            }

            // 5-Way Token Composition Bar
            if hasSplit {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Token 构成")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    GeometryReader { geo in
                        HStack(spacing: 1.5) {
                            segment(geo.size.width, session.freshInputTokens, splitTotal, PulseTheme.sapphire)
                            segment(geo.size.width, session.cachedInputTokens, splitTotal, PulseTheme.oceanTeal)
                            segment(geo.size.width, session.cacheWriteTokens, splitTotal, PulseTheme.softViolet)
                            segment(geo.size.width, session.outputTokens, splitTotal, PulseTheme.warmAmber)
                            segment(geo.size.width, session.reasoningTokens, splitTotal, PulseTheme.coralRose)
                        }
                    }
                    .frame(height: 9)
                    .clipShape(Capsule())

                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 5) {
                        legendItem("新输入", session.freshInputTokens, splitTotal, PulseTheme.sapphire)
                        legendItem("缓存读", session.cachedInputTokens, splitTotal, PulseTheme.oceanTeal)
                        legendItem("缓存写", session.cacheWriteTokens, splitTotal, PulseTheme.softViolet)
                        legendItem("输出", session.outputTokens, splitTotal, PulseTheme.warmAmber)
                        if session.reasoningTokens > 0 {
                            legendItem("推理", session.reasoningTokens, splitTotal, PulseTheme.coralRose)
                        }
                    }
                }
            }

            // Models Used Breakdown
            if !session.modelsUsed.isEmpty {
                Divider()
                VStack(alignment: .leading, spacing: 7) {
                    Text("使用模型（\(session.modelsUsed.count)）")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    ForEach(session.modelsUsed) { ms in
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                Text(ms.modelId)
                                    .font(.caption2.monospaced().weight(.medium))
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Spacer(minLength: 4)
                                Text(PulseDateHelpers.formatCompactTokens(ms.tokens, unitStyle: unitStyle))
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.secondary)
                                Text(String(format: "%.1f%%", ms.share * 100))
                                    .font(.caption2.monospacedDigit().weight(.semibold))
                                    .frame(width: 42, alignment: .trailing)
                            }
                            GeometryReader { geo in
                                ZStack(alignment: .leading) {
                                    Capsule().fill(Color.primary.opacity(0.08))
                                    Capsule().fill(Color.accentColor.opacity(0.7))
                                        .frame(width: max(2, geo.size.width * CGFloat(min(1, max(0, ms.share)))))
                                }
                            }
                            .frame(height: 3)
                        }
                    }
                }
            }

            // Performance & Context Health
            if session.avgTTFTMs != nil || session.avgTokensPerSec != nil || session.compactionCount > 0 {
                Divider()
                VStack(alignment: .leading, spacing: 6) {
                    Text("性能与上下文")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    HStack(spacing: 12) {
                        if let ttft = session.avgTTFTMs {
                            Label(String(format: "TTFT %.0f ms", ttft), systemImage: "timer")
                        }
                        if let tps = session.avgTokensPerSec {
                            Label(String(format: "%.1f tok/s", tps), systemImage: "speedometer")
                        }
                        if session.compactionCount > 0 {
                            Label("压缩 \(session.compactionCount) 次", systemImage: "arrow.down.right.and.arrow.up.left")
                                .foregroundStyle(session.compactionCount >= 3 ? Color.orange : Color.secondary)
                        }
                    }
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                }
            }

            Divider()
            HStack(spacing: 6) {
                Text("ID：\(session.sessionId)")
                    .font(.system(size: 10).monospaced())
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                Spacer()
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(session.sessionId, forType: .string)
                    onCopyNotice?("已拷贝会话 ID")
                } label: {
                    Label("拷贝 ID", systemImage: "doc.on.doc")
                        .font(.caption2)
                }
                .buttonStyle(.borderless)
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .bentoCard(padding: 16)
    }

    private var activeSpanText: String {
        let sameMinute = abs(session.lastActive.timeIntervalSince(session.firstActive)) < 60
        if sameMinute {
            return PulseDateHelpers.formatLocalClock(session.lastActive)
        }
        let mins = Int(session.lastActive.timeIntervalSince(session.firstActive) / 60)
        if mins < 60 {
            return "\(mins) 分"
        }
        let hours = mins / 60
        if hours < 24 {
            return "\(hours)h \(mins % 60)m"
        }
        return "\(hours / 24) 天 \(hours % 24)h"
    }

    private func kpiTile(_ title: String, _ value: String, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.subheadline.weight(.semibold).monospacedDigit())
                .foregroundStyle(color)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(PulseTheme.insetSurface(for: colorScheme), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
    }

    private func segment(_ width: CGFloat, _ value: Int64, _ total: Int64, _ color: Color) -> some View {
        let frac = CGFloat(value) / CGFloat(total)
        return value > 0 ? AnyView(Rectangle().fill(color).frame(width: max(2, width * frac))) : AnyView(EmptyView())
    }

    private func legendItem(_ label: String, _ value: Int64, _ total: Int64, _ color: Color) -> some View {
        HStack(spacing: 4) {
            Circle().fill(color).frame(width: 6.5, height: 6.5)
            Text(label).foregroundStyle(.secondary)
            Spacer(minLength: 2)
            Text(PulseDateHelpers.formatCompactTokens(value, unitStyle: unitStyle))
                .monospacedDigit()
                .foregroundStyle(.primary)
            Text(String(format: "%.0f%%", Double(value) / Double(total) * 100))
                .monospacedDigit()
                .foregroundStyle(.tertiary)
                .frame(width: 30, alignment: .trailing)
        }
        .font(.system(size: 10.5))
    }
}

struct SessionDetailSheet: View {
    let session: SessionSummary
    let currency: CurrencyCode
    let exchangeRate: Double?
    let unitStyle: TokenUnitStyle
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("会话详情").font(.headline)
                Spacer()
                Button("完成") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            Divider()
            ScrollView(.vertical) {
                SessionInspectorPanel(
                    session: session,
                    currency: currency,
                    exchangeRate: exchangeRate,
                    unitStyle: unitStyle
                )
                .padding(16)
            }
        }
        .frame(width: 520, height: 560)
    }
}
