import SwiftUI
import WidgetKit
#if canImport(PulseWidgetShared)
import PulseWidgetShared
#endif

struct PulseSummaryWidget: Widget {
    let kind: String = "PulseSummaryWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: PulseTimelineProvider()) { entry in
            PulseSummaryWidgetView(entry: entry)
                .containerBackground(.fill.tertiary, for: .widget)
                .widgetURL(URL(string: "pulse://today"))
        }
        .configurationDisplayName(L("今日用量"))
        .description(L("查看今日、近 7 天与近 30 天 AI Token 消耗与估值趋势。"))
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}

private struct PulseSummaryWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: PulseWidgetEntry

    var body: some View {
        if !entry.isCurrentDay {
            PulseWidgetEmptyView(symbol: "calendar", message: L("点按同步今日用量"))
        } else {
            switch family {
            case .systemSmall:
                PulseSummarySmallView(snap: entry.snapshot)
            case .systemMedium:
                PulseSummaryMediumView(snap: entry.snapshot)
            case .systemLarge:
                PulseSummaryLargeView(snap: entry.snapshot)
            default:
                PulseSummaryMediumView(snap: entry.snapshot)
            }
        }
    }
}

// MARK: - Small (2x2): Ultra-clean hero number + delta vs yesterday

private struct PulseSummarySmallView: View {
    let snap: PulseWidgetSnapshot

    var body: some View {
        let hasData = snap.todayTotalTokens > 0

        VStack(alignment: .leading, spacing: 0) {
            Text(L("今日用量"))
                .font(.system(size: 10, weight: .semibold))
                .tracking(0.5)
                .foregroundStyle(.secondary)

            Spacer(minLength: 4)

            Text(hasData ? PulseWidgetFormat.tokens(snap.todayTotalTokens, unitStyle: snap.tokenUnitStyle) : "—")
                .font(.system(size: 36, weight: .bold, design: .rounded))
                .foregroundStyle(.primary)
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                .widgetAccentable()

            HStack(spacing: 5) {
                Text(PulseWidgetFormat.delta(snap.todayDeltaPercent))
                    .font(.system(size: 12, weight: .semibold, design: .rounded))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                if hasData && snap.todayEstimatedAPIEquivalentUSD > 0 {
                    Text(todayPrice(snap))
                        .font(.system(size: 11, weight: .medium, design: .rounded))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }
            .padding(.top, 2)

            Spacer(minLength: 4)

            Text(L("较昨日同一时刻"))
                .font(.system(size: 10))
                .foregroundStyle(.tertiary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }
}

// MARK: - Medium (4x2): Today + 7d hero blocks + 14-day sparkline

private struct PulseSummaryMediumView: View {
    let snap: PulseWidgetSnapshot

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 14) {
                SummaryHeroBlock(
                    label: L("今日"),
                    value: snap.todayTotalTokens > 0
                        ? PulseWidgetFormat.tokens(snap.todayTotalTokens, unitStyle: snap.tokenUnitStyle)
                        : "—",
                    subText: todaySubLine(snap),
                    fontSize: 28
                )
                .frame(maxWidth: .infinity, alignment: .leading)

                SummaryHeroBlock(
                    label: L("近 7 天"),
                    value: snap.last7dTokens > 0
                        ? PulseWidgetFormat.tokens(snap.last7dTokens, unitStyle: snap.tokenUnitStyle)
                        : "—",
                    subText: Text(estimate(snap.last7dEstimatedUSD, unpriced: snap.last7dHasUnpricedUsage ?? false, snap))
                        .foregroundStyle(.secondary),
                    fontSize: 28
                )
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            Spacer(minLength: 8)

            PulseSparklineView(
                values: snap.dailyTrend.suffix(14).map { Double($0.tokens) },
                color: PulseWidgetTheme.sapphire
            )
            .frame(height: snap.todayProviders.isEmpty ? 36 : 24)
            if !snap.todayProviders.isEmpty {
                HStack(spacing: 9) {
                    ForEach(Array(snap.todayProviders.prefix(3))) { provider in
                        HStack(spacing: 4) {
                            Circle().fill(PulseWidgetTheme.providerColor(provider.id)).frame(width: 6, height: 6)
                            Text(provider.name + " " + PulseWidgetFormat.share(provider.sharePercent))
                                .font(.system(size: 10, weight: .medium)).monospacedDigit()
                                .lineLimit(1).minimumScaleFactor(0.7)
                        }
                    }
                }
                .foregroundStyle(.secondary)
                .padding(.top, 7)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }
}

// MARK: - Large (4x4): Today + 7d + 30d + bar chart + top 3 models

private struct PulseSummaryLargeView: View {
    let snap: PulseWidgetSnapshot

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 10) {
                SummaryHeroBlock(
                    label: L("今日"),
                    value: snap.todayTotalTokens > 0
                        ? PulseWidgetFormat.tokens(snap.todayTotalTokens, unitStyle: snap.tokenUnitStyle)
                        : "—",
                    subText: todaySubLine(snap),
                    fontSize: 23
                )
                .frame(maxWidth: .infinity, alignment: .leading)

                SummaryHeroBlock(
                    label: L("近 7 天"),
                    value: snap.last7dTokens > 0
                        ? PulseWidgetFormat.tokens(snap.last7dTokens, unitStyle: snap.tokenUnitStyle)
                        : "—",
                    subText: Text(estimate(snap.last7dEstimatedUSD, unpriced: snap.last7dHasUnpricedUsage ?? false, snap))
                        .foregroundStyle(.secondary),
                    fontSize: 23
                )
                .frame(maxWidth: .infinity, alignment: .leading)

                SummaryHeroBlock(
                    label: L("近 30 天"),
                    value: snap.last30dTokens > 0
                        ? PulseWidgetFormat.tokens(snap.last30dTokens, unitStyle: snap.tokenUnitStyle)
                        : "—",
                    subText: Text(estimate(snap.last30dEstimatedUSD, unpriced: snap.last30dHasUnpricedUsage ?? false, snap))
                        .foregroundStyle(.secondary),
                    fontSize: 23
                )
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            PulseMiniBarChartView(
                values: snap.dailyTrend.suffix(14).map { Double($0.tokens) },
                color: PulseWidgetTheme.sapphire
            )
            .frame(maxWidth: .infinity, minHeight: 72, maxHeight: .infinity)

            if !snap.topModels.isEmpty {
                Divider()
                    .opacity(0.45)

                VStack(spacing: 7) {
                    ForEach(Array(snap.topModels.prefix(3).enumerated()), id: \.element.id) { idx, model in
                        HStack(spacing: 8) {
                            Circle()
                                .fill(PulseWidgetTheme.modelColor(model, rank: idx))
                                .frame(width: 6, height: 6)
                            Text(model.name)
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Spacer(minLength: 6)
                            Text(PulseWidgetFormat.tokens(model.tokens, unitStyle: snap.tokenUnitStyle))
                                .font(.system(size: 11, weight: .semibold, design: .rounded))
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                            Text(PulseWidgetFormat.share(model.sharePercent))
                                .font(.system(size: 10, weight: .medium, design: .rounded))
                                .foregroundStyle(.tertiary)
                                .monospacedDigit()
                                .frame(width: 30, alignment: .trailing)
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

private struct SummaryHeroBlock: View {
    let label: String
    let value: String
    let subText: Text
    let fontSize: CGFloat

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.secondary)
            Text(value)
                .font(.system(size: fontSize, weight: .bold, design: .rounded))
                .foregroundStyle(.primary)
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.55)
                .widgetAccentable()
            subText
                .font(.system(size: 11, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.72)
        }
    }
}

private func todayPrice(_ snap: PulseWidgetSnapshot) -> String {
    estimate(snap.todayEstimatedAPIEquivalentUSD, unpriced: snap.todayHasUnpricedUsage, snap)
}

/// An estimate, marked as a lower bound when some models have no price.
private func estimate(_ usd: Double, unpriced: Bool, _ snap: PulseWidgetSnapshot) -> String {
    if unpriced && usd == 0 { return L("未定价") }
    return (unpriced ? "≥" : "") + PulseWidgetFormat.cost(usd, symbol: snap.currencySymbol, rate: snap.currencyRate)
}

private func todaySubLine(_ snap: PulseWidgetSnapshot) -> Text {
    let price = Text(todayPrice(snap)).foregroundStyle(.secondary)
    let change = Text(PulseWidgetFormat.delta(snap.todayDeltaPercent))
        .foregroundStyle(.secondary)
    return Text("\(price)  \(change)")
}
