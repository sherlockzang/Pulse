import AppKit
import PulseCore
import PulseMacServices
import SwiftUI

/// Insights, local storage and diagnostics.
extension DashboardView {
    // MARK: - Page 6: 洞察与诊断

    var insightsPage: some View {
        LazyVStack(alignment: .leading, spacing: 14) {
            HStack {
                Picker(L("子视图"), selection: $ui.insightsSubTab) {
                    ForEach(InsightsSubTab.allCases) { tab in
                        Text(tab.title).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: Localization.isEnglish ? 390 : 300)
                Spacer()
            }

            switch ui.insightsSubTab {
            case .insights:
                insightsContent
            case .storage:
                LocalStorageView(appState: appState, ui: ui, embedsScrollView: false)
            case .diagnostics:
                diagnosticsContent
            }
        }
    }

    var insightsContent: some View {
        let unit = appState.preferences.tokenUnitStyle
        let cur = appState.preferences.currency
        let rate = appState.exchangeRates[cur]
        let companies = appState.activeReport.companyShares()

        return LazyVStack(alignment: .leading, spacing: 14) {
            GrowthCard(appState: appState, ui: ui)
            FindingsCard(appState: appState, ui: ui) { appState.settingsDestination = .pricing; openSettings() }
            if !companies.isEmpty {
                GroupBox {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(L("按模型公司汇总"))
                            .font(.headline)
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 200), spacing: 10)], spacing: 10) {
                            ForEach(companies) { g in
                                VStack(alignment: .leading, spacing: 6) {
                                    HStack(spacing: 6) {
                                        CompanyIconView(company: g.company, size: 16)
                                        Text(g.company.displayName).font(.subheadline.weight(.semibold))
                                        Spacer()
                                        Text(String(format: "%.1f%%", g.share * 100))
                                            .font(.callout.monospacedDigit())
                                            .foregroundStyle(.secondary)
                                    }
                                    Text(PulseDateHelpers.formatCompactTokens(g.totalTokens, unitStyle: unit))
                                        .font(.title3.weight(.bold).monospacedDigit())
                                    HStack {
                                        Text(L("命中 \(String(format: "%.1f%%", g.cacheHitRate * 100))"))
                                        Spacer()
                                        Text(g.costLabel(currency: cur, rate: rate))
                                    }
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.secondary)
                                }
                                .padding()
                                .background(PulseTheme.insetSurface, in: PulseTheme.concentricShape)
                            }
                        }
                    }
                    .padding(6)
                }
            }

            GroupBox {
                VStack(alignment: .leading, spacing: 10) {
                    Text(L("对比分析"))
                        .font(.headline)
                    UsageComparisonTable(appState: appState, ui: ui)
                }
                .padding(6)
            }

            InsightsDashboardView(appState: appState, ui: ui, embedsScrollView: false)
        }
    }

    var diagnosticsContent: some View {
        VStack(alignment: .leading, spacing: 14) {
            GroupBox {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 12) {
                        Text(L("SQLite 与数据维护")).font(.headline)
                        Spacer()
                        Button(L("同步 OpenRouter 定价")) {
                            Task {
                                ui.statusBanner = await appState.syncOpenRouterPricing()
                                    ? StatusNote(L("已更新 OpenRouter 参考模型定价")) : StatusNote(L("定价同步失败，继续使用现有价格。请检查网络后重试。"), isProblem: true)
                            }
                        }
                        Button(L("同步实时汇率")) {
                            Task {
                                ui.statusBanner = await appState.syncExchangeRates()
                                    ? StatusNote(L("已更新实时汇率")) : StatusNote(L("汇率同步失败，继续使用现有汇率。请检查网络后重试。"), isProblem: true)
                            }
                        }
                        Button(L("清除 Pulse 统计…"), role: .destructive) {
                            ui.showClearConfirm = true
                        }
                    }
                    .controlSize(.small)

                    HStack(spacing: 20) {
                        Label(L("事件数：\(appState.dbEventCount)"), systemImage: "cylinder.split.1x2")
                        Label(L("文件游标：\(appState.dbCursorCount)"), systemImage: "doc.text.magnifyingglass")
                        Label(L("定价覆盖：\(String(format: "%.1f%%", appState.activeReport.cost.coverageRatio * 100))"), systemImage: "tag")
                    }
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                }
                .padding(6)
            }

            GroupBox {
                VStack(alignment: .leading, spacing: 8) {
                    Text(L("平台数据源健康状态")).font(.headline)
                    let activeProviders = appState.preferences.providerOrder.filter { pid in
                        pid != .doubao && (appState.hasValidData(for: pid) || (appState.quotaStates[pid]?.health.status ?? .disconnected) != .disconnected)
                    }
                    let inactiveProviders = appState.preferences.providerOrder.filter { pid in
                        pid != .doubao && !activeProviders.contains(pid)
                    }
                    LazyVStack(spacing: 0) {
                        ForEach(activeProviders) { pid in
                            if let state = appState.quotaStates[pid] {
                                diagnosticRow(pid: pid, state: state)
                            }
                        }
                        if !inactiveProviders.isEmpty {
                            DisclosureGroup(L("未检测到数据的其他平台（\(inactiveProviders.count)）"), isExpanded: $ui.showInactiveDiagnostics) {
                                LazyVStack(spacing: 0) {
                                    ForEach(inactiveProviders) { pid in
                                        if let state = appState.quotaStates[pid] {
                                            diagnosticRow(pid: pid, state: state)
                                        }
                                    }
                                }
                            }
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .padding(.top, 6)
                        }
                    }
                }
                .padding(6)
            }

            GroupBox {
                VStack(alignment: .leading, spacing: 8) {
                    Text(L("联网目标服务与用途清单（透明声明）")).font(.headline)
                    Table(NetworkDisclosures.all) {
                        TableColumn(L("平台")) { item in
                            Text(item.provider.displayName)
                                .font(.caption.weight(.semibold))
                        }
                        .width(min: 80, ideal: 110)

                        TableColumn(L("端点")) { item in
                            Text(item.endpoint)
                                .font(.caption.monospaced())
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .textSelection(.enabled)
                        }
                        .width(min: 200, ideal: 290)

                        TableColumn(L("用途")) { item in
                            Text(item.purpose)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .width(min: 180, ideal: 260)

                        TableColumn(L("性质")) { item in
                            Text(item.nature)
                                .font(.caption2)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(PulseTheme.insetSurface, in: Capsule())
                        }
                        .width(min: 70, ideal: 90)
                    }
                    .frame(height: min(360, max(140, CGFloat(NetworkDisclosures.all.count) * 28 + 36)))
                }
                .padding(6)
            }
        }
    }

    @ViewBuilder
    func diagnosticRow(pid: ProviderID, state: ProviderQuotaState) -> some View {
        HStack {
            HStack(spacing: 5) {
                ProviderIconView(provider: pid, size: 13, colored: true)
                Text(pid.displayName).font(.caption.weight(.medium))
            }
            .frame(width: 130, alignment: .leading)
            Label(state.health.status.localizedLabel, systemImage: state.health.status.symbolName)
                .font(.caption2)
                .frame(width: 84, alignment: .leading)
            Text(state.health.sourceText)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .frame(width: 160, alignment: .leading)
            Text(state.health.errorText ?? state.health.detailText
                 ?? (state.health.status == .normal ? L("运行正常") : state.health.lastAttemptAt == nil ? L("尚未检测") : "—"))
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(2)
            Spacer()
        }
        .padding(.vertical, 6)
        Divider()
    }
}
