import SwiftUI
import WidgetKit
#if canImport(PulseWidgetShared)
import PulseWidgetShared
#endif

struct PulseQuotasWidget: Widget {
    let kind: String = "PulseQuotasWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: PulseTimelineProvider()) { entry in
            PulseQuotasWidgetView(entry: entry)
                .containerBackground(.fill.tertiary, for: .widget)
                .widgetURL(URL(string: "pulse://quotas"))
        }
        .configurationDisplayName(L("实时配额"))
        .description(L("实时监控各 AI 平台会话与周期额度进度及重置倒计时。"))
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}

struct PulseAntigravityQuotaWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "PulseAntigravityQuotaWidget", provider: PulseTimelineProvider()) { entry in
            PulseQuotasWidgetView(entry: entry, antigravityOnly: true)
                .containerBackground(.fill.tertiary, for: .widget)
                .widgetURL(URL(string: "pulse://quotas"))
        }
        .configurationDisplayName(L("Antigravity 额度"))
        .description(L("查看 Gemini 和 Claude / GPT 各自的 5 小时、周额度与重置时间。"))
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}

private extension PulseWidgetQuotaEntry {
    var compactTitle: String {
        if providerId == "antigravity" {
            if id.contains(":3p:") { return "AG · Claude / GPT" }
            if id.contains(":argon:") { return "AG · Argon" }
            return "AG · " + Localization.display(poolName)
        }
        if providerId == "codex", poolName.lowercased().contains("spark") { return "Codex Spark" }
        return providerName
    }
    /// Past its reset the value describes a window that no longer exists. Without a time it cannot be shown honestly.
    func expired(at now: Date) -> Bool {
        (resetsAt.map { $0 <= now } ?? false) || (isStale && capturedAt == nil)
    }
    /// Still the latest known value, but too old to pass for a live one.
    func age(at now: Date) -> String? {
        guard let capturedAt, isStale || now.timeIntervalSince(capturedAt) >= 1800 else { return nil }
        return PulseWidgetFormat.age(capturedAt, now: now)
    }
    func label(remaining: Bool) -> String {
        let value = min(100, max(0, remaining ? remainingPercent : usedPercent))
        if value > 0 && value < 0.1 { return "<0.1%" }
        if value > 99.9 && value < 100 { return ">99.9%" }
        if value > 0 && value < 10 { return String(format: "%.1f%%", value) }
        return "\(Int(value.rounded()))%"
    }
}

private struct PulseQuotasWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: PulseWidgetEntry
    var antigravityOnly = false

    var body: some View {
        let quotas = entry.snapshot.quotas.filter { $0.providerId != "deepseek" && (!antigravityOnly || $0.providerId == "antigravity") }
        let stale = entry.date.timeIntervalSince(entry.snapshot.updatedAt) >= 1800 && quotas.allSatisfy { $0.capturedAt == nil || $0.expired(at: entry.date) }
        if quotas.isEmpty {
            PulseWidgetEmptyView(symbol: "gauge.with.dots.needle.33percent", message: antigravityOnly ? L("点按连接 Antigravity") : L("点按获取最新额度"))
        } else if stale {
            PulseWidgetEmptyView(symbol: "clock.arrow.circlepath", message: L("额度待刷新，点按同步"))
        } else if family == .systemSmall {
            QuotasSmallView(
                quotas: quotas.filter { $0.providerId == quotas.first?.providerId && $0.poolName == quotas.first?.poolName },
                showRemaining: entry.snapshot.showRemainingMode,
                now: entry.date
            )
        } else {
            let maxRows = family == .systemMedium ? 4 : 8
            let gap: CGFloat = family == .systemMedium ? 10 : (quotas.count > 6 ? 9 : 16)
            VStack(spacing: 0) {
                if family == .systemLarge {
                    HStack {
                        Text(antigravityOnly ? L("Antigravity 额度") : L("实时配额")).font(.headline)
                        Spacer()
                        Text(entry.snapshot.updatedAt, style: .time).font(.caption).foregroundStyle(.secondary)
                    }.padding(.bottom, 10)
                    if quotas.count <= 6, let limiting = quotas.filter({ !$0.expired(at: entry.date) && $0.age(at: entry.date) == nil }).min(by: { $0.remainingPercent < $1.remainingPercent }) {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(limiting.label(remaining: true)).font(.system(size: 27, weight: .bold, design: .rounded))
                                .foregroundStyle(PulseWidgetTheme.quotaStatusColor(remainingPercent: limiting.remainingPercent, isAtRisk: limiting.isAtRisk, isStale: false))
                            Text(limiting.compactTitle + " · " + L("\(Localization.display(limiting.windowLabel)) 剩余最低"))
                                .font(.caption).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.7)
                            Spacer(minLength: 0)
                        }.padding(.bottom, 5)
                    }
                }
                Spacer(minLength: 0)
                VStack(alignment: .leading, spacing: gap) {
                    ForEach(Array(quotas.prefix(maxRows))) { q in
                        QuotaBarRow(
                            quota: q,
                            showRemaining: entry.snapshot.showRemainingMode,
                            now: entry.date
                        )
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

private struct QuotasSmallView: View {
    let quotas: [PulseWidgetQuotaEntry]
    let showRemaining: Bool
    let now: Date

    var body: some View {
        if let primary = quotas.first {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 5) {
                    Circle().fill(PulseWidgetTheme.providerColor(primary.providerId)).frame(width: 7, height: 7)
                    Text(primary.compactTitle).lineLimit(1).minimumScaleFactor(0.75)
                    Spacer(minLength: 2)
                    Text(showRemaining ? L("剩余") : L("已用")).foregroundStyle(.secondary)
                }
                .font(.system(size: 11, weight: .semibold))
                ForEach(Array(quotas.prefix(2))) { q in
                    let expired = q.expired(at: now)
                    let age = q.age(at: now)
                    let color = PulseWidgetTheme.quotaStatusColor(
                        remainingPercent: q.remainingPercent, isAtRisk: q.isAtRisk, isStale: expired || age != nil
                    )
                    let fraction = (showRemaining ? q.remainingPercent : q.usedPercent) / 100
                    Spacer(minLength: 3)
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text(Localization.display(q.windowLabel)).font(.system(size: 10, weight: .medium)).foregroundStyle(.secondary)
                        Spacer(minLength: 2)
                        Text(expired ? L("待刷新") : q.label(remaining: showRemaining))
                            .font(.system(size: expired ? 12 : 18, weight: .bold, design: .rounded))
                            .foregroundStyle(expired || age != nil || q.remainingPercent <= 40 ? color : .primary)
                            .monospacedDigit().widgetAccentable()
                    }.lineLimit(1).minimumScaleFactor(0.7)
                    QuotaProgressCapsule(fraction: expired ? 0 : min(1, max(0, fraction)), color: color, height: 4)
                        .padding(.vertical, 3)
                    Text(expired ? L("点按同步") : age.map { L("\($0)的记录") } ?? PulseWidgetFormat.resetCountdown(q.resetsAt, from: now).map { L("\($0) 后重置") } ?? L("暂无重置时间"))
                        .font(.system(size: 9, weight: .medium, design: .rounded))
                        .foregroundStyle(.secondary).monospacedDigit().lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        }
    }
}

private struct QuotaBarRow: View {
    let quota: PulseWidgetQuotaEntry
    let showRemaining: Bool
    let now: Date

    var body: some View {
        let expired = quota.expired(at: now)
        let age = quota.age(at: now)
        let displayPercent = showRemaining ? quota.remainingPercent : quota.usedPercent
        let barFraction = max(0, min(1, displayPercent / 100.0))
        let barColor = PulseWidgetTheme.quotaStatusColor(
            remainingPercent: quota.remainingPercent,
            isAtRisk: quota.isAtRisk,
            isStale: expired || age != nil
        )
        let isUrgent = quota.remainingPercent <= 15 || quota.isAtRisk || age != nil
        let reset = expired ? nil : age ?? PulseWidgetFormat.resetCountdown(quota.resetsAt, from: now)

        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Circle()
                    .fill(PulseWidgetTheme.providerColor(quota.providerId))
                    .frame(width: 6, height: 6)
                Text("\(quota.compactTitle) · \(Localization.display(quota.windowLabel))")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(isUrgent && age == nil ? barColor : .primary)
                    .lineLimit(1)
                if quota.isAtRisk && !expired {
                    Image(systemName: "bolt.fill")
                        .font(.system(size: 9))
                        .foregroundStyle(PulseWidgetTheme.coralRose)
                }
                Spacer(minLength: 6)
                if let reset {
                    Text(reset)
                        .font(.system(size: 10, design: .rounded))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                Text(expired ? L("待刷新") : showRemaining ? L("余 \(quota.label(remaining: true))") : L("用 \(quota.label(remaining: false))"))
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .foregroundStyle(isUrgent ? barColor : .primary)
                    .monospacedDigit()
            }
            QuotaProgressCapsule(fraction: expired ? 0 : barFraction, color: barColor, height: 5)
        }
    }
}

private struct QuotaProgressCapsule: View {
    let fraction: Double
    let color: Color
    let height: CGFloat

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(PulseWidgetTheme.trackFill)
                Capsule()
                    .fill(color)
                    .frame(width: max(geo.size.width * fraction, fraction > 0 ? height : 0))
                    .widgetAccentable()
            }
        }
        .frame(height: height)
    }
}
