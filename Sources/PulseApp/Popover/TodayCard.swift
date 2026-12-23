import PulseCore
import SwiftUI

/// Today at a glance: the total, when it was used and by which models.
struct TodayCard: View {
    let appState: PulseAppState

    var body: some View {
        let today = appState.todaySummary
        let unit = appState.preferences.tokenUnitStyle
        let currency = appState.preferences.currency
        GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(PulseDateHelpers.formatCompactTokens(today.totalTokens, unitStyle: unit))
                        .font(.title2.weight(.bold)).fontDesign(.rounded)
                        .help(L("\(today.totalTokens.formatted()) Token"))
                    Text(L("Token")).font(.caption).foregroundStyle(.secondary)
                    Spacer(minLength: 6)
                    Text(L("API 估算")).font(.caption).foregroundStyle(.secondary)
                    Text(today.estimateText(currency: currency, rate: appState.exchangeRates[currency]))
                        .font(.title3.weight(.semibold)).foregroundStyle(PulseTheme.costGreen)
                }
                .lineLimit(1)
                hours(today)
                let models = today.topModels.prefix(3)
                if models.count > 1 {
                    let slots = appState.seriesSlots.assign(models.map(\.modelId))
                    VStack(spacing: 5) {
                        ForEach(models) { model in
                            HStack(spacing: 6) {
                                RoundedRectangle(cornerRadius: 2).fill(PulseTheme.seriesColor(slots[model.modelId])).frame(width: 8, height: 8)
                                Text(TrendColumns.name(model.modelId)).lineLimit(1).truncationMode(.middle)
                                Spacer(minLength: 6)
                                Text(PulseDateHelpers.formatCompactTokens(model.totalTokens, unitStyle: unit))
                                Text(model.share < 0.005 ? "<1%" : model.share.formatted(.percent.precision(.fractionLength(0)))).foregroundStyle(.secondary).frame(width: 36, alignment: .trailing)
                            }
                        }
                    }
                    .font(.caption)
                }
            }
            .monospacedDigit()
            .padding(.horizontal, 10).padding(.vertical, 8)
        }
    }

    private func hours(_ today: TodayMenuSummary) -> some View {
        let high = max(1, today.hourly.max() ?? 1)
        let now = Calendar.current.component(.hour, from: Date())
        return VStack(spacing: 3) {
            HStack(alignment: .bottom, spacing: 2) {
                ForEach(0..<24, id: \.self) { hour in
                    let tokens = today.hourly.indices.contains(hour) ? today.hourly[hour] : 0
                    RoundedRectangle(cornerRadius: 2)
                        .fill(tokens > 0 ? AnyShapeStyle(PulseTheme.seriesColor(0)) : AnyShapeStyle(hour > now ? .quinary : .quaternary))
                        .frame(height: tokens > 0 ? max(3, 34 * CGFloat(Double(tokens) / Double(high))) : 2)
                        .frame(maxWidth: .infinity, minHeight: 34, alignment: .bottom)
                        .contentShape(Rectangle())
                        .help(String(format: "%02d:00 – %02d:00 · ", hour, hour + 1)
                              + (tokens > 0 ? L("\(PulseDateHelpers.formatCompactTokens(tokens, unitStyle: appState.preferences.tokenUnitStyle)) Token") : L("无记录")))
                }
            }
            HStack(spacing: 0) {
                ForEach(["00:00", "06:00", "12:00", "18:00"], id: \.self) { Text($0).frame(maxWidth: .infinity, alignment: .leading) }
            }
            .font(.caption2).foregroundStyle(.tertiary)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L("今日每小时用量"))
    }
}

/// How long ago a reading was taken. Ticks once a minute, so an open panel costs next to nothing.
struct QuotaAge: View {
    let state: ProviderQuotaState

    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { clock in
            if let date = state.windows.map(\.capturedAt).max() ?? state.health.lastSuccessAt {
                let pending = state.requiresConfirmation(at: clock.date)
                HStack(spacing: 3) {
                    if pending { Image(systemName: "clock.arrow.circlepath") }
                    Text(pending ? L("\(PulseDateHelpers.age(of: date, now: clock.date))的记录") : L("\(PulseDateHelpers.age(of: date, now: clock.date))更新"))
                }
                .font(.caption).monospacedDigit()
                .foregroundStyle(pending ? AnyShapeStyle(PulseTheme.warmAmber) : AnyShapeStyle(.secondary))
                .lineLimit(1).fixedSize()
                .help(pending ? L("额度记录于 \(Localization.stamp(date))，等待刷新确认") : L("额度记录于 \(Localization.stamp(date))"))
            }
        }
    }
}

/// A small label that says what kind of figure a card shows.
struct QuotaKindTag: View {
    let text: String
    let explanation: String

    init?(_ state: ProviderQuotaState) {
        if state.provider == .customCredits, !state.windows.isEmpty {
            (text, explanation) = (L("手动预算"), L("用量来自网关，日、周、月上限由你在设置中填写"))
        } else if state.windows.contains(where: { $0.usedPercent != nil }) {
            (text, explanation) = (L("官方额度"), L("由服务商给出的订阅额度，不是本地推算"))
        } else if state.windows.contains(where: { $0.creditsRemaining != nil }) {
            (text, explanation) = (L("账户余额"), L("由服务商给出的账户实际余额"))
        } else { return nil }
    }

    var body: some View {
        Text(text).font(.caption2.weight(.medium)).foregroundStyle(.secondary)
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(PulseTheme.insetSurface, in: Capsule())
            .fixedSize()
            .help(explanation)
    }
}
