import AppKit
import PulseCore
import SwiftUI

@MainActor
@Observable
final class PopoverUIState {
    var expandedProvider: ProviderID?
    var hoveredProvider: ProviderID? = nil
    var hoveredFooterToday = false
}

struct PopoverView: View {
    @Bindable var appState: PulseAppState
    @Bindable var ui: PopoverUIState
    @AppStorage("panel.todayMode") private var savedTodayMode = false
    @AppStorage("panel.pinnedOnly") private var pinnedOnly = false
    let maxHeight: CGFloat
    let openDashboard: (DashboardPage?, ProviderID?) -> Void
    let openSettings: () -> Void

    // Sample the two collapsed layouts before the panel is presented. Measuring
    // must leave the saved tab, expansion and scroll position untouched.
    var measuringToday: Bool? = nil
    private var todayMode: Bool { measuringToday ?? savedTodayMode }

    private func selectTab(_ today: Bool) {
        guard today != savedTodayMode else { return }
        ui.expandedProvider = nil
        ui.hoveredProvider = nil
        savedTodayMode = today
    }

    var body: some View {
        VStack(spacing: 0) {
            header
                .padding(.horizontal, 12)
                .padding(.top, 14)
                .padding(.bottom, 8)
            ScrollView {
                providerRowsContent
            }
            .scrollIndicators(.automatic)
            .scrollBounceBehavior(.basedOnSize)
            .id(todayMode)
            .padding(.horizontal, 12)
            .padding(.bottom, 6)
            GlassEffectContainer(spacing: 10) {
                footer
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .frame(width: 392)
        .frame(maxHeight: maxHeight, alignment: .top)
        .fixedSize(horizontal: false, vertical: measuringToday != nil)
    }

    private var displayedProviders: [ProviderID] {
        let tracked = todayMode ? appState.trackedUsageProviders : appState.trackedQuotaProviders
        let visible = Set(appState.preferences.menuBarVisibleProviders)
        return pinnedOnly ? tracked.filter { visible.contains($0) } : tracked
    }

    private var header: some View {
        HStack(spacing: 8) {
            Picker("内容", selection: Binding(get: { todayMode }, set: selectTab)) {
                Text("额度").tag(false)
                Text("今日用量").tag(true)
            }
            .pickerStyle(.segmented).labelsHidden().frame(width: 146)
            Spacer()
            if let incident = activeServiceIncident, let url = URL(string: incident.statusPageURL) {
                Link(destination: url) { Image(systemName: "exclamationmark.triangle.fill") }
                    .foregroundStyle(UsagePalette.warning).help(incident.incidentTitle ?? incident.displayName)
            }
            if !todayMode {
                Picker("百分比口径", selection: $appState.preferences.valueMode) {
                    Text("剩余").tag(UsageValueMode.remaining)
                    Text("已用").tag(UsageValueMode.used)
                }
                .pickerStyle(.segmented).labelsHidden().frame(width: 108)
            } else {
                Text("\(appState.todaySummary.eventCount) 次调用").font(.caption).foregroundStyle(.secondary)
                    .monospacedDigit().lineLimit(1).frame(width: 108, alignment: .trailing)
            }
            Button { pinnedOnly.toggle() } label: {
                Image(systemName: pinnedOnly ? "pin.fill" : "pin").frame(width: 22, height: 22)
            }
            .buttonStyle(.borderless)
            .help(pinnedOnly ? "显示全部追踪工具" : "只看菜单栏常显工具")
            .accessibilityLabel(pinnedOnly ? "显示全部追踪工具" : "只看常显工具")
        }
        .controlSize(.small)
        .padding(.horizontal, 5)
        .frame(height: 30)
    }

    private func quickActions(_ provider: ProviderID) -> some View {
        Menu {
            Button("单独刷新") { Task { await appState.refreshProvider(provider) } }
                .disabled(appState.isRefreshing || appState.refreshingProviders.contains(provider))
            Button("查看用量明细") { openDashboard(.overview, provider) }
            Button("查看项目与会话") { openDashboard(.sessions, provider) }
            Divider()
            let prefs = appState.preferences
            let pinned = prefs.menuBarVisibleProviders.contains(provider)
            Button(pinned ? "从菜单栏取消常显" : "在菜单栏常显") {
                if pinned { prefs.menuBarVisibleProviders.removeAll { $0 == provider } }
                else { prefs.menuBarVisibleProviders.append(provider) }
            }
            Section("菜单栏指标") {
                ForEach(MenuBarMetricID.selectableMetrics(for: provider), id: \.self) { metric in
                    Toggle(metric.localizedTitle, isOn: Binding(
                        get: { (prefs.menuBarMetricSelections[provider] ?? MenuBarMetricID.defaults(for: provider)).contains(metric) },
                        set: { enabled in
                            if enabled && !prefs.menuBarVisibleProviders.contains(provider) { prefs.menuBarVisibleProviders.append(provider) }
                            appState.toggleMenuBarMetric(metric, for: provider)
                        }))
                }
            }
        } label: {
            if appState.refreshingProviders.contains(provider) {
                ProgressView().controlSize(.mini)
            } else {
                Image(systemName: "ellipsis.circle").font(.body)
            }
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .frame(width: 28, height: 26)
        .help("\(provider.displayName) · 刷新、常显与指标")
        .accessibilityLabel("\(provider.displayName) 操作")
    }

    private var activeServiceIncident: ProviderServiceStatus? {
        appState.serviceStatuses.first { $0.status == .outage || $0.status == .degraded }
    }

    private var providerRowsContent: some View {
        VStack(spacing: 8) {
            if displayedProviders.isEmpty {
                VStack(spacing: 6) {
                    Text(!todayMode && !appState.trackedUsageProviders.isEmpty ? "暂无订阅额度" : (pinnedOnly ? "没有常显工具" : "还没有追踪工具"))
                        .font(.subheadline.weight(.medium))
                    Text(pinnedOnly ? "点击右上角图钉显示全部，再从工具菜单选择常显。" :
                         (!todayMode && !appState.trackedUsageProviders.isEmpty ? "按量计费工具的记录可在「今日用量」查看。" : "打开设置，在菜单栏页面勾选要追踪的工具。"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 20)
                .padding(.horizontal, 16)
                .glassEffect(.regular, in: .rect(cornerRadius: 18))
            } else {
                ForEach(displayedProviders) { provider in
                    if let state = appState.quotaStates[provider] {
                        let isHovered = ui.hoveredProvider == provider
                        let expanded = ui.expandedProvider == provider
                        if provider == .codex && !todayMode && !appState.codexDirectory.accounts.isEmpty {
                            CodexQuickAccounts(appState: appState, expanded: expanded) {
                                ui.expandedProvider = expanded ? nil : provider
                            }
                            .overlay(alignment: .topTrailing) { quickActions(provider).padding(.top, 6).padding(.trailing, 8) }
                        } else {
                            Button {
                                ui.expandedProvider = expanded ? nil : provider
                            } label: {
                                ProviderCardView(
                                    todayMode: todayMode,
                                    appState: appState,
                                    state: state,
                                    todaySummary: appState.todaySummary.byProvider[provider],
                                    recent30d: appState.recent30dByProvider[provider],
                                    valueMode: appState.preferences.valueMode,
                                    currency: appState.preferences.currency,
                                    exchangeRate: appState.exchangeRates[appState.preferences.currency],
                                    unitStyle: appState.preferences.tokenUnitStyle,
                                    onlineCards: appState.preferences.codexOnlineOptIn,
                                    isHovered: isHovered, expanded: expanded
                                )
                            }
                            .buttonStyle(.plain)
                            .onHover { hovering in
                                if hovering {
                                    ui.hoveredProvider = provider
                                } else if ui.hoveredProvider == provider {
                                    ui.hoveredProvider = nil
                                }
                            }
                            .help(expanded ? "收起工具详情" : "在此展开工具详情")
                            .accessibilityHint("在菜单面板内展开或收起")
                            .overlay(alignment: .topTrailing) { quickActions(provider).padding(.top, 6).padding(.trailing, 8) }
                        }
                        if expanded { inlineDetails(state) }
                    }
                }
            }
        }
    }

    private func inlineDetails(_ state: ProviderQuotaState) -> some View {
        let pid = state.provider
        let today = appState.todaySummary.byProvider[pid]
        let recent = appState.recent30dByProvider[pid]
        let unit = appState.preferences.tokenUnitStyle
        return VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text(state.health.sourceLabel).lineLimit(1).truncationMode(.middle)
                Spacer()
                if let date = state.windows.first?.capturedAt ?? state.health.lastSuccessAt {
                    Text(PulseDateHelpers.formatLocalClock(date)).monospacedDigit()
                }
            }.foregroundStyle(.secondary)
            if !todayMode && (today != nil || recent != nil) {
                HStack {
                    Text(today.map { "今日  " + PulseDateHelpers.formatCompactTokens($0.totalTokens, unitStyle: unit) } ?? "今日无记录")
                    Spacer()
                    Text(recent.map { "30 天  " + PulseDateHelpers.formatCompactTokens($0.tokens, unitStyle: unit) } ?? "30 天无记录")
                    Spacer()
                    if let recent { Text("\(recent.sessions) 个会话") }
                }.monospacedDigit().lineLimit(1).minimumScaleFactor(0.75)
            }
            ForEach(state.displayWindows.filter { $0.resetsAt != nil }) { w in
                HStack {
                    Text(w.displayPoolName + " · " + (w.windowMinutes == 300 ? "5 小时" : w.windowLabel)).lineLimit(1)
                    if let remaining = w.remainingPercent {
                        Text("剩余 " + quotaPercentage(remaining)).monospacedDigit()
                    }
                    Spacer()
                    Text("重置 " + PulseDateHelpers.formatLocalClock(w.resetsAt)).monospacedDigit()
                }
            }
            if let error = state.health.errorMessage, state.windows.isEmpty, recent != nil {
                Text(error).foregroundStyle(.secondary).lineLimit(3)
            }
            HStack(spacing: 12) {
                Button("刷新") { Task { await appState.refreshProvider(pid) } }
                    .disabled(appState.isRefreshing || appState.refreshingProviders.contains(pid))
                Button("复制摘要") {
                    let amount = today?.totalTokens.formatted() ?? "—"
                    let lines = state.displayWindows.compactMap { w -> String? in
                        if w.provider == .customCredits {
                            let used = w.billingUsed?.formatted() ?? "未知"
                            let left = w.creditsRemaining?.formatted() ?? "未知"
                            return "\(w.windowLabel) · 已用 \(used) · 剩余 \(left) Credit · 重置 \(PulseDateHelpers.formatLocalClock(w.resetsAt))"
                        }
                        guard let remaining = w.remainingPercent else { return nil }
                        return "\(w.displayPoolName) \(w.windowLabel) · 剩余 \(PulseDateHelpers.percentNumber(remaining))% · 重置 \(PulseDateHelpers.formatLocalClock(w.resetsAt))"
                    }
                    var rows = [today == nil ? "\(pid.displayName) · 今日暂无记录" : "\(pid.displayName) · 今日 \(amount) Token · \(today?.eventCount ?? 0) 次调用"]
                    if !lines.isEmpty && state.requiresConfirmation(at: Date()) { rows.append("历史快照，等待刷新确认") }
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString((rows + lines).joined(separator: "\n"), forType: .string)
                }
                Spacer()
                if state.provider == .deepseek {
                    Button("查看用量") { openDashboard(.overview, .deepseek) }
                } else if state.windows.isEmpty {
                    Button("接入额度") { appState.settingsDestination = .sources; openSettings() }
                } else {
                    Button("全部额度") { openDashboard(.quotas, nil) }
                }
                Button("查看会话 ↗") {
                    appState.clearDrilldown()
                    appState.selectedRangePreset = todayMode ? .today : .days30
                    openDashboard(.sessions, pid)
                }
            }.buttonStyle(.link)
        }
        .font(.caption)
        .padding(.horizontal, 12).padding(.vertical, 6)
    }

    private var footer: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Image(systemName: appState.lastUpdatedAt == nil ? "clock" : "checkmark.circle.fill")
                        .symbolRenderingMode(.hierarchical)
                        .foregroundStyle(appState.lastUpdatedAt == nil ? Color.secondary : UsagePalette.success)
                    Group {
                        if let updated = appState.lastUpdatedAt {
                            HStack(spacing: 3) {
                                Text("检查于")
                                Text(updated, style: .relative)
                            }
                        } else {
                            Text("等待刷新…")
                        }
                    }
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                }

                // The summary switches tabs. Only named navigation actions raise windows.
                Button {
                    selectTab(!todayMode)
                } label: {
                    HStack(spacing: 4) {
                        Text("今日")
                            .foregroundStyle(.tertiary)
                        Text(PulseDateHelpers.formatCompactTokens(appState.todaySummary.totalTokens, unitStyle: appState.preferences.tokenUnitStyle))
                            .fontWeight(.semibold)
                            .monospacedDigit()
                        Text("·")
                            .foregroundStyle(.tertiary)
                        Text(appState.todaySummary.estimateText(currency: appState.preferences.currency, rate: appState.exchangeRates[appState.preferences.currency]))
                            .fontWeight(.semibold)
                            .monospacedDigit()
                        Image(systemName: "chevron.right")
                            .font(.system(size: 8.5, weight: .semibold))
                            .foregroundStyle(.tertiary)
                    }
                    .font(.caption2)
                    .foregroundStyle(ui.hoveredFooterToday ? Color.primary : Color.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(ui.hoveredFooterToday ? Color.primary.opacity(0.08) : Color.clear, in: Capsule())
                    .padding(.leading, -6)
                }
                .buttonStyle(.plain)
                .onHover { ui.hoveredFooterToday = $0 }
                .help("切换今日用量与额度")
                .accessibilityLabel("切换今日用量与额度")
            }

            Spacer(minLength: 4)

            if let newVer = appState.updater.availableVersion {
                Button {
                    appState.updater.checkForUpdates()
                } label: {
                    Label("更新", systemImage: "arrow.down.circle.fill")
                        .foregroundStyle(.white)
                }
                .buttonStyle(.glassProminent)
                .tint(UsagePalette.accent)
                .controlSize(.small)
                .help("发现新版本 v\(newVer)，点击安装")
            }

            HStack(spacing: 0) {
                Button {
                    openDashboard(.overview, nil)
                } label: {
                    Image(systemName: "chart.bar.xaxis")
                        .font(.system(size: 13.5, weight: .medium))
                        .frame(width: 28, height: 28)
                        .contentShape(Circle())
                }
                .keyboardShortcut("0", modifiers: .command)
                .help("打开主界面 (⌘0)")
                .accessibilityLabel("打开主界面")

                Button {
                    Task { await appState.refreshAll(force: true) }
                } label: {
                    ZStack {
                        if appState.isRefreshing {
                            ProgressView()
                                .controlSize(.mini)
                        } else {
                            Image(systemName: "arrow.clockwise")
                        }
                    }
                    .font(.system(size: 13.5, weight: .medium))
                    .frame(width: 28, height: 28)
                    .contentShape(Circle())
                }
                .keyboardShortcut("r", modifiers: .command)
                .disabled(appState.isRefreshing)
                .help(appState.isRefreshing ? "正在刷新…" : "立即刷新 (⌘R)")
                .accessibilityLabel("立即刷新")

                Button(action: openSettings) {
                    Image(systemName: "gearshape")
                        .font(.system(size: 13.5, weight: .medium))
                        .frame(width: 28, height: 28)
                        .contentShape(Circle())
                }
                .keyboardShortcut(",", modifiers: .command)
                .help("设置 (⌘,)")
                .accessibilityLabel("设置")
            }
            .buttonStyle(.plain)
            .glassEffect(.regular, in: .capsule)
        }
        .padding(.leading, 12)
        .padding(.trailing, 8)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity)
        .glassEffect(.regular, in: .rect(cornerRadius: 16))
        .padding(.horizontal, 10)
        .padding(.top, 4)
        .padding(.bottom, 7)
    }
}

private struct ProviderCardView: View {
    let todayMode: Bool
    let appState: PulseAppState
    let state: ProviderQuotaState
    let todaySummary: ProviderTodaySummary?
    let recent30d: (tokens: Int64, sessions: Int)?
    let valueMode: UsageValueMode
    let currency: CurrencyCode
    let exchangeRate: Double?
    let unitStyle: TokenUnitStyle
    let onlineCards: Bool
    var isHovered: Bool = false
    var expanded: Bool = false

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            cardHeader

            let pctWindows = activePercentageWindows
            if todayMode {
                if todaySummary != nil || recent30d != nil {
                    LocalUsageGrid(today: todaySummary, recent30d: recent30d, currency: currency, exchangeRate: exchangeRate, unitStyle: unitStyle)
                        .padding(.horizontal, 10).padding(.bottom, 8)
                } else {
                    Text("暂无本地用量记录").font(.caption).foregroundStyle(.secondary)
                        .padding(.horizontal, 14).padding(.bottom, 12)
                }
            } else if state.provider == .customCredits && !state.displayWindows.isEmpty {
                GatewayRows(windows: state.displayWindows, compact: true)
                    .padding(.horizontal, 14).padding(.bottom, 10)
            } else if !pctWindows.isEmpty {
                QuotaGrid(windows: pctWindows, valueMode: valueMode, appState: appState)
                    .padding(.horizontal, 10)
                    .padding(.bottom, 6)

                if let billingWindow = billingWindow {
                    BillingRow(window: billingWindow, valueMode: valueMode, currency: currency, exchangeRate: exchangeRate)
                }
                if state.provider == .codex || state.resetCardWindow != nil {
                    ResetCardsRow(state: state, online: onlineCards, compact: true, expanded: expanded)
                        .padding(.horizontal, 18)
                        .padding(.bottom, 9)
                }
            } else if state.provider == .codex && state.health.status == .disconnected {
                Text(state.health.errorMessage ?? "暂无已登录的 Codex 账号")
                    .font(.caption).foregroundStyle(.secondary)
                    .padding(.horizontal, 14).padding(.bottom, 12)
            } else if let balanceWindow = balanceWindow {
                BalanceRow(window: balanceWindow, todaySummary: todaySummary, unitStyle: unitStyle)
                    .padding(.horizontal, 12)
                    .padding(.bottom, 10)
            } else if (todaySummary?.totalTokens ?? 0) > 0 || (recent30d?.tokens ?? 0) > 0 {
                HStack(spacing: 6) {
                    Label(state.provider == .deepseek ? "本地统计" : "未接入额度", systemImage: "internaldrive")
                    Spacer()
                    Text("本地今日 " + PulseDateHelpers.formatCompactTokens(todaySummary?.totalTokens ?? 0, unitStyle: unitStyle))
                        .monospacedDigit()
                }
                .font(.caption).foregroundStyle(.secondary)
                .padding(.horizontal, 14).padding(.bottom, 12)
            } else if let err = state.health.errorMessage {
                HStack(alignment: .top, spacing: 7) {
                    Image(systemName: state.health.status == .permissionDenied ? "lock.fill" : "exclamationmark.circle")
                        .symbolRenderingMode(.hierarchical)
                        .foregroundStyle(state.health.status == .disconnected ? Color.secondary : UsagePalette.warning)
                        .frame(width: 14, height: 14)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(err)
                            .foregroundStyle(state.health.status == .disconnected ? Color.secondary : UsagePalette.warning)
                            .fixedSize(horizontal: false, vertical: true)
                        if let retry = state.health.retryAfter, retry > Date() {
                            HStack(spacing: 3) {
                                Text("重试")
                                Text(retry, style: .relative)
                            }
                            .foregroundStyle(.tertiary)
                        }
                    }
                }
                .font(.caption)
                .padding(.horizontal, 14)
                .padding(.bottom, 12)
            } else {
                Text("暂无可用数据")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 14)
                    .padding(.bottom, 12)
            }

            // Inline stale warning banner beneath preserved tiles
            if !todayMode && state.requiresConfirmation(at: Date()) && !state.windows.isEmpty {
                let msg = state.health.errorMessage ?? "历史快照 · 等待刷新确认"
                Label(msg, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption2)
                    .foregroundStyle(UsagePalette.warning)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 14)
                    .padding(.bottom, 10)
            }
        }
        .glassEffect(.regular, in: .rect(cornerRadius: 18))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(isHovered ? Color.primary.opacity(0.24) : Color.clear, lineWidth: 1)
        )
        .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private var cardHeader: some View {
        HStack(spacing: 9) {
            ProviderIconView(provider: state.provider, size: 18, colored: true)
                .frame(width: 18, height: 18)

            Text(state.provider.displayName)
                .font(.headline.weight(.semibold))

            Image(systemName: expanded ? "chevron.up" : "chevron.down")
                .font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
            Spacer(minLength: 8)

            if !todayMode, let last = state.windows.map(\.capturedAt).max() {
                Text(last, style: .relative).font(.caption2).foregroundStyle(.secondary)
                    .help("最近一次额度快照")
            }
            if let badge = planBadgeText {
                Text(badge)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(
                        reduceTransparency ? AnyShapeStyle(.fill.tertiary) : AnyShapeStyle(.clear),
                        in: .capsule
                    )
                    .glassEffect(reduceTransparency ? .identity : .clear, in: .capsule)
            }
            Color.clear.frame(width: 22, height: 16)
        }
        .padding(.horizontal, 14)
        .padding(.top, 10)
        .padding(.bottom, 6)
    }

    private var planBadgeText: String? {
        if let plan = state.windows.first(where: { $0.planName != nil })?.planName {
            return plan
        }
        if activePercentageWindows.isEmpty, ((todaySummary?.totalTokens ?? 0) > 0 || (recent30d?.tokens ?? 0) > 0) {
            return state.provider == .deepseek ? "DSH 本地" : "本地日志"
        }
        return nil
    }

    private var activePercentageWindows: [QuotaWindowSnapshot] {
        state.displayWindows.filter { $0.usedPercent != nil }
    }

    private var balanceWindow: QuotaWindowSnapshot? {
        state.windows.first { $0.windowId == "balance" && $0.creditsRemaining != nil }
    }

    private var billingWindow: QuotaWindowSnapshot? {
        state.windows.first {
            ($0.billingKind == "bounded_spend" || $0.billingKind == "unbounded_spend") && $0.billingUsed != nil
        } ?? state.windows.first { ($0.creditsRemaining ?? 0) > 0 && $0.windowId != "balance" }
    }

}

struct QuotaGrid: View {
    let windows: [QuotaWindowSnapshot]
    let valueMode: UsageValueMode
    let appState: PulseAppState

    var body: some View {
        VStack(spacing: 0) {
            ForEach(Array(rows.enumerated()), id: \.offset) { rowIndex, row in
                HStack(alignment: .top, spacing: 0) {
                    ForEach(Array(row.enumerated()), id: \.element.id) { colIndex, window in
                        QuotaTile(window: window, valueMode: valueMode, appState: appState)
                        if colIndex == 0, row.count == 2 {
                            Color(nsColor: .separatorColor)
                                .opacity(0.42)
                                .frame(width: 0.5, height: 48)
                        }
                    }
                }
                if rowIndex < rows.count - 1 {
                    Color(nsColor: .separatorColor)
                        .opacity(0.42)
                        .frame(height: 0.5)
                        .padding(.horizontal, 6)
                }
            }
        }
    }

    private var rows: [[QuotaWindowSnapshot]] { windows.quotaRows }
}

private struct QuotaTile: View {
    let window: QuotaWindowSnapshot
    let valueMode: UsageValueMode
    let appState: PulseAppState

    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            let now = context.date
            let used = min(max(window.usedPercent ?? 0, 0), 100)
            let displayed = valueMode == .remaining ? (100 - used) : used
            let fraction = min(max(displayed / 100.0, 0), 1)
            let expectedFrac = window.expectedUsedFraction(at: now).map { valueMode == .remaining ? (1 - $0) : $0 }

            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .firstTextBaseline, spacing: 3) {
                    Text(tileTitle)
                        .font(.caption.weight(.medium))
                        .lineLimit(1).allowsTightening(true).minimumScaleFactor(0.82)
                    Spacer(minLength: 1)
                    HStack(alignment: .firstTextBaseline, spacing: 3) {
                        Text(quotaPercentage(displayed))
                            .font(.title3.monospacedDigit().weight(.semibold))
                            .foregroundStyle(UsagePalette.valueTint(usedPercent: used))
                        Text(valueMode == .remaining ? "剩余" : "已用")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.secondary)
                    }
                    .lineLimit(1)
                    .minimumScaleFactor(0.84)
                    .layoutPriority(1)
                }

                QuotaProgressTrack(fraction: fraction, target: expectedFrac, tint: UsagePalette.progressTint(usedPercent: used))
                    .help("竖标表示按当前周期均匀消耗的参考进度")

                // Timing + Burn-rate forecast row
                timingLine(now: now)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .frame(maxWidth: .infinity, minHeight: 60, alignment: .topLeading)
        }
    }

    private var tileTitle: String {
        switch (window.poolId, window.windowId) {
        case ("gemini", "session"): "Gemini 5 小时"
        case ("codex", "session"), ("claude", "session"): window.windowMinutes == 300 ? "5 小时" : "会话"
        case ("gemini", "weekly"): "Gemini 周"
        case ("codex", "weekly"), ("claude", "weekly"): "周额度"
        case ("3p", "session"): "Claude / GPT 5 小时"
        case ("3p", "weekly"): "Claude / GPT 周"
        case ("argon", "weekly"): "Argon 周"
        case ("spark", "session"): "Spark"
        case ("spark", "weekly"): "Spark 周"
        default: "\(window.displayPoolName) · \(window.windowLabel)"
        }
    }

    @ViewBuilder
    private func timingLine(now: Date) -> some View {
        if let reset = window.resetsAt {
            let resetText = CompactCountdown.text(until: reset, from: now).map {
                window.windowMinutes == 300 ? "重置 \(PulseDateHelpers.formatLocalClock(reset)) · \($0)" : "重置 \($0)"
            } ?? "已到重置时间，待确认"
            VStack(alignment: .leading, spacing: 2) {
                Label(resetText, systemImage: "clock")
                    .help(reset.formatted())
                if now < reset, let exhaustion = appState.forecast(window, now: now), exhaustion > now,
                   let duration = CompactCountdown.text(until: exhaustion, from: now) {
                    Label("估算 \(duration) 后用完", systemImage: "hourglass")
                        .foregroundStyle(UsagePalette.warning)
                        .help("按本周期最近一小时内的有效采样估算，详见实时配额")
                }
            }
            .font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
            .lineLimit(1).minimumScaleFactor(0.8)
        } else if window.provider == .antigravity {
            Label("暂无重置时间", systemImage: "clock")
                .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
        }
    }

}

private struct LocalUsageGrid: View {
    let today: ProviderTodaySummary?
    let recent30d: (tokens: Int64, sessions: Int)?
    let currency: CurrencyCode
    let exchangeRate: Double?
    let unitStyle: TokenUnitStyle

    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("今日 Token")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                    Text(PulseDateHelpers.formatCompactTokens(today?.totalTokens ?? 0, unitStyle: unitStyle))
                        .font(.title3.monospacedDigit().weight(.semibold))
                    if let today, today.totalTokens > 0 {
                        HStack(spacing: 4) {
                            Text(String(format: "命中 %.1f%%", today.cacheHitRate * 100))
                            if today.eventCount > 0 {
                                Text("· \(today.eventCount) 次")
                            }
                        }
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .monospacedDigit()
                    } else {
                        Text("今日暂无新调用")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .frame(maxWidth: .infinity, alignment: .leading)

                Color(nsColor: .separatorColor)
                    .opacity(0.42)
                    .frame(width: 0.5, height: 46)

                VStack(alignment: .leading, spacing: 3) {
                    if let today, today.totalTokens > 0 {
                        Text("估算 API 等值")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                        Text(today.estimateText(currency: currency, rate: exchangeRate))
                            .font(.title3.monospacedDigit().weight(.semibold))
                            .foregroundStyle(PulseTheme.costGreen)
                        if let top = today.topModel, !top.isEmpty {
                            Text(top)
                                .font(.system(size: 10).monospaced())
                                .foregroundStyle(.tertiary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        } else if let recent30d {
                            Text("近 30 天 \(PulseDateHelpers.formatCompactTokens(recent30d.tokens, unitStyle: unitStyle)) · \(recent30d.sessions) 会话")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                                .lineLimit(1)
                        } else {
                            Text("来自本地增量日志")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                        }
                    } else {
                        Text("近 30 天")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                        Text(PulseDateHelpers.formatCompactTokens(recent30d?.tokens ?? 0, unitStyle: unitStyle))
                            .font(.title3.monospacedDigit().weight(.semibold))
                        Text("\(recent30d?.sessions ?? 0) 个会话 · 本地日志")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            if let today, today.inputTokens > 0 {
                let hitFrac = min(1.0, max(0.0, today.cacheHitRate))
                GeometryReader { geo in
                    HStack(spacing: 1) {
                        Capsule()
                            .fill(PulseTheme.cacheTeal)
                            .frame(width: max(2, geo.size.width * CGFloat(hitFrac)))
                        Capsule()
                            .fill(PulseTheme.sapphire.opacity(0.6))
                    }
                }
                .frame(height: 4)
                .padding(.horizontal, 10)
                .padding(.bottom, 2)
                .help("青色：缓存命中 · 蓝色：新输入")
            }
        }
    }
}

private struct BalanceRow: View {
    let window: QuotaWindowSnapshot
    let todaySummary: ProviderTodaySummary?
    let unitStyle: TokenUnitStyle

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                let sym = window.billingCurrency == "CNY" ? "¥" : "$"
                Text(String(format: "%@%.2f", sym, window.creditsRemaining ?? 0))
                    .font(.title3.monospacedDigit().weight(.semibold))
                Text(window.windowLabel)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if let today = todaySummary, today.totalTokens > 0 {
                VStack(alignment: .trailing, spacing: 2) {
                    Text(PulseDateHelpers.formatCompactTokens(today.totalTokens, unitStyle: unitStyle))
                        .font(.subheadline.monospacedDigit().weight(.medium))
                    Text("今日 Token")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }
        }
    }
}

struct BillingRow: View {
    let window: QuotaWindowSnapshot
    let valueMode: UsageValueMode
    let currency: CurrencyCode
    let exchangeRate: Double?

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: "creditcard")
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(.tertiary)
                .frame(width: 14, height: 14)

            if window.billingKind == "bounded_spend", let used = window.billingUsed, let limit = window.billingLimit {
                let shown = valueMode == .remaining ? max(0, limit - used) : used
                let suffix = valueMode == .remaining ? "剩余" : "已消费"
                Text("超额消费")
                    .foregroundStyle(.secondary)
                Spacer()
                Text(String(format: "$%.2f / $%.2f %@", shown, limit, suffix))
                    .fontWeight(.medium)
                    .monospacedDigit()
            } else if window.billingKind == "unbounded_spend", let used = window.billingUsed {
                Text("超额消费")
                    .foregroundStyle(.secondary)
                Spacer()
                Text(String(format: "$%.2f 已消费", used))
                    .fontWeight(.medium)
                    .monospacedDigit()
            } else if let credits = window.creditsRemaining {
                let usd = window.creditsUSD ?? (credits * CodexQuotaMapper.flexCreditUSDRate)
                Text("可用积分")
                    .foregroundStyle(.secondary)
                Spacer()
                Text("\(PulseDateHelpers.formatCurrency(usd, currency: currency, rateFromUSD: exchangeRate)) · \(Int(credits)) 积分")
                    .fontWeight(.medium)
                    .monospacedDigit()
            }
        }
        .font(.caption)
        .frame(maxWidth: .infinity, minHeight: 22)
        .padding(.horizontal, 14)
        .padding(.bottom, 7)
    }
}

/// Shared, read-only card summary. Expiration and the regular quota reset are different clocks.
struct ResetCardsRow: View {
    let state: ProviderQuotaState
    let online: Bool
    var compact = false
    var expanded = false
    var toggle: (() -> Void)? = nil

    private var card: QuotaWindowSnapshot? {
        guard let window = state.resetCardWindow else { return nil }
        if window.sourceKind == "codex_wham_api" && !online { return nil }
        return window
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            summary(at: context.date)
        }
    }

    private func summary(at now: Date) -> some View {
        let active = card?.activeResets(at: now)
        let dates = active?.expirations ?? []
        let count = active?.availableCount
        let next = dates.first
        let expiring = next.map { $0.timeIntervalSince(now) <= 86_400 } ?? false
        let unknown = max(0, (count ?? 0) - dates.count)
        let unavailable = !online ? "未开启联网查询" : (state.windows.first?.sourceKind == "codex_wham_api" ? "服务暂未提供卡数" : "未同步")
        let amount = count.map { "\($0) 张" } ?? unavailable
        let details = dateLines(dates, unknown: unknown)
        let detailText = ([amount] + details).joined(separator: "\n")
        let isCached = state.hasRefreshIssue && count != nil
        return VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: compact ? 5 : 8) {
                Image(systemName: "ticket")
                    .foregroundStyle(expiring ? UsagePalette.warning : Color.secondary)
                Text("重置卡").fontWeight(.medium).foregroundStyle(.secondary)
                Text(amount).fontWeight(.semibold)
                    .foregroundStyle(count == nil ? Color.secondary : Color.primary)
                    .monospacedDigit().fixedSize()
                if isCached { Text("上次同步").foregroundStyle(.secondary).font(.caption2) }
                if compact {
                    Spacer(minLength: 2)
                } else if (count ?? 0) > 0 {
                    Divider().frame(height: 12).padding(.horizontal, 2)
                }
                if let next {
                    let exact = PulseDateHelpers.formatLocalClock(next, now: now)
                    let cd = CompactCountdown.text(until: next, from: now) ?? "<1m"
                    ViewThatFits(in: .horizontal) {
                        Text("最近到期 \(exact) · 剩 \(cd)")
                        Text("\(exact) 到期")
                        Text("剩 \(cd)")
                    }
                    .foregroundStyle(expiring ? UsagePalette.warning : Color.secondary)
                    .monospacedDigit()
                } else if let count, count > 0 {
                    Text("到期时间未提供").foregroundStyle(.secondary)
                }
                if !compact { Spacer(minLength: 4) }
                if !dates.isEmpty, let toggle {
                    Button(action: toggle) {
                        HStack(spacing: 3) {
                            Text(expanded ? "收起" : "到期明细")
                            Image(systemName: expanded ? "chevron.up" : "chevron.down").font(.caption2)
                        }
                    }
                    .buttonStyle(.link)
                    .accessibilityLabel(expanded ? "收起重置卡到期明细" : "展开重置卡到期明细")
                }
            }
            .lineLimit(1)
            .frame(maxWidth: .infinity, minHeight: compact ? 16 : 18)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("重置卡")
            .accessibilityValue(detailText)
            .help(detailText)
            if expanded, !dates.isEmpty {
                let columns = compact ? [GridItem(.flexible())] : [GridItem(.adaptive(minimum: 218), spacing: 8)]
                LazyVGrid(columns: columns, alignment: .leading, spacing: 5) {
                    ForEach(Array(details.enumerated()), id: \.offset) { index, line in
                        HStack(spacing: 6) {
                            Image(systemName: "calendar").foregroundStyle(.tertiary)
                            Text(line).monospacedDigit().lineLimit(1).minimumScaleFactor(0.9)
                                .foregroundStyle(index < dates.count && dates[index].timeIntervalSince(now) <= 86_400
                                                 ? UsagePalette.warning : Color.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 8).padding(.vertical, 6)
                        .background(Color.secondary.opacity(0.07), in: RoundedRectangle(cornerRadius: 7))
                    }
                }
            }
        }.font(.caption)
    }

    private func dateLines(_ dates: [Date], unknown: Int) -> [String] {
        var lines = dates.enumerated().map { index, date in
            let parts = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: date)
            let stamp = String(format: "%04d-%02d-%02d %02d:%02d", parts.year ?? 0, parts.month ?? 0,
                               parts.day ?? 0, parts.hour ?? 0, parts.minute ?? 0)
            return "第 \(index + 1) 张 · \(stamp) 到期"
        }
        if unknown > 0 { lines.append("\(unknown) 张未提供到期时间") }
        return lines
    }
}
