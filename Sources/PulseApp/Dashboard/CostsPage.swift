import AppKit
import PulseCore
import PulseMacServices
import SwiftUI

/// Estimated cost against subscriptions.
extension DashboardView {
    // MARK: - Page 5: 成本与订阅

    var costsPage: some View {
        let cur = appState.preferences.currency
        let rate = appState.exchangeRates[cur]
        let cost = appState.activeReport.cost

        return VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                costKPICard(L("API 估算"), cost.estimateLabel(currency: cur, rate: rate, includeAPI: false), L("按模型单价估算，不是账单"), "function", PulseTheme.costGreen)
                costKPICard(L("缓存估省"), PulseDateHelpers.formatCurrency(cost.cacheSavingsUSD, currency: cur, rateFromUSD: rate), String(format: L("按单价估算 · 命中率 %.1f%%"), appState.activeReport.cacheHitRate * 100), "bolt.circle", PulseTheme.cacheTeal)
                costKPICard(L("固定订阅月费"), PulseDateHelpers.formatCurrency(cost.fixedSubscriptionMonthlyUSD, currency: cur, rateFromUSD: rate), L("设置中已启用的订阅合计"), "calendar", PulseTheme.sapphire)
                costKPICard(L("API 账单"), cost.actualAPIBillUSD > 0 ? PulseDateHelpers.formatCurrency(cost.actualAPIBillUSD, currency: cur, rateFromUSD: rate) : "—", cost.actualAPIBillUSD > 0 ? L("服务商返回的实际扣费") : L("没有实际扣费记录"), "doc.text", .primary)
            }

            GroupBox {
                CostAnalysisContent(appState: appState, ui: ui, showHeaderSummary: false)
                    .padding(6)
            }

            CostSimulator(appState: appState, ui: ui, state: ui.simulation).id("pulse-simulator")

            if !appState.activeReport.subscriptionROIs.isEmpty {
                GroupBox {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(L("当前账期 · 已定价用量与月费对比"))
                            .font(.headline)
                        ForEach(appState.activeReport.subscriptionROIs) { roi in
                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    ProviderIconView(provider: roi.provider, size: 15, colored: true)
                                    Text("\(roi.provider.displayName) · \(roi.planName)").font(.subheadline.weight(.semibold))
                                    Spacer()
                                    Text(String(format: L("%.1f× 月费"), roi.roiMultiplier))
                                        .font(.headline.monospacedDigit())
                                        .foregroundStyle(roi.roiMultiplier >= 1.0 ? PulseTheme.emerald : PulseTheme.warmAmber)
                                    Text(roi.savedUSD >= 0
                                        ? L("比月费高 \(PulseDateHelpers.formatCurrency(roi.savedUSD, currency: cur, rateFromUSD: rate))")
                                        : L("比月费低 \(PulseDateHelpers.formatCurrency(-roi.savedUSD, currency: cur, rateFromUSD: rate))"))
                                        .font(.caption.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                }
                                ProgressView(value: roi.cycleProgress).tint(PulseTheme.cacheTeal)
                                HStack {
                                    Text(L("本期 API \(PulseDateHelpers.formatCurrency(roi.cycleAPIEquivalentUSD, currency: cur, rateFromUSD: rate)) / 月费 \(PulseDateHelpers.formatCurrency(roi.monthlyFeeUSD, currency: cur, rateFromUSD: rate))"))
                                    Spacer()
                                    Text(L("距续费还有 \(roi.daysRemaining) 天"))
                                }
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            }
                            .padding(.vertical, 4)
                            Divider()
                        }
                    }
                    .padding(6)
                }
            }

            let costProviders = appState.preferences.providerOrder.filter { pid in
                pid != .doubao && (appState.hasValidData(for: pid) || appState.subscriptions.contains { $0.provider == pid })
            }
            if !costProviders.isEmpty {
                GroupBox {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text(L("固定订阅")).help(L("月费与 API 估算分开统计"))
                                .font(.headline)
                            Spacer()
                            Button(L("打开价格设置…"), action: openSettings)
                                .controlSize(.small)
                        }
                        ForEach(costProviders) { pid in
                            SubscriptionRow(
                                provider: pid,
                                row: ui.subscriptionRow(for: pid, existing: appState.subscriptions.first { $0.provider == pid })
                            ) { updated in
                                Task {
                                    let saved = await appState.saveSubscription(updated)
                                    if saved { ui.statusBanner = StatusNote(L("已保存 \(pid.displayName) 订阅配置")) }
                                }
                            }
                        }
                    }
                    .padding(6)
                }
            }
        }
    }

    func costKPICard(_ title: String, _ value: String, _ sub: String, _ symbol: String, _ tint: Color) -> some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 6) {
                Label(title, systemImage: symbol)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(value)
                    .font(.title2.weight(.bold).monospacedDigit())
                    .fontDesign(.rounded)
                    .foregroundStyle(tint)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                Text(sub)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1).minimumScaleFactor(0.85)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(4)
        }
    }
}
