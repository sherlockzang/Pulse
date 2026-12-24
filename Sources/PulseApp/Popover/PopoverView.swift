import AppKit
import PulseCore
import SwiftUI

@MainActor
@Observable
final class PopoverUIState {
    var expandedProvider: ProviderID?
}

struct PopoverView: View {
    @Bindable var appState: PulseAppState
    @Bindable var ui: PopoverUIState
    @AppStorage("panel.todayMode") private var savedTodayMode = false
    @AppStorage("panel.pinnedOnly") private var pinnedOnly = false
    let maxHeight: CGFloat
    let openDashboard: (DashboardPage?, ProviderID?) -> Void
    let openSettings: () -> Void
    fileprivate static var onlineQueryLink: String { L("设置在线查询…") }

    // Sample the two collapsed layouts before the panel is presented. Measuring
    // must leave the saved tab, expansion and scroll position untouched.
    var measuringToday: Bool? = nil
    /// Called when the cards get taller or shorter while the panel is open.
    var contentHeightChanged: () -> Void = {}
    private var todayMode: Bool { measuringToday ?? savedTodayMode }

    private func selectTab(_ today: Bool) {
        guard today != savedTodayMode else { return }
        ui.expandedProvider = nil
        savedTodayMode = today
    }

    var body: some View {
        VStack(spacing: 0) {
            header
                .padding(.horizontal, 12)
                .padding(.top, 14)
                .padding(.bottom, 8)
            ScrollView {
                // The height of the cards themselves, which does not depend on the height of the panel.
                providerRowsContent
                    .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { old, new in
                        if old != new { contentHeightChanged() }
                    }
            }
            .scrollIndicators(.automatic)
            .scrollBounceBehavior(.basedOnSize)
            .id(todayMode)
            .padding(.horizontal, 12)
            .padding(.bottom, 6)
            Divider()
            footer.fixedSize(horizontal: false, vertical: true)
        }
        .frame(width: 392)
        .frame(maxHeight: maxHeight, alignment: .top)
        .fixedSize(horizontal: false, vertical: measuringToday != nil)
        // The other tab may have changed while it was hidden.
        .onChange(of: todayMode) { contentHeightChanged() }
    }

    private var displayedProviders: [ProviderID] {
        let tracked = todayMode ? appState.trackedUsageProviders : appState.visibleQuotaProviders
        let visible = Set(appState.preferences.menuBarVisibleProviders)
        return pinnedOnly ? tracked.filter { visible.contains($0) } : tracked
    }

    private var header: some View {
        HStack(spacing: 8) {
            Picker(L("内容"), selection: Binding(get: { todayMode }, set: selectTab)) {
                Text(L("额度")).tag(false)
                Text(L("今日用量")).tag(true)
            }
            .pickerStyle(.segmented).labelsHidden().frame(width: 146)
            Spacer()
            if !todayMode {
                Picker(L("百分比口径"), selection: $appState.preferences.valueMode) {
                    Text(L("剩余")).tag(UsageValueMode.remaining)
                    Text(L("已用")).tag(UsageValueMode.used)
                }
                .pickerStyle(.segmented).labelsHidden().frame(width: 108)
            } else {
                Text(L("\(appState.todaySummary.eventCount) 次调用")).font(.caption).foregroundStyle(.secondary)
                    .monospacedDigit().lineLimit(1).frame(width: 108, alignment: .trailing)
            }
            Button { pinnedOnly.toggle() } label: {
                Image(systemName: pinnedOnly ? "pin.fill" : "pin").frame(width: 22, height: 22)
            }
            .buttonStyle(.borderless)
            .help(pinnedOnly ? L("显示全部追踪工具") : L("只看菜单栏常显工具"))
            .accessibilityLabel(pinnedOnly ? L("显示全部追踪工具") : L("只看常显工具"))
        }
        .controlSize(.small)
        .padding(.horizontal, 5)
        .frame(height: 30)
    }

    private func quickActions(_ provider: ProviderID) -> some View {
        Menu {
            Button(L("单独刷新")) { Task { await appState.refreshProvider(provider) } }
                .disabled(appState.isRefreshing || appState.refreshingProviders.contains(provider))
            Button(L("查看用量明细")) { openDashboard(.overview, provider) }
            Button(L("查看项目与会话")) { openDashboard(.sessions, provider) }
            Divider()
            let prefs = appState.preferences
            let pinned = prefs.menuBarVisibleProviders.contains(provider)
            Button(pinned ? L("从菜单栏取消常显") : L("在菜单栏常显")) {
                if pinned { prefs.menuBarVisibleProviders.removeAll { $0 == provider } }
                else { prefs.menuBarVisibleProviders.append(provider) }
            }
            Section(L("菜单栏指标")) {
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
        .help(L("\(provider.displayName) · 刷新、常显与指标"))
        .accessibilityLabel(L("\(provider.displayName) 操作"))
    }

    /// Trouble that explains odd numbers below: a service incident or data that could not be read.
    @ViewBuilder private var alerts: some View {
        ForEach(appState.serviceStatuses.filter { $0.status == .outage || $0.status == .degraded }) { incident in
            if let url = URL(string: incident.statusPageURL) {
                Link(destination: url) {
                    alertRow("\(incident.displayName) \(incident.status == .outage ? L("服务中断") : L("服务异常"))", detail: incident.incidentTitle, symbol: "arrow.up.right")
                }
                .buttonStyle(.plain)
                .help(L("\(incident.incidentTitle ?? incident.displayName)，点击打开状态页"))
            }
        }
        if let notice = appState.dataNotices.first {
            let more = appState.dataNotices.count - 1
            Button { openDashboard(.overview, nil) } label: {
                alertRow(notice.text, detail: more > 0 ? L("另有 \(more) 条") : nil, symbol: "chevron.right")
            }
            .buttonStyle(.plain)
            .help(notice.text)
        }
    }

    private func alertRow(_ text: String, detail: String?, symbol: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(UsagePalette.warning)
            Text(text).fontWeight(.medium).layoutPriority(1)
            if let detail { Text(detail).foregroundStyle(.secondary) }
            Spacer(minLength: 4)
            Image(systemName: symbol).font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
        }
        .font(.caption).lineLimit(1)
        .padding(.horizontal, 12).padding(.vertical, 7)
        .background(UsagePalette.warning.opacity(0.12), in: RoundedRectangle(cornerRadius: 9))
        .contentShape(Rectangle())
    }

    private var providerRowsContent: some View {
        VStack(spacing: 8) {
            alerts
            if todayMode, appState.todaySummary.eventCount > 0 { TodayCard(appState: appState) }
            if displayedProviders.isEmpty {
                GroupBox {
                    VStack(spacing: 6) {
                        Text(!todayMode && !appState.trackedUsageProviders.isEmpty ? L("暂无订阅额度") : (pinnedOnly ? L("没有常显工具") : L("还没有追踪工具")))
                            .font(.subheadline.weight(.medium))
                        Text(pinnedOnly ? L("点击右上角图钉显示全部，再从工具菜单选择常显。") :
                             (!todayMode && !appState.trackedUsageProviders.isEmpty ? L("按量计费工具的记录可在「今日用量」查看。") : L("打开设置，在菜单栏页面勾选要追踪的工具。")))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical)
                }
            } else {
                ForEach(displayedProviders) { provider in
                    if let state = appState.quotaStates[provider] {
                        let expanded = ui.expandedProvider == provider
                        if provider == .codex && !todayMode && !appState.codexDirectory.accounts.isEmpty {
                            CodexQuickAccounts(appState: appState, expanded: expanded) {
                                ui.expandedProvider = expanded ? nil : provider
                            }
                            .overlay(alignment: .topTrailing) { quickActions(provider).padding(.top, 6).padding(.trailing, 8) }
                            .contextMenu { providerContextMenu(provider) }
                        } else {
                            let offersOnlineQuery = provider == .claude && !todayMode && !appState.preferences.claudeOnlineOptIn
                                && !state.windows.isEmpty && state.requiresConfirmation(at: Date())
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
                                    expanded: expanded,
                                    leavesRoomForLink: offersOnlineQuery
                                )
                            }
                            .buttonStyle(.plain)
                            .help(expanded ? L("收起工具详情") : L("在此展开工具详情"))
                            .accessibilityHint(L("在菜单面板内展开或收起"))
                            .overlay(alignment: .topTrailing) { quickActions(provider).padding(.top, 6).padding(.trailing, 8) }
                            .overlay(alignment: .bottomLeading) {
                                if offersOnlineQuery {
                                    Button(Self.onlineQueryLink) { appState.settingsDestination = .sources; openSettings() }
                                        .buttonStyle(.link).font(.caption).padding(.leading, 25).padding(.bottom, 10)
                                }
                            }
                            .contextMenu { providerContextMenu(provider) }
                        }
                        if expanded { inlineDetails(state) }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func providerContextMenu(_ provider: ProviderID) -> some View {
        Button(L("单独刷新")) { Task { await appState.refreshProvider(provider) } }
            .disabled(appState.isRefreshing || appState.refreshingProviders.contains(provider))
        Button(L("查看用量明细")) { openDashboard(.overview, provider) }
        Button(L("查看项目与会话")) { openDashboard(.sessions, provider) }
        Divider()
        let prefs = appState.preferences
        let pinned = prefs.menuBarVisibleProviders.contains(provider)
        Button(pinned ? L("从菜单栏取消常显") : L("在菜单栏常显")) {
            if pinned { prefs.menuBarVisibleProviders.removeAll { $0 == provider } }
            else { prefs.menuBarVisibleProviders.append(provider) }
        }
    }

    private func inlineDetails(_ state: ProviderQuotaState) -> some View {
        let pid = state.provider
        let today = appState.todaySummary.byProvider[pid]
        let recent = appState.recent30dByProvider[pid]
        let unit = appState.preferences.tokenUnitStyle
        return VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text(state.health.sourceText).lineLimit(1).truncationMode(.middle)
                Spacer()
                if let date = state.windows.first?.capturedAt ?? state.health.lastSuccessAt {
                    Text(PulseDateHelpers.formatLocalClock(date)).monospacedDigit()
                }
            }.foregroundStyle(.secondary)
            if !todayMode && (today != nil || recent != nil) {
                HStack {
                    Text(today.map { L("今日  \(PulseDateHelpers.formatCompactTokens($0.totalTokens, unitStyle: unit))") } ?? L("今日无记录"))
                    Spacer()
                    Text(recent.map { L("30 天  \(PulseDateHelpers.formatCompactTokens($0.tokens, unitStyle: unit))") } ?? L("30 天无记录"))
                    Spacer()
                    if let recent { Text(L("\(recent.sessions) 个会话")) }
                }.monospacedDigit().lineLimit(1).minimumScaleFactor(0.75)
            }
            ForEach(appState.visibleQuotaWindows(state).filter { $0.resetsAt != nil }) { w in
                HStack {
                    Text(w.poolText + " · " + (w.windowMinutes == 300 ? L("5 小时") : w.windowText)).lineLimit(1)
                    if let remaining = w.remainingPercent {
                        Text(L("剩余 \(quotaPercentage(remaining))")).monospacedDigit()
                    }
                    Spacer()
                    Text(L("重置 \(PulseDateHelpers.formatLocalClock(w.resetsAt))")).monospacedDigit()
                }
            }
            if let error = state.health.errorText, state.windows.isEmpty, recent != nil {
                Text(error).foregroundStyle(.secondary).lineLimit(3)
            }
            HStack(spacing: 12) {
                Button(L("刷新")) { Task { await appState.refreshProvider(pid) } }
                    .disabled(appState.isRefreshing || appState.refreshingProviders.contains(pid))
                Button(L("复制摘要")) {
                    let amount = today?.totalTokens.formatted() ?? "—"
                    let lines = appState.visibleQuotaWindows(state).compactMap { w -> String? in
                        if w.provider == .customCredits {
                            let used = w.billingUsed?.formatted() ?? L("未知")
                            let left = w.creditsRemaining?.formatted() ?? L("未知")
                            return L("\(w.windowText) · 已用 \(used) · 剩余 \(left) Credit · 重置 \(PulseDateHelpers.formatLocalClock(w.resetsAt))")
                        }
                        guard let remaining = w.remainingPercent else { return nil }
                        return L("\(w.poolText) \(w.windowText) · 剩余 \(PulseDateHelpers.percentNumber(remaining))% · 重置 \(PulseDateHelpers.formatLocalClock(w.resetsAt))")
                    }
                    var rows = [today == nil ? L("\(pid.displayName) · 今日暂无记录") : L("\(pid.displayName) · 今日 \(amount) Token · \(today?.eventCount ?? 0) 次调用")]
                    if !lines.isEmpty && state.requiresConfirmation(at: Date()) { rows.append(L("历史快照，等待刷新确认")) }
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString((rows + lines).joined(separator: "\n"), forType: .string)
                }
                Spacer()
                if state.provider == .deepseek {
                    Button(L("查看用量")) { openDashboard(.overview, .deepseek) }
                } else if state.windows.isEmpty {
                    Button(L("接入额度")) { appState.settingsDestination = .sources; openSettings() }
                } else {
                    Button(L("全部额度")) { openDashboard(.quotas, nil) }
                }
                Button(L("查看会话 ↗")) {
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
                            TimelineView(.periodic(from: .now, by: 60)) { clock in
                                Text(L("\(PulseDateHelpers.age(of: updated, now: clock.date))检查"))
                            }
                        } else {
                            Text(L("等待刷新…"))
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
                        Text(L("今日"))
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
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.tertiary)
                    }
                    .font(.caption2)
                }
                .buttonStyle(.borderless)
                .help(L("切换今日用量与额度"))
                .accessibilityLabel(L("切换今日用量与额度"))
            }

            Spacer(minLength: 4)

            if let newVer = appState.updater.availableVersion {
                Button {
                    appState.updater.checkForUpdates()
                } label: {
                    Label(L("更新"), systemImage: "arrow.down.circle.fill")
                }
                .buttonStyle(.borderedProminent)
                .tint(UsagePalette.accent)
                .controlSize(.small)
                .help(L("发现新版本 v\(newVer)，点击安装"))
            }

            HStack(spacing: 0) {
                Button {
                    openDashboard(.overview, nil)
                } label: {
                    Image(systemName: "chart.bar.xaxis")
                        .font(.body)
                        .frame(width: 28, height: 28)
                        .contentShape(Circle())
                }
                .keyboardShortcut("0", modifiers: .command)
                .help(L("打开主界面 (⌘0)"))
                .accessibilityLabel(L("打开主界面"))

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
                    .font(.body)
                    .frame(width: 28, height: 28)
                    .contentShape(Circle())
                }
                .keyboardShortcut("r", modifiers: .command)
                .disabled(appState.isRefreshing)
                .help(appState.isRefreshing ? L("正在刷新…") : L("立即刷新 (⌘R)"))
                .accessibilityLabel(L("立即刷新"))

                Button(action: openSettings) {
                    Image(systemName: "gearshape")
                        .font(.body)
                        .frame(width: 28, height: 28)
                        .contentShape(Circle())
                }
                .keyboardShortcut(",", modifiers: .command)
                .help(L("设置 (⌘,)"))
                .accessibilityLabel(L("设置"))
            }
            .buttonStyle(.borderless)
        }
        .padding(.leading, 12)
        .padding(.trailing, 8)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity)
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
    var expanded: Bool = false
    /// Room for the link the popover lays over this card. The card is a button itself, so it cannot hold one.
    var leavesRoomForLink = false


    var body: some View {
        GroupBox {
        VStack(alignment: .leading, spacing: 0) {
            cardHeader

            let pctWindows = activePercentageWindows
            if todayMode {
                if let todaySummary, todaySummary.eventCount > 0 {
                    LocalUsageGrid(today: todaySummary, currency: currency, exchangeRate: exchangeRate, unitStyle: unitStyle)
                        .padding(.horizontal, 14).padding(.bottom, 10)
                }
            } else if state.provider == .customCredits && !appState.visibleQuotaWindows(state).isEmpty {
                GatewayRows(windows: appState.visibleQuotaWindows(state), compact: true)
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
                Text(state.health.errorText ?? L("暂无已登录的 Codex 账号"))
                    .font(.caption).foregroundStyle(.secondary)
                    .padding(.horizontal, 14).padding(.bottom, 12)
            } else if let balanceWindow = balanceWindow {
                BalanceRow(window: balanceWindow, todaySummary: todaySummary, unitStyle: unitStyle)
                    .padding(.horizontal, 12)
                    .padding(.bottom, 10)
            } else if (todaySummary?.totalTokens ?? 0) > 0 || (recent30d?.tokens ?? 0) > 0 {
                HStack(spacing: 6) {
                    Label(state.provider == .claude ? L("仅本地用量 · 无订阅额度") : state.provider == .deepseek ? L("本地统计") : L("未接入额度"), systemImage: "internaldrive")
                    Spacer()
                    Text(L("本地今日 \(PulseDateHelpers.formatCompactTokens(todaySummary?.totalTokens ?? 0, unitStyle: unitStyle))"))
                        .monospacedDigit()
                }
                .font(.caption).foregroundStyle(.secondary)
                .padding(.horizontal, 14).padding(.bottom, 12)
            } else if let err = state.health.errorText {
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
                                Text(L("重试"))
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
                Text(L("暂无可用数据"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 14)
                    .padding(.bottom, 12)
            }

            // Inline stale warning banner beneath preserved tiles
            if !todayMode && state.requiresConfirmation(at: Date()) && !state.windows.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text(state.health.errorText ?? L("窗口已到重置时间，等待刷新确认"))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if leavesRoomForLink { Text(PopoverView.onlineQueryLink).hidden() }
                }
                .font(.caption)
                .padding(.horizontal, 20)
                .padding(.bottom, 10)
            }
        }
        }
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

            if todayMode, (todaySummary?.eventCount ?? 0) == 0 {
                Text(recent30d.map { L("今日无记录 · 近 30 天 \(PulseDateHelpers.formatCompactTokens($0.tokens, unitStyle: unitStyle))") } ?? L("近 30 天无记录"))
                    .font(.caption).monospacedDigit().foregroundStyle(.secondary).lineLimit(1)
            }
            if !todayMode, !state.windows.isEmpty { QuotaAge(state: state) }
            if !todayMode, let badge = planBadgeText {
                Text(badge)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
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
            return state.provider == .deepseek ? L("DSH 本地") : L("本地日志")
        }
        return nil
    }

    private var activePercentageWindows: [QuotaWindowSnapshot] {
        appState.visibleQuotaWindows(state).filter { $0.usedPercent != nil }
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
                            Divider()
                                .frame(height: 48)
                        }
                    }
                }
                if rowIndex < rows.count - 1 {
                    Divider()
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
            // Past its reset, the value describes a window that no longer exists.
            let ended = window.resetsAt.map { $0 <= now } ?? false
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
                            .foregroundStyle(ended ? Color.secondary : UsagePalette.valueTint(usedPercent: used))
                        Text(valueMode.suffix)
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.secondary)
                    }
                    .lineLimit(1)
                    .minimumScaleFactor(0.84)
                    .layoutPriority(1)
                }

                QuotaProgressTrack(fraction: fraction, target: ended ? nil : expectedFrac, tint: ended ? .secondary : UsagePalette.progressTint(usedPercent: used))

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
        case ("gemini", "session"): L("Gemini 5 小时")
        case ("codex", "session"), ("claude", "session"): window.windowMinutes == 300 ? L("5 小时") : L("会话")
        case ("gemini", "weekly"): L("Gemini 周")
        case ("codex", "weekly"), ("claude", "weekly"): L("周额度")
        case ("3p", "session"): L("Claude / GPT 5 小时")
        case ("3p", "weekly"): L("Claude / GPT 周")
        case ("argon", "weekly"): L("Argon 周")
        case ("spark", "session"): "Spark"
        case ("spark", "weekly"): L("Spark 周")
        default: "\(window.poolText) · \(window.windowText)"
        }
    }

    @ViewBuilder
    private func timingLine(now: Date) -> some View {
        if let reset = window.resetsAt {
            let resetText = CompactCountdown.text(until: reset, from: now).map {
                window.windowMinutes == 300 ? L("重置 \(PulseDateHelpers.formatLocalClock(reset)) · \($0)")
                    : Localization.isEnglish ? L("\($0) 后重置") : L("重置 \($0)")
            } ?? L("已到重置时间，待确认")
            VStack(alignment: .leading, spacing: 2) {
                Label(resetText, systemImage: "clock")
                    .help(Localization.stamp(reset))
                if now < reset, let exhaustion = appState.forecast(window, now: now), exhaustion > now,
                   let duration = CompactCountdown.text(until: exhaustion, from: now) {
                    Label(L("估算 \(duration) 后用完"), systemImage: "hourglass")
                        .foregroundStyle(UsagePalette.warning)
                        .help(L("按本周期最近一小时内的有效采样估算，详见实时配额"))
                }
            }
            .font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
            .lineLimit(1).minimumScaleFactor(0.8)
        } else if window.provider == .antigravity {
            Label(L("暂无重置时间"), systemImage: "clock")
                .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
        }
    }

}

private struct LocalUsageGrid: View {
    let today: ProviderTodaySummary
    let currency: CurrencyCode
    let exchangeRate: Double?
    let unitStyle: TokenUnitStyle

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline) {
                Text(PulseDateHelpers.formatCompactTokens(today.totalTokens, unitStyle: unitStyle)).help(L("\(today.totalTokens.formatted()) Token"))
                Spacer(minLength: 8)
                let cost = today.estimateText(currency: currency, rate: exchangeRate)
                Text(cost).foregroundStyle(cost == EstimateText.unpriced ? AnyShapeStyle(.secondary) : AnyShapeStyle(PulseTheme.costGreen))
                    .help(cost == EstimateText.unpriced ? L("没有这个模型的价格") : L("按模型单价估算，不是实际扣费"))
            }
            .font(.title3.weight(.semibold))
            HStack {
                Text(L("\(today.eventCount) 次调用") + (today.inputTokens > 0 ? " · " + L("缓存命中 \(quotaPercentage(today.cacheHitRate * 100))") : ""))
                Spacer(minLength: 8)
                if let top = today.topModel, !top.isEmpty { Text(top).lineLimit(1).truncationMode(.middle).help(L("今日用得最多的模型")) }
            }
            .font(.caption).foregroundStyle(.secondary)
        }
        .monospacedDigit().lineLimit(1)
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
                Text(window.windowText)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if let today = todaySummary, today.totalTokens > 0 {
                VStack(alignment: .trailing, spacing: 2) {
                    Text(PulseDateHelpers.formatCompactTokens(today.totalTokens, unitStyle: unitStyle))
                        .font(.subheadline.monospacedDigit().weight(.medium))
                    Text(L("今日 Token"))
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
                let suffix = valueMode == .remaining ? valueMode.suffix : L("已消费")
                Text(L("超额消费"))
                    .foregroundStyle(.secondary)
                Spacer()
                Text(String(format: "$%.2f / $%.2f %@", shown, limit, suffix))
                    .fontWeight(.medium)
                    .monospacedDigit()
            } else if window.billingKind == "unbounded_spend", let used = window.billingUsed {
                Text(L("超额消费"))
                    .foregroundStyle(.secondary)
                Spacer()
                Text(String(format: L("$%.2f 已消费"), used))
                    .fontWeight(.medium)
                    .monospacedDigit()
            } else if let credits = window.creditsRemaining {
                let usd = window.creditsUSD ?? (credits * CodexQuotaMapper.flexCreditUSDRate)
                Text(L("可用积分"))
                    .foregroundStyle(.secondary)
                Spacer()
                Text(L("\(PulseDateHelpers.formatCurrency(usd, currency: currency, rateFromUSD: exchangeRate)) · \(Int(credits)) 积分"))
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
        let unavailable = !online ? L("未开启联网查询") : (state.windows.first?.sourceKind == "codex_wham_api" ? L("服务暂未提供卡数") : L("未同步"))
        let amount = count.map { L("\($0) 张") } ?? unavailable
        let details = dateLines(dates, unknown: unknown)
        let detailText = ([amount] + details).joined(separator: "\n")
        let isCached = state.hasRefreshIssue && count != nil
        return VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: compact ? 5 : 8) {
                Image(systemName: "ticket")
                    .foregroundStyle(expiring ? UsagePalette.warning : Color.secondary)
                Text(L("重置卡")).fontWeight(.medium).foregroundStyle(.secondary)
                Text(amount).fontWeight(.semibold)
                    .foregroundStyle(count == nil ? Color.secondary : Color.primary)
                    .monospacedDigit().fixedSize()
                if isCached { Text(L("上次同步")).foregroundStyle(.secondary).font(.caption2) }
                if compact {
                    Spacer(minLength: 2)
                } else if (count ?? 0) > 0 {
                    Divider().frame(height: 12).padding(.horizontal, 2)
                }
                if let next {
                    let exact = PulseDateHelpers.formatLocalClock(next, now: now)
                    let cd = CompactCountdown.text(until: next, from: now) ?? "<1m"
                    ViewThatFits(in: .horizontal) {
                        Text(L("最近到期 \(exact) · 剩 \(cd)"))
                        Text(L("\(exact) 到期"))
                        Text(L("剩 \(cd)"))
                    }
                    .foregroundStyle(expiring ? UsagePalette.warning : Color.secondary)
                    .monospacedDigit()
                } else if let count, count > 0 {
                    Text(L("到期时间未提供")).foregroundStyle(.secondary)
                }
                if !compact { Spacer(minLength: 4) }
                if !dates.isEmpty, let toggle {
                    Button(action: toggle) {
                        HStack(spacing: 3) {
                            Text(expanded ? L("收起") : L("到期明细"))
                            Image(systemName: expanded ? "chevron.up" : "chevron.down").font(.caption2)
                        }
                    }
                    .buttonStyle(.link)
                    .accessibilityLabel(expanded ? L("收起重置卡到期明细") : L("展开重置卡到期明细"))
                }
            }
            .lineLimit(1)
            .frame(maxWidth: .infinity, minHeight: compact ? 16 : 18)
            .accessibilityElement(children: .contain)
            .accessibilityLabel(L("重置卡"))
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
                        .background(PulseTheme.insetSurface, in: PulseTheme.concentricShape)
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
            return L("第 \(index + 1) 张 · \(stamp) 到期")
        }
        if unknown > 0 { lines.append(L("\(unknown) 张未提供到期时间")) }
        return lines
    }
}
