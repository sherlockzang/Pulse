import SwiftUI
import WidgetKit
#if canImport(PulseWidgetShared)
import PulseWidgetShared
#endif

struct PulseTopModelsWidget: Widget {
    let kind: String = "PulseTopModelsWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: PulseTimelineProvider()) { entry in
            PulseTopModelsWidgetView(entry: entry)
                .containerBackground(.fill.tertiary, for: .widget)
                .widgetURL(URL(string: entry.snapshot.topModelsPeriodLabel == L("近 30 天") ? "pulse://models-month" : "pulse://models"))
        }
        .configurationDisplayName(L("热门模型"))
        .description(L("展示近期消耗最高的 AI 模型排行与占比。"))
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}

struct PulseDailyModelsWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "PulseDailyModelsWidget", provider: PulseTimelineProvider()) { entry in
            PulseTopModelsWidgetView(entry: entry, today: true)
                .containerBackground(.fill.tertiary, for: .widget)
                .widgetURL(URL(string: "pulse://models-today"))
        }
        .configurationDisplayName(L("今日模型"))
        .description(L("按今日 Token 用量排序，点按可查看全部模型。"))
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}

private struct PulseTopModelsWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: PulseWidgetEntry
    var today = false

    private var limit: Int {
        switch family {
        case .systemSmall: 3
        case .systemMedium: 4
        default: 6
        }
    }

    var body: some View {
        let snap = entry.snapshot
        let ranking = today ? (snap.todayModels ?? []) : snap.topModels
        let models = Array(ranking.prefix(limit))

        if !entry.isCurrentDay && snap.updatedAt != .distantPast {
            PulseWidgetEmptyView(symbol: "calendar", message: L("新的一天，点按刷新"))
        } else if models.isEmpty {
            PulseWidgetEmptyView(symbol: "cpu", message: L("暂无模型用量记录"))
        } else {
            VStack(alignment: .leading, spacing: family == .systemLarge ? 12 : 7) {
                HStack(spacing: 4) {
                    Text(today ? L("今日模型") : L("热门模型"))
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary)
                    Text("· " + (today ? L("按用量") : Localization.text(snap.topModelsPeriodLabel)))
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.tertiary)
                    Spacer(minLength: 0)
                }

                ForEach(Array(models.enumerated()), id: \.element.id) { idx, model in
                    ModelShareBarRow(
                        index: idx,
                        model: model,
                        unitStyle: snap.tokenUnitStyle,
                        compact: family == .systemSmall
                    )
                }

                Spacer(minLength: 0)
                if family == .systemLarge {
                    Divider()
                    HStack {
                        Text(today ? L("今日用量") : L("\(Localization.text(snap.topModelsPeriodLabel))用量"))
                        Spacer()
                        let total = today ? snap.todayTotalTokens : (snap.topModelsPeriodLabel == PulseWidgetSnapshot.last30DaysLabel ? snap.last30dTokens : snap.last7dTokens)
                        Text(PulseWidgetFormat.tokens(total, unitStyle: snap.tokenUnitStyle)).monospacedDigit()
                    }.font(.caption.weight(.medium)).foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }
}

private struct ModelShareBarRow: View {
    let index: Int
    let model: PulseWidgetModelEntry
    let unitStyle: String
    let compact: Bool

    var body: some View {
        let share = max(0, min(100, model.sharePercent)) / 100.0
        let barColor = PulseWidgetTheme.modelColor(model, rank: index)

        VStack(alignment: .leading, spacing: compact ? 3 : 4) {
            HStack(spacing: 5) {
                Circle()
                    .fill(barColor)
                    .frame(width: 6, height: 6)
                Text(model.name)
                    .font(.system(size: compact ? 10 : 11, weight: .medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 4)
                if !compact {
                    Text(PulseWidgetFormat.tokens(model.tokens, unitStyle: unitStyle))
                        .font(.system(size: 11, weight: .semibold, design: .rounded))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                Text(PulseWidgetFormat.share(model.sharePercent))
                    .font(.system(size: compact ? 10 : 10, weight: .semibold, design: .rounded))
                    .foregroundStyle(compact ? .secondary : .tertiary)
                    .monospacedDigit()
                    .frame(width: compact ? 26 : 30, alignment: .trailing)
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(PulseWidgetTheme.trackFill)
                    Capsule()
                        .fill(barColor)
                        .frame(width: max(geo.size.width * share, share > 0 ? 4 : 0))
                        .widgetAccentable()
                }
            }
            .frame(height: compact ? 4 : 5)
        }
    }
}
