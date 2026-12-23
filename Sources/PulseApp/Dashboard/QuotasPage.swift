import AppKit
import PulseCore
import PulseMacServices
import SwiftUI

/// Official quotas, balances and manual budgets for every connected account.
extension DashboardView {
    // MARK: - Page 2: 实时配额

    var quotasPage: some View {
        VStack(alignment: .leading, spacing: 14) {
            GroupBox {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 10) {
                        Text(L("上游服务状态")).font(.headline)
                        if appState.serviceStatuses.isEmpty {
                            Text(L("尚未检测")).font(.caption).foregroundStyle(.secondary)
                        } else {
                            GlassEffectContainer(spacing: 6) {
                                HStack(spacing: 6) {
                                    ForEach(appState.serviceStatuses) { st in
                                        Button {
                                            if let url = URL(string: st.statusPageURL) {
                                                NSWorkspace.shared.open(url)
                                            }
                                        } label: {
                                            HStack(spacing: 5) {
                                                Circle().fill(serviceColor(st.status)).frame(width: 8, height: 8)
                                                Text(st.displayName).font(.caption)
                                            }
                                        }
                                        .buttonStyle(.glass)
                                        .controlSize(.small)
                                        .help(st.incidentTitle ?? st.statusPageURL)
                                    }
                                }
                            }
                        }
                        Spacer()
                        Button(L("检测状态")) {
                            Task { await appState.refreshServiceStatuses(force: true) }
                        }
                        .controlSize(.small)
                    }
                    Text(L("各组额度独立计算。进度条上的竖线表示按时间均匀使用时应在的位置。"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(6)
            }

            if appState.trackedUsageProviders.isEmpty {
                GroupBox {
                    ContentUnavailableView(
                        L("还没有追踪工具"),
                        systemImage: "gauge.with.dots.needle.50percent",
                        description: Text(L("在设置的菜单栏页面选择要追踪的工具。"))
                    )
                    .frame(maxWidth: .infinity, minHeight: 180)
                }
            }

            ForEach(appState.visibleQuotaProviders) { pid in
                if pid == .codex && !appState.codexDirectory.accounts.isEmpty {
                    codexAccountsCard
                } else if let state = appState.quotaStates[pid] {
                    providerQuotaCard(state)
                }
            }

            if appState.preferences.trackedProviders.contains(.deepseek) {
                meteredUsageCard(.deepseek)
            }
        }
    }

    var codexAccountsCard: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    ProviderIconView(provider: .codex, size: 19, colored: true)
                    Text("Codex").font(.headline)
                    Text(L("\(appState.codexDirectory.accounts.count) 个账号"))
                        .font(.caption.weight(.medium)).foregroundStyle(.secondary)
                    Spacer(minLength: 4)
                    CodexAccountPicker(appState: appState)
                    refreshQuotaButton(.codex)
                }
                ForEach(appState.codexDirectory.accounts) { account in
                    if let state = appState.codexStates[account.id] {
                        Divider()
                        VStack(alignment: .leading, spacing: 10) {
                            codexAccountIdentity(account, state: state)
                            codexAccountQuota(account, state: state)
                        }
                    }
                }
            }
            .padding(6)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .contextMenu {
            Button(L("刷新 Codex 额度")) { Task { await appState.refreshProvider(.codex) } }
            Button(L("查看 Codex 用量")) {
                appState.clearDrilldown()
                appState.selectedProviderFilter = .codex
                ui.activePage = .overview
                Task { await appState.reloadReports(refreshData: false) }
            }
        }
    }

    func codexAccountIdentity(_ account: CodexAccount, state: ProviderQuotaState) -> some View {
        let pinned = appState.preferences.codexMenuPin == account.id
        return HStack(spacing: 8) {
            CodexAvatar(account: account, title: appState.codexName(account))
            CodexAccountName(appState: appState, account: account).layoutPriority(1)
            if let plan = state.windows.compactMap(\.planName).first {
                Text(plan).font(.caption.weight(.medium)).foregroundStyle(.secondary).fixedSize()
            }
            Text(account.address).font(.caption).foregroundStyle(.secondary)
                .lineLimit(1).truncationMode(.middle).help(account.address).textSelection(.enabled)
            Spacer(minLength: 6)
            QuotaAge(state: state)
            Button(pinned ? L("恢复自动跟随") : L("固定到菜单栏"), systemImage: pinned ? "pin.slash" : "pin") {
                appState.selectCodexAccount(pinned ? nil : account.id)
            }
            .labelStyle(.iconOnly).buttonStyle(.borderless)
            .help(pinned ? L("菜单栏恢复自动跟随当前账号") : L("菜单栏固定显示这个账号"))
            CodexNoteButton(appState: appState, account: account)
        }
    }

    func codexAccountQuota(_ account: CodexAccount, state: ProviderQuotaState) -> some View {
        let windows = appState.visibleQuotaWindows(state)
        let expanded = ui.codexExpandedResets.contains(account.id)
        return VStack(alignment: .leading, spacing: 7) {
            if let message = state.health.errorText ?? (windows.isEmpty ? L("尚无额度记录") : nil) {
                Text(message).font(.caption).foregroundStyle(PulseTheme.warmAmber).textSelection(.enabled)
            }
            ForEach(Array(windows.quotaRows.enumerated()), id: \.offset) { _, row in
                if row.count == 2 {
                    EqualCardPair {
                        quotaWindowTile(row[0])
                        quotaWindowTile(row[1])
                    }
                } else if let only = row.first {
                    quotaWindowTile(only)
                }
            }
            ResetCardsRow(state: state, online: appState.preferences.codexOnlineOptIn, expanded: expanded, toggle: {
                if expanded { ui.codexExpandedResets.remove(account.id) }
                else { ui.codexExpandedResets.insert(account.id) }
            })
            .padding(.horizontal, 6)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    func providerQuotaCard(_ state: ProviderQuotaState) -> some View {
        let pid = state.provider
        let windows = appState.visibleQuotaWindows(state)
        let pending = state.requiresConfirmation(at: Date()) && !windows.isEmpty
        return GroupBox {
            VStack(alignment: .leading, spacing: 11) {
                HStack(spacing: 8) {
                    ProviderIconView(provider: pid, size: 19, colored: true)
                    Text(pid.displayName).font(.headline)
                    if let plan = state.windows.compactMap(\.planName).first {
                        Text(plan).font(.caption2.weight(.medium))
                            .padding(.horizontal, 7).padding(.vertical, 2)
                            .background(PulseTheme.insetSurface, in: Capsule())
                    }
                    QuotaKindTag(state)
                    Text(state.health.sourceText).font(.caption).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle).help(state.health.sourceText)
                    Spacer(minLength: 6)
                    if windows.isEmpty || (state.health.status != .normal && state.health.status != .stale) {
                        let local = windows.isEmpty && state.health.status == .normal
                        Label(local ? L("本地用量") : state.health.status.localizedLabel, systemImage: state.health.status.symbolName)
                            .font(.caption).foregroundStyle(local ? Color.secondary : PulseTheme.warmAmber)
                    }
                    if !windows.isEmpty { QuotaAge(state: state) }
                    refreshQuotaButton(pid)
                }
                if pending || state.hasRefreshIssue {
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text(state.health.errorText ?? (windows.isEmpty ? L("等待连接") : L("窗口已到重置时间，等待刷新确认")))
                            .font(.caption).foregroundStyle(PulseTheme.warmAmber).textSelection(.enabled)
                        if pid == .claude && !appState.preferences.claudeOnlineOptIn {
                            Button(L("设置在线查询…")) { appState.settingsDestination = .sources; openSettings() }
                                .buttonStyle(.link).font(.caption)
                        }
                    }
                }
                if windows.isEmpty {
                    HStack(spacing: 12) {
                        if appState.hasValidData(for: pid) {
                            localUsageStats(pid)
                            usageLink(pid)
                        } else {
                            Text(L("暂无配额或用量记录")).font(.caption).foregroundStyle(.secondary)
                            Spacer()
                        }
                        Button(L("设置数据源")) { appState.settingsDestination = .sources; openSettings() }
                            .controlSize(.small)
                    }
                } else if pid == .customCredits {
                    GatewayRows(windows: windows, compact: false)
                } else {
                    ForEach(Array(windows.quotaRows.enumerated()), id: \.offset) { _, row in
                        if row.count == 2 {
                            EqualCardPair {
                                quotaWindowTile(row[0])
                                quotaWindowTile(row[1])
                            }
                        } else if let only = row.first {
                            quotaWindowTile(only)
                        }
                    }
                    if pid == .codex || state.resetCardWindow != nil {
                        HStack(spacing: 12) {
                            ResetCardsRow(state: state, online: appState.preferences.codexOnlineOptIn,
                                          expanded: ui.showResetDetails, toggle: { ui.showResetDetails.toggle() })
                            if pid == .codex && state.resetCardWindow == nil {
                                Button(L("查询设置")) { appState.settingsDestination = .sources; openSettings() }
                                    .font(.caption).buttonStyle(.link)
                                    .help(state.health.detailText ?? L("在数据源中管理 Codex 只读查询"))
                            }
                        }.padding(.horizontal, 6)
                    }
                }
            }
            .padding(6)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .contextMenu {
            Button(L("刷新 \(pid.displayName)")) { Task { await appState.refreshProvider(pid) } }
            Button(L("查看用量统计")) {
                appState.clearDrilldown()
                appState.selectedProviderFilter = pid
                ui.activePage = .overview
                Task { await appState.reloadReports(refreshData: false) }
            }
            Button(L("设置数据源…")) {
                appState.settingsDestination = .sources
                openSettings()
            }
        }
    }

    func refreshQuotaButton(_ pid: ProviderID) -> some View {
        let busy = appState.refreshingProviders.contains(pid)
        return Button(busy ? L("刷新中…") : L("刷新")) { Task { await appState.refreshProvider(pid) } }
            .controlSize(.small)
            .disabled(appState.isRefreshing || busy)
            .accessibilityLabel(L("刷新 \(pid.displayName)"))
    }

    func localUsageStats(_ pid: ProviderID) -> some View {
        let today = appState.todaySummary.byProvider[pid]
        let recent = appState.recent30dByProvider[pid]
        let unit = appState.preferences.tokenUnitStyle
        let currency = appState.preferences.currency
        let price = today?.estimateText(currency: currency, rate: appState.exchangeRates[currency]) ?? "—"
        return HStack(spacing: 10) {
            usageStat(value: today.map { PulseDateHelpers.formatCompactTokens($0.totalTokens, unitStyle: unit) } ?? "—", label: L("今日 Token"))
            Divider().frame(height: 30)
            usageStat(value: price, label: L("今日 API 估算"))
            Divider().frame(height: 30)
            usageStat(value: recent.map { PulseDateHelpers.formatCompactTokens($0.tokens, unitStyle: unit) } ?? "—", label: recent.map { L("近 30 天 · \($0.sessions) 个会话") } ?? L("近 30 天无记录"))
        }
    }

    private func usageStat(value: String, label: String) -> some View {
        VStack(spacing: 2) {
            Text(value).font(.title3.weight(.semibold)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.75)
            Text(label).font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 6)
    }

    func usageLink(_ pid: ProviderID) -> some View {
        Button(L("查看用量 →")) {
            appState.clearDrilldown()
            appState.selectedProviderFilter = pid
            ui.activePage = .overview
            Task { await appState.reloadReports(refreshData: false) }
        }.buttonStyle(.link).font(.caption)
    }

    func meteredUsageCard(_ pid: ProviderID) -> some View {
        GroupBox {
            HStack(spacing: 18) {
                HStack(spacing: 8) {
                    ProviderIconView(provider: pid, size: 19, colored: true)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(pid.displayName).font(.headline)
                        Text(L("按量计费 · 本地用量")).font(.caption).foregroundStyle(.secondary)
                    }
                }.help(appState.quotaStates[pid]?.health.sourceText ?? pid.displayName)
                if let balance = appState.quotaStates[pid]?.windows.first(where: { $0.windowId == "balance" }), let left = balance.creditsRemaining {
                    usageStat(value: balanceText(balance, left), label: L("账户余额"))
                        .help(L("服务商返回的实际余额，记录于 \(PulseDateHelpers.formatLocalClock(balance.capturedAt))"))
                }
                localUsageStats(pid)
                usageLink(pid)
                refreshQuotaButton(pid)
            }
            .padding(6)
        }
        .contextMenu {
            Button(L("刷新 \(pid.displayName)")) { Task { await appState.refreshProvider(pid) } }
            Button(L("查看用量")) {
                appState.clearDrilldown()
                appState.selectedProviderFilter = pid
                ui.activePage = .overview
                Task { await appState.reloadReports(refreshData: false) }
            }
        }
    }

    /// The amount with its own currency. Balances are never converted, because that is what the account holds.
    private func balanceText(_ w: QuotaWindowSnapshot, _ amount: Double) -> String {
        let symbol = switch w.billingCurrency { case "CNY": "¥"; case "USD": "$"; default: "" }
        return symbol + String(format: "%.2f", amount)
    }

    func quotaWindowTile(_ w: QuotaWindowSnapshot) -> some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            quotaContent(w, now: context.date)
        }
    }

    func quotaContent(_ w: QuotaWindowSnapshot, now: Date) -> some View {
        let remainingMode = appState.preferences.valueMode == .remaining
        let period = w.windowMinutes == 300 ? L("5 小时") : (w.windowMinutes == 10_080 ? L("周额度") : w.windowText)
        let title = w.poolId == "codex" && w.provider == .codex ? period : "\(w.poolText) · \(period)"
        // Past its reset, the value describes a window that no longer exists.
        let ended = w.resetsAt.map { $0 <= now } ?? false
        return VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(title).font(.callout.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.85).help(title)
                if let rem = w.remainingPercent {
                    let badge = PulseTheme.quotaStatusBadge(remainingPercent: rem, isAtRisk: appState.forecast(w, now: now) != nil)
                    if badge.text != L("充裕") && !ended {
                        Text(badge.text)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(badge.color)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(badge.color.opacity(0.14), in: Capsule())
                    }
                }
                Spacer(minLength: 2)
                if let rem = w.remainingPercent {
                    let value = remainingMode ? rem : 100 - rem
                    HStack(alignment: .firstTextBaseline, spacing: 3) {
                        Text(quotaPercentage(value))
                            .font(.title2.weight(.bold).monospacedDigit())
                            .fontDesign(.rounded)
                            .foregroundStyle(ended ? Color.secondary : UsagePalette.valueTint(usedPercent: 100 - rem))
                        Text((remainingMode ? UsageValueMode.remaining : .used).suffix)
                            .font(.caption2).foregroundStyle(.secondary)
                    }.fixedSize()
                } else if let credit = w.creditsRemaining {
                    Text(balanceText(w, credit))
                        .font(.title2.weight(.bold).monospacedDigit())
                        .fontDesign(.rounded)
                }
            }
            if let used = w.usedPercent {
                QuotaProgressTrack(
                    fraction: (remainingMode ? 100 - used : used) / 100,
                    target: ended ? nil : w.expectedUsedFraction(at: now).map { remainingMode ? 1 - $0 : $0 },
                    tint: ended ? .secondary : UsagePalette.progressTint(usedPercent: used)
                )
            }
            HStack(spacing: 6) {
                if let reset = w.resetsAt {
                    if reset > now {
                        let clock = PulseDateHelpers.formatLocalClock(reset)
                        Label(CompactCountdown.text(until: reset, from: now).map { L("\($0) 后 · \(clock) 重置") } ?? L("\(clock) 重置"), systemImage: "clock")
                            .help(Localization.stamp(reset))
                    } else {
                        Label(L("已到重置时间，待确认"), systemImage: "clock.arrow.circlepath")
                    }
                } else if w.usedPercent != nil {
                    Label(w.sourceKind == "claude_desktop_history" ? L("桌面版记录不含重置时间") : L("暂无重置时间"), systemImage: "clock")
                }
                Spacer(minLength: 0)
                if let exhaust = appState.forecast(w, now: now), let reset = w.resetsAt, exhaust < reset {
                    Label(L("估算 \(CompactCountdown.text(until: exhaust, from: now) ?? L("很快")) 用完"), systemImage: "hourglass")
                        .foregroundStyle(PulseTheme.warmAmber)
                } else if w.usedPercent == nil {
                    Text(PulseTheme.localizedQuotaSource(w.sourceKind))
                }
            }
            .lineLimit(1)
            .minimumScaleFactor(0.85)
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
            if let used = w.usedPercent, used > 0, used < 100, let pace = appState.pace(w, now: now), pace.pointsPerHour > 0 {
                Text(L("近 \(Int(pace.span / 60)) 分钟每小时消耗 \(pace.pointsPerHour.formatted(.number.precision(.fractionLength(0...1))))%")
                     + (pace.exhaustion(at: now) == nil ? L("，按此速度可用到重置") : ""))
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.85)
                    .help(L("按同一账号、同一周期内 \(pace.samples) 次在线采样的首末差值估算，仅供参考"))
            }
        }
        .padding(.vertical, 11)
        .padding(.horizontal, 13)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(PulseTheme.insetSurface, in: PulseTheme.concentricShape)
        .help(L("来源：\(PulseTheme.localizedQuotaSource(w.sourceKind)) · 记录于 \(PulseDateHelpers.formatLocalClock(w.capturedAt))"))
    }
}
