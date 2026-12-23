import SwiftUI
import WidgetKit
#if canImport(PulseWidgetShared)
import PulseWidgetShared
#endif

struct PulseHeatmapWidget: Widget {
    let kind: String = "PulseHeatmapWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: PulseTimelineProvider()) { entry in
            PulseHeatmapWidgetView(entry: entry)
                .containerBackground(.fill.tertiary, for: .widget)
                .widgetURL(URL(string: "pulse://activity"))
        }
        .configurationDisplayName(L("活跃热力图"))
        .description(L("以日历热力图呈现近期每日 AI 使用强度与连续活跃天数。"))
        .supportedFamilies([.systemMedium, .systemLarge])
    }
}

private struct PulseHeatmapWidgetView: View {
    @Environment(\.widgetFamily) private var family
    @Environment(\.colorScheme) private var colorScheme
    let entry: PulseWidgetEntry

    private var weekCount: Int {
        family == .systemMedium ? 24 : 28
    }

    var body: some View {
        let snap = entry.snapshot
        let heatmap = snap.heatmap

        if !entry.isCurrentDay {
            PulseWidgetEmptyView(symbol: "calendar", message: L("点按更新活跃日历"))
        } else if heatmap.weeks.isEmpty {
            PulseWidgetEmptyView(symbol: "square.grid.3x3", message: L("暂无活跃记录"))
        } else {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .center, spacing: 8) {
                    Text(L("活跃热力图"))
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    if heatmap.streakDays > 0 {
                        Text(L("连续 \(heatmap.streakDays) 天"))
                            .font(.system(size: 10, weight: .semibold, design: .rounded))
                            .foregroundStyle(PulseWidgetTheme.emerald)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2.5)
                            .background(PulseWidgetTheme.emerald.opacity(0.14), in: Capsule())
                            .widgetAccentable()
                    }
                }

                if family == .systemLarge {
                    HStack(alignment: .firstTextBaseline) {
                        Text(PulseWidgetFormat.tokens(snap.last30dTokens, unitStyle: snap.tokenUnitStyle))
                            .font(.system(size: 28, weight: .bold, design: .rounded)).monospacedDigit()
                            .widgetAccentable().lineLimit(1).minimumScaleFactor(0.55)
                        Text(L("近 30 天")).font(.caption).foregroundStyle(.secondary)
                        Spacer()
                    }
                    PulseMiniBarChartView(values: snap.dailyTrend.suffix(14).map { Double($0.tokens) },
                                          color: PulseWidgetTheme.emerald).frame(height: 76)
                    HStack {
                        Text(L("近 14 天用量"))
                        Spacer()
                        Text(L("今日 \(PulseWidgetFormat.tokens(snap.todayTotalTokens, unitStyle: snap.tokenUnitStyle))"))
                    }.font(.caption2).foregroundStyle(.secondary)
                    Divider()
                }
                PulseHeatmapGridView(weeks: heatmap.weeks, maxWeeks: weekCount)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                HStack(alignment: .center, spacing: 6) {
                    Text(PulseWidgetFormat.tokens(snap.allTimeTokens > 0 ? snap.allTimeTokens : snap.last30dTokens, unitStyle: snap.tokenUnitStyle))
                        .font(.system(size: 13, weight: .bold, design: .rounded))
                        .foregroundStyle(.primary)
                        .monospacedDigit()
                    Text(L("总计 · \(heatmap.activeDays) 活跃天"))
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 4)
                    HStack(spacing: 2.5) {
                        Text(L("少"))
                            .font(.system(size: 9))
                            .foregroundStyle(.tertiary)
                        ForEach(0..<5, id: \.self) { level in
                            RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                                .fill(PulseWidgetTheme.heatmapColor(level: level, scheme: colorScheme))
                                .frame(width: 7, height: 7)
                        }
                        Text(L("多"))
                            .font(.system(size: 9))
                            .foregroundStyle(.tertiary)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        }
    }
}
