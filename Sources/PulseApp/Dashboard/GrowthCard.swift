import PulseCore
import SwiftUI

/// Where the change since the period before came from.
struct GrowthCard: View {
    let appState: PulseAppState
    let ui: DashboardUIState
    /// Leaves out models and projects when there is only half a row.
    var isCompact = false

    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .firstTextBaseline) {
                    Text(L("用量变化原因")).font(.headline)
                    Spacer()
                    if let previous = appState.previousPeriod {
                        Text("\(previous.name) · \(intervalLabel(previous.range.start, previous.range.end))")
                            .font(.caption).monospacedDigit().foregroundStyle(.secondary)
                            .lineLimit(1).minimumScaleFactor(0.8)
                    }
                }
                if let growth = appState.growth, !growth.effects.isEmpty {
                    content(growth)
                } else {
                    Text(missing).font(.callout).foregroundStyle(.secondary).padding(.vertical, 6)
                }
            }
            .padding(6)
            .frame(minWidth: 0, maxWidth: .infinity, maxHeight: isCompact ? .infinity : nil, alignment: .topLeading)
        }
    }

    private var missing: String {
        if appState.activeReport.eventCount == 0 { return L("所选时段没有用量记录。") }
        if appState.selectedRangePreset == .all || appState.selectedBucketId != nil { return L("请选择有起止日期的时段，才能与之前比较。") }
        return appState.growth == nil ? L("更早一段时间没有完整的记录，无法比较。") : L("上一段时间没有用量，无法拆分原因。")
    }

    @ViewBuilder private func content(_ growth: GrowthAnalysis) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(headline(growth)).font(.title3.weight(.semibold)).monospacedDigit()
            if let cost = growth.cost { Text(costLine(cost)).font(.callout).foregroundStyle(.secondary).monospacedDigit() }
        }

        let widest = Double(growth.effects.map { abs($0.tokens) }.max() ?? 1)
        Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 8) {
            ForEach(growth.effects) { effect in
                GridRow {
                    Text(effect.factor.title)
                    Text("\(value(effect.before, effect.factor)) → \(value(effect.after, effect.factor))").foregroundStyle(.secondary)
                    DivergingBar(fraction: widest > 0 ? Double(effect.tokens) / widest : 0)
                        .frame(minWidth: 60, maxWidth: .infinity).frame(height: 10)
                    Text(signed(effect.tokens)).fontWeight(.medium).gridColumnAlignment(.trailing)
                }
            }
        }
        .font(.callout).monospacedDigit().lineLimit(1)
        .accessibilityElement(children: .combine)

        if !isCompact {
            Divider()
            HStack(alignment: .top, spacing: 28) {
                shifts(L("模型"), growth.models) { TrendColumns.name($0) }
                shifts(L("项目"), growth.projects) { $0 }
            }
        }
        if isCompact { Spacer(minLength: 0) }
        Text(L("三项相加等于总变化，全部由本地记录算出。"))
            .font(.caption).foregroundStyle(.secondary)
    }

    private func shifts(_ title: String, _ list: [GrowthAnalysis.Shift], name: @escaping (String) -> String) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            ForEach(list.prefix(4)) { item in
                HStack(spacing: 8) {
                    Text(name(item.name)).lineLimit(1).truncationMode(.middle).help(item.fullName)
                    if item.isNew { tag(L("新增")) }
                    if item.isGone { tag(L("未再使用")) }
                    Spacer(minLength: 8)
                    Text(signed(item.change)).fontWeight(.medium)
                }
                .help("\(amount(item.before.tokens)) → \(amount(item.after.tokens))")
            }
            if list.isEmpty { Text(L("没有变化")).foregroundStyle(.secondary) }
        }
        .font(.callout).monospacedDigit()
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    private func tag(_ text: String) -> some View {
        Text(text).font(.caption2).foregroundStyle(.secondary)
            .padding(.horizontal, 5).padding(.vertical, 1).background(PulseTheme.insetSurface, in: Capsule())
    }

    private func headline(_ growth: GrowthAnalysis) -> String {
        let ratio = growth.ratio ?? 0
        let size = ratio > 9.99 ? L("约 \(Int((ratio + 1).rounded())) 倍") : (ratio >= 0 ? "+" : "−") + abs(ratio).formatted(.percent.precision(.fractionLength(0)))
        guard let main = growth.mainEffect, abs(ratio) >= 0.01 else { return L("用量与之前基本相同（\(signed(growth.change))）") }
        let start = growth.change >= 0 ? L("用量增加 \(amount(growth.change))（\(size)）") : L("用量减少 \(amount(-growth.change))（\(size)）")
        let reason = switch (main.factor, growth.change >= 0) {
        case (.sessions, true): L("主要因为会话更多")
        case (.sessions, false): L("主要因为会话更少")
        case (.callsPerSession, true): L("主要因为每个会话调用更多次")
        case (.callsPerSession, false): L("主要因为每个会话调用更少")
        case (.tokensPerCall, true): L("主要因为单次调用更大")
        case (.tokensPerCall, false): L("主要因为单次调用更小")
        }
        return L("\(start)，\(reason)")
    }

    private func costLine(_ cost: (change: Double, volume: Double, rate: Double, leavesOut: Bool)) -> String {
        let text = L("估算费用 \(money(cost.change))：用量变化 \(money(cost.volume))，每 Token 平均价格变化 \(money(cost.rate))")
        return cost.leavesOut ? text + L("（只计有价格的用量）") : text
    }

    private func money(_ usd: Double) -> String {
        let currency = appState.preferences.currency
        return (usd >= 0 ? "+" : "−") + PulseDateHelpers.formatCurrency(abs(usd), currency: currency, rateFromUSD: appState.exchangeRates[currency])
    }
    private func amount(_ tokens: Int64) -> String { PulseDateHelpers.formatCompactTokens(tokens, unitStyle: appState.preferences.tokenUnitStyle) }
    private func signed(_ tokens: Int64) -> String { tokens == 0 ? "0" : (tokens > 0 ? "+" : "−") + amount(abs(tokens)) }
    private func value(_ number: Double, _ factor: GrowthAnalysis.Factor) -> String {
        switch factor {
        case .sessions: Int(number).formatted()
        case .callsPerSession: number.formatted(.number.precision(.fractionLength(number < 10 ? 1 : 0)))
        case .tokensPerCall: amount(Int64(number))
        }
    }
}

/// Grows to the right for more and to the left for less.
private struct DivergingBar: View {
    let fraction: Double
    var body: some View {
        GeometryReader { geo in
            let half = geo.size.width / 2, width = max(fraction == 0 ? 0 : 2, half * min(1, abs(fraction)))
            ZStack(alignment: .leading) {
                Rectangle().fill(.separator).frame(width: 1).offset(x: half)
                RoundedRectangle(cornerRadius: 2)
                    .fill(fraction >= 0 ? PulseTheme.seriesColor(1) : PulseTheme.seriesColor(0))
                    .frame(width: width)
                    .offset(x: fraction >= 0 ? half + 1 : half - width)
            }
        }
        .accessibilityHidden(true)
    }
}
