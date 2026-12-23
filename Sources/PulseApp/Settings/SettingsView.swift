import AppKit
import PulseCore
import PulseMacServices
import SwiftUI
import UniformTypeIdentifiers

enum SettingsSection: String, CaseIterable, Identifiable {
    case general
    case menuBar
    case sources
    case pricing
    case alerts
    case updates
    case about

    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: L("通用")
        case .menuBar: L("菜单栏")
        case .sources: L("数据源")
        case .pricing: L("模型价格")
        case .alerts: L("提醒")
        case .updates: L("软件更新")
        case .about: L("关于与致谢")
        }
    }

    var symbolName: String {
        switch self {
        case .general: "gearshape"
        case .menuBar: "menubar.rectangle"
        case .sources: "externaldrive.connected.to.line.below"
        case .pricing: "dollarsign.circle"
        case .alerts: "bell"
        case .updates: "arrow.triangle.2.circlepath"
        case .about: "info.circle"
        }
    }
}

@MainActor
@Observable
final class SettingsUIState {
    var selectedSection: SettingsSection = .general
    var newModel = ""
    var priceDate = Date()
    var newInput = ""
    var newOutput = ""
    var newCacheRead = ""
    var newSource = ""
    var pricingSearchQuery = ""
    var isSyncingPricing = false
    var isSyncingRates = false
    var testNotice: String?
    var apiKeyRows: [String: APIKeyRowState] = [:]

    func apiKeyRow(for account: String, saved: @autoclosure () -> Bool) -> APIKeyRowState {
        if let existing = apiKeyRows[account] {
            return existing
        }
        let created = APIKeyRowState(saved: saved())
        apiKeyRows[account] = created
        return created
    }
}

/// Follows only the values that its own page shows. With all pages in one body, each refresh built the whole window
/// again, and SwiftUI kept a little more memory every time.
private struct SettingsPage<Content: View>: View {
    @ViewBuilder let content: () -> Content
    var body: some View { content() }
}

struct SettingsView: View {
    @Bindable var appState: PulseAppState
    @Bindable var ui: SettingsUIState

    var body: some View {
        TabView(selection: $ui.selectedSection) {
            Tab(SettingsSection.general.title, systemImage: SettingsSection.general.symbolName, value: .general) {
                SettingsPage { generalTab }
            }
            Tab(SettingsSection.menuBar.title, systemImage: SettingsSection.menuBar.symbolName, value: .menuBar) {
                SettingsPage { menuBarTab }
            }
            Tab(SettingsSection.sources.title, systemImage: SettingsSection.sources.symbolName, value: .sources) {
                SettingsPage { sourcesTab }
            }
            Tab(SettingsSection.pricing.title, systemImage: SettingsSection.pricing.symbolName, value: .pricing) {
                SettingsPage { pricingTab }
            }
            Tab(SettingsSection.alerts.title, systemImage: SettingsSection.alerts.symbolName, value: .alerts) {
                SettingsPage { alertsTab }
            }
            Tab(SettingsSection.updates.title, systemImage: SettingsSection.updates.symbolName, value: .updates) {
                SettingsPage { updatesTab }
            }
            Tab(SettingsSection.about.title, systemImage: SettingsSection.about.symbolName, value: .about) {
                SettingsPage { aboutTab }
            }
        }
    }

    // MARK: - 通用

    private var generalTab: some View {
        Form {
            Section(L("运行与刷新")) {
                Toggle(L("开机时自动启动 Pulse"), isOn: Binding(
                    get: { appState.launchAtLoginEnabled },
                    set: { appState.setLaunchAtLogin($0) }
                ))
                if appState.launchAtLoginRequiresApproval {
                    Text(L("请在系统设置 → 通用 → 登录项 中允许 Pulse 后台运行。"))
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
                Picker(L("后台刷新间隔"), selection: $appState.preferences.refreshIntervalSeconds) {
                    Text(L("1 分钟（推荐）")).tag(60.0)
                    Text(L("2 分钟")).tag(120.0)
                    Text(L("5 分钟")).tag(300.0)
                    Text(L("15 分钟")).tag(900.0)
                    Text(L("30 分钟")).tag(1800.0)
                    Text(L("1 小时")).tag(3600.0)
                }
                .onChange(of: appState.preferences.refreshIntervalSeconds) { _, _ in
                    appState.restartCadenceLoop()
                }
                Toggle(L("系统睡眠唤醒后立即刷新"), isOn: $appState.preferences.wakeRefreshEnabled)
            }
            Section(L("外观与显示格式")) {
                // Named in both languages so that it can be found from either one.
                Picker("语言 / Language", selection: Binding(
                    get: { appState.preferences.language },
                    set: { appState.setLanguage($0) }
                )) {
                    ForEach(AppLanguage.allCases) { Text($0.label).tag($0) }
                }
                Picker(L("外观模式"), selection: $appState.preferences.appearanceMode) {
                    ForEach(AppAppearanceMode.allCases) { m in
                        Text(m.localizedLabel).tag(m)
                    }
                }
                .onChange(of: appState.preferences.appearanceMode) { _, _ in
                    appState.applyAppearance()
                }
                Picker(L("Token 数字单位"), selection: $appState.preferences.tokenUnitStyle) {
                    ForEach(TokenUnitStyle.allCases) { s in
                        Text(s.localizedLabel).tag(s)
                    }
                }
                .onChange(of: appState.preferences.tokenUnitStyle) { _, _ in
                    appState.triggerWidgetSnapshotRefresh()
                }
                HStack {
                    Picker(L("估值币种"), selection: $appState.preferences.currency) {
                        ForEach(CurrencyCode.allCases) { c in
                            Text("\(c.rawValue) (\(c.symbol))").tag(c)
                        }
                    }
                    .onChange(of: appState.preferences.currency) { _, _ in
                        appState.triggerWidgetSnapshotRefresh()
                    }
                    Button(ui.isSyncingRates ? L("同步中…") : L("同步汇率")) {
                        ui.isSyncingRates = true
                        Task {
                            await appState.syncExchangeRates()
                            ui.isSyncingRates = false
                        }
                    }
                    .controlSize(.small)
                    .disabled(ui.isSyncingRates)
                }
                if let cny = appState.exchangeRates[.CNY] {
                    Text(String(format: L("当前参考汇率：1 USD ≈ ¥%.3f"), cny))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            Section(L("与其他应用共享")) {
                Toggle(L("导出只读 usage.json（不含密钥与对话内容）"), isOn: Binding(
                    get: { appState.preferences.sharingEnabled },
                    set: { appState.setSharingEnabled($0) }
                ))
                if appState.preferences.sharingEnabled {
                    HStack {
                        Text(UsageSharingExporter.defaultURL().path)
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer()
                        Button(L("在访达中显示")) {
                            NSWorkspace.shared.activateFileViewerSelecting([UsageSharingExporter.defaultURL()])
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    // MARK: - 菜单栏（图标 + 多指标勾选 + 顺序调整）

    private var menuBarTab: some View {
        Form {
            Section(L("菜单栏实时预览")) {
                menuBarLivePreview
            }
            Section(L("外观与数值")) {
                Picker(L("菜单栏样式"), selection: $appState.preferences.displayStyle) {
                    ForEach(MenuBarDisplayStyle.allCases) { style in
                        Text(style.label).tag(style)
                    }
                }
                if appState.preferences.displayStyle == .iconOnly {
                    Picker(L("图标样式"), selection: $appState.preferences.menuBarSymbol) {
                        ForEach(MenuBarSymbol.allCases, id: \.self) { Label($0.title, systemImage: $0.rawValue).tag($0) }
                    }
                } else {
                    Picker(L("平台标识"), selection: $appState.preferences.menuBarIconStyle) {
                        ForEach(MenuBarIconStyle.allCases, id: \.self) { Text($0.title).tag($0) }
                    }.pickerStyle(.segmented)
                }
                if appState.preferences.displayStyle == .withTodayStats {
                    Picker(L("今日用量"), selection: $appState.preferences.menuBarTodayStats) {
                        ForEach(MenuBarTodayStats.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                }
                Picker(L("百分比口径"), selection: $appState.preferences.valueMode) {
                    ForEach(UsageValueMode.allCases) { mode in
                        Text(mode.label).tag(mode)
                    }
                }
                .onChange(of: appState.preferences.valueMode) { _, _ in
                    appState.triggerWidgetSnapshotRefresh()
                }
                if appState.preferences.displayStyle != .iconOnly {
                    Picker(L("显示密度"), selection: $appState.preferences.menuBarDensity) {
                        ForEach(MenuBarDensity.allCases, id: \.self) { Text($0.title).tag($0) }
                    }.pickerStyle(.segmented)
                    Toggle(L("显示 Codex 账号名称"), isOn: $appState.preferences.showMenuBarAccount)
                        .help(L("多账号时在图标旁显示简称，各档分别记住选择。悬停可查看完整名称。"))
                    if appState.preferences.menuBarDensity == .standard {
                        Toggle(L("紧凑间距"), isOn: $appState.preferences.compactMenuBar)
                    } else {
                        Text(appState.preferences.menuBarDensity == .minimal
                             ? L("极简省略百分号。小圆点表示预计在重置前用尽，悬停查看详情。")
                             : L("精简保留百分号。小圆点表示预计在重置前用尽，悬停查看详情。"))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            if appState.codexDirectory.accounts.count > 1, appState.preferences.displayStyle != .iconOnly {
                Section(L("Codex 账号")) {
                    Toggle(L("跟随当前账号"), isOn: Binding(get: { appState.menuBarCodexAccounts.isEmpty }, set: { follow in
                        appState.preferences.menuBarAccounts = follow ? [] : [appState.menuCodexID].compactMap { $0 }
                    }))
                    if !appState.menuBarCodexAccounts.isEmpty {
                        ForEach(appState.codexDirectory.accounts) { account in
                            let shown = appState.menuBarCodexAccounts.contains { $0.id == account.id }
                            Toggle(appState.codexName(account), isOn: Binding(get: { shown }, set: { appState.setMenuBarAccount(account.id, shown: $0) }))
                                .toggleStyle(.checkbox)
                        }
                    }
                    Text(L("关闭后可以同时显示多个账号的额度。用量记录不区分账号，今日 Token 只显示一次。")).font(.caption).foregroundStyle(.secondary)
                }
            }
            let cards = appState.trackedQuotaProviders
            if cards.count > 1 {
                Section(L("额度卡片排序")) {
                    ForEach(cards) { pid in
                        HStack {
                            DragHandle()
                            Text(pid.displayName)
                            Spacer()
                            Button { appState.moveQuotaProvider(pid, direction: -1) } label: {
                                Label(L("上移"), systemImage: "arrow.up")
                            }.disabled(pid == cards.first)
                            Button { appState.moveQuotaProvider(pid, direction: 1) } label: {
                                Label(L("下移"), systemImage: "arrow.down")
                            }.disabled(pid == cards.last)
                        }.labelStyle(.iconOnly).buttonStyle(.borderless)
                        .reorderable(pid.rawValue) { appState.moveProvider(ProviderID(rawValue: $0), to: pid) }
                    }
                    Text(L("拖动或用箭头调整。浮窗、实时配额与平台列表共用此顺序。")).font(.caption).foregroundStyle(.secondary)
                }
            }
            let indexedOrder = Array(appState.preferences.providerOrder.enumerated()).filter { $0.element != .doubao }
            let detected = indexedOrder.filter { appState.hasValidData(for: $0.element) }
            let others = indexedOrder.filter { !appState.hasValidData(for: $0.element) }
            if !detected.isEmpty {
                Section(L("已检测到数据的平台")) {
                    ForEach(detected, id: \.element.id) { idx, pid in
                        providerRow(idx: idx, pid: pid)
                    }
                }
            }
            if !others.isEmpty {
                Section(L("其他支持的平台")) {
                    ForEach(others, id: \.element.id) { idx, pid in
                        providerRow(idx: idx, pid: pid)
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    private var menuBarLivePreview: some View {
        let presentation = MenuBarPresentation(appState: appState)
        return ScrollView(.horizontal) {
            if let image = presentation.image() {
                Image(nsImage: image)
                    .renderingMode(.template)
                    .fixedSize()
                    .padding(.horizontal)
                    .padding(.vertical, 6)
                    .background(PulseTheme.insetSurface, in: Capsule())
                    .help(presentation.accessibilitySummary())
                    .accessibilityLabel(presentation.accessibilitySummary())
            }
        }
        .defaultScrollAnchor(.center, for: .alignment)
        .padding(.vertical, 4)
    }

    @ViewBuilder
    private func providerRow(idx: Int, pid: ProviderID) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                DragHandle()
                ProviderIconView(provider: pid, size: 16)
                Text(pid.displayName)
                    .font(.subheadline.weight(.medium))
                if let st = appState.quotaStates[pid] {
                    Text(st.health.status.localizedLabel)
                        .font(.caption2)
                        .foregroundStyle(st.health.status == .normal ? Color.green : Color.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(PulseTheme.insetSurface, in: Capsule())
                }
                Spacer()
                Button { appState.moveProvider(from: idx, direction: -1) } label: {
                    Image(systemName: "arrow.up").font(.caption)
                }
                .buttonStyle(.borderless)
                .disabled(idx == 0)
                Button { appState.moveProvider(from: idx, direction: 1) } label: {
                    Image(systemName: "arrow.down").font(.caption)
                }
                .buttonStyle(.borderless)
                .disabled(idx == appState.preferences.providerOrder.count - 1)

                Toggle(L("追踪"), isOn: Binding(
                    get: { appState.preferences.trackedProviders.contains(pid) },
                    set: { appState.setProviderTracked(pid, enabled: $0) }
                ))
                .toggleStyle(.checkbox)

                Toggle(L("常显"), isOn: Binding(
                    get: { appState.preferences.menuBarVisibleProviders.contains(pid) },
                    set: { on in
                        if on {
                            if !appState.preferences.menuBarVisibleProviders.contains(pid) {
                                appState.preferences.menuBarVisibleProviders.append(pid)
                            }
                        } else {
                            appState.preferences.menuBarVisibleProviders.removeAll { $0 == pid }
                        }
                    }
                ))
                .toggleStyle(.checkbox)
            }
            .reorderable(pid.rawValue) { appState.moveProvider(ProviderID(rawValue: $0), to: pid) }

            if appState.preferences.trackedProviders.contains(pid), let state = appState.quotaStates[pid] {
                HStack {
                    Text(state.health.sourceText).lineLimit(1)
                    Spacer()
                    Button(L("单独刷新")) { Task { await appState.refreshProvider(pid) } }
                        .disabled(appState.isRefreshing)
                }
                .font(.caption).foregroundStyle(.secondary).padding(.leading, 24)
            }
            // Per-provider multi-metric menu bar checkboxes
            let chosen = appState.preferences.menuBarMetricSelections[pid] ?? MenuBarMetricID.defaults(for: pid)
            let selectable = MenuBarMetricID.selectableMetrics(for: pid)
            // The chosen ones come first, in the order in which the menu bar shows them.
            let metrics = chosen.filter(selectable.contains) + selectable.filter { !chosen.contains($0) }
            if appState.preferences.menuBarVisibleProviders.contains(pid) && !metrics.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(metrics) { metric in
                            let isOn = chosen.contains(metric)
                            Toggle(metric.localizedTitle, isOn: Binding(
                                get: { isOn },
                                set: { _ in appState.toggleMenuBarMetric(metric, for: pid) }
                            ))
                            .toggleStyle(.checkbox)
                            .controlSize(.small)
                            .reorderable("\(pid.rawValue)/\(metric.rawValue)") { dropped in
                                let parts = dropped.split(separator: "/").map(String.init)
                                guard parts.count == 2, parts[0] == pid.rawValue, let moved = MenuBarMetricID(rawValue: parts[1]) else { return }
                                appState.moveMenuBarMetric(moved, to: metric, for: pid)
                            }
                            .contextMenu {
                                if let index = chosen.firstIndex(of: metric) {
                                    Button(L("前移")) { appState.moveMenuBarMetric(metric, to: chosen[index - 1], for: pid) }.disabled(index == 0)
                                    Button(L("后移")) { appState.moveMenuBarMetric(metric, to: chosen[index + 1], for: pid) }.disabled(index == chosen.count - 1)
                                }
                            }
                        }
                    }
                }
                .padding(.leading, 24)
            }
        }
        .padding(.vertical, 2)
    }

    // MARK: - 数据源

    private var sourcesTab: some View {
        Form {
            Section(L("自动读取本机已登录会话（只读）")) {
                Toggle(L("自动复用 Codex / Antigravity / Claude 本机凭据"), isOn: $appState.preferences.autoAuthEnabled)
                    .onChange(of: appState.preferences.autoAuthEnabled) { _, _ in
                        appState.codexLoginChanged(force: true)
                        Task { await appState.refreshAll(force: true) }
                    }
                HStack {
                    Text(L("已索引 \(appState.dbEventCount) 条事件 · \(appState.dbCursorCount) 个文件游标"))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button(appState.isRefreshing ? L("扫描中…") : L("立即重新扫描")) {
                        Task { await appState.refreshAll(force: true) }
                    }
                    .controlSize(.small)
                    .disabled(appState.isRefreshing)
                }
                Text(L("开启后可读取已登录工具的凭据，向对应平台查询额度。关闭后仍可使用手动配置的凭据。"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section("Codex") {
                CodexAccountSettings(appState: appState)
                LabeledContent(L("本地会话日志"), value: "~/.codex/sessions & archived_sessions" + L("（增量只读）"))
                Toggle(L("只读查询实时额度与重置卡"), isOn: $appState.preferences.codexOnlineOptIn)
                    .onChange(of: appState.preferences.codexOnlineOptIn) { _, _ in
                        appState.codexLoginChanged(force: true)
                    }
                Text(L("逐个账号只读查询可用张数和到期时间。Pulse 不会兑换重置卡。"))
                    .font(.caption).foregroundStyle(.secondary)
                if appState.preferences.codexOnlineOptIn {
                    APIKeyRow(label: L("Access Token（可选）"), account: "codex.oauth.accessToken", appState: appState, row: ui.apiKeyRow(for: "codex.oauth.accessToken", saved: appState.keychain.readSecret(account: "codex.oauth.accessToken") != nil))
                    APIKeyRow(label: L("Account ID（可选）"), account: "codex.oauth.accountId", appState: appState, row: ui.apiKeyRow(for: "codex.oauth.accountId", saved: appState.keychain.readSecret(account: "codex.oauth.accountId") != nil))
                }
            }
            Section("Claude Code") {
                LabeledContent(L("状态"), value: appState.quotaStates[.claude]?.health.sourceText ?? L("未连接"))
                if let message = appState.quotaStates[.claude]?.health.errorText, !message.isEmpty {
                    Text(message).font(.caption).foregroundStyle(.secondary)
                }
                LabeledContent(L("本地会话日志"), value: "~/.claude/projects & CLAUDE_CONFIG_DIR" + L("（增量只读）"))
                LabeledContent("Claude Code StatusLine") {
                    Text(ClaudeStatusLine.windows(home: FileManager.default.homeDirectoryForCurrentUser, now: Date()).isEmpty
                         ? L("等待有效额度") : L("已收到额度"))
                }
                Text(L("Claude Code 状态栏命令（仅在终端中使用 Claude Code 时更新）")).font(.caption)
                Text("/Applications/Pulse.app/Contents/MacOS/Pulse --claude-statusline")
                    .font(.caption.monospaced()).textSelection(.enabled)
                Toggle(L("读取 Claude Code 和 Desktop 本地额度缓存"), isOn: $appState.preferences.claudeReadUsageCache)
                    .onChange(of: appState.preferences.claudeReadUsageCache) { _, _ in
                        Task { await appState.refreshProvider(.claude) }
                    }
                Text(L("只读取账号匹配的 CLI 缓存或组织匹配的桌面版额度记录。桌面版不定时写入，两次之间可能相隔数小时，超过 30 分钟会标为非实时。"))
                    .font(.caption).foregroundStyle(.secondary)
                Toggle(L("允许 Claude 在线额度查询"), isOn: $appState.preferences.claudeOnlineOptIn)
                    .disabled(!appState.preferences.autoAuthEnabled)
                    .onChange(of: appState.preferences.claudeOnlineOptIn) { _, _ in
                        Task { await appState.refreshProvider(.claude) }
                    }
                Text(L("开启后约每分钟更新一次，是最及时的来源。默认关闭。关闭时仅读取本地数据，不读取 Claude 登录凭据，不发送额度请求。开启后需同时允许上方的凭据复用。"))
                    .font(.caption).foregroundStyle(.secondary)
                Toggle(L("检测 Claude Desktop 内置 Claude Code"), isOn: $appState.preferences.claudeDetectDesktop)
                    .onChange(of: appState.preferences.claudeDetectDesktop) { _, _ in
                        Task { await appState.refreshProvider(.claude) }
                    }
                Text(L("仅检查 Claude Desktop 是否安装及会话元数据中的 cliSessionId，用于定位日志，不读取登录凭据或对话内容。"))
                    .font(.caption).foregroundStyle(.secondary)
                ForEach(appState.preferences.claudeExtraLogRoots, id: \.self) { root in
                    HStack {
                        Text(root).lineLimit(1).truncationMode(.middle).font(.caption.monospaced())
                        Spacer()
                        Button(L("移除")) {
                            appState.preferences.claudeExtraLogRoots.removeAll { $0 == root }
                            Task { await appState.refreshProvider(.claude) }
                        }
                        .controlSize(.small)
                    }
                }
                Button(L("添加日志目录…")) { chooseClaudeLogRoot() }
                Text(L("本地日志只用于 Token、模型、会话、缓存与估算费用统计；5 小时 / 周额度仅来自 Claude 官方额度接口，不会用本地数据推算。"))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section(L("Antigravity 额度显示")) {
                ForEach(["gemini", "argon", "3p"], id: \.self) { pool in
                    Toggle(pool == "3p" ? "Claude / GPT" : pool.capitalized, isOn: Binding(
                        get: { !appState.preferences.hiddenAntigravityPools.contains(pool) },
                        set: { visible in
                            if visible { appState.preferences.hiddenAntigravityPools.remove(pool) }
                            else { appState.preferences.hiddenAntigravityPools.insert(pool) }
                        }
                    ))
                }
                Text(L("仅影响额度浮窗和实时配额，保留后台同步和独立的 Claude Code 卡片。"))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Antigravity & DeepSeek (dsh)") {
                HStack {
                    LabeledContent(L("Antigravity 额度"), value: appState.quotaStates[.antigravity]?.health.sourceText ?? L("未连接"))
                    Button(L("同步额度")) { Task { await appState.refreshProvider(.antigravity) } }
                        .disabled(appState.isRefreshing || appState.refreshingProviders.contains(.antigravity) ||
                                  !appState.preferences.trackedProviders.contains(.antigravity))
                }
                if let state = appState.quotaStates[.antigravity], !state.windows.isEmpty {
                    ForEach(["gemini", "argon", "3p"], id: \.self) { pool in
                        let windows = state.windows.filter { $0.poolId == pool }
                        if let first = windows.first {
                            LabeledContent(first.poolText) {
                                ForEach(["session", "weekly"], id: \.self) { key in
                                    if let item = windows.first(where: { $0.windowId == key }),
                                       let value = item.remainingPercent {
                                        let stale = state.hasRefreshIssue || (item.resetsAt.map { $0 <= Date() } ?? false)
                                        let amount = stale ? L("待刷新") : L("余 \(quotaPercentage(value))")
                                        Text("\(key == "session" ? L("5 小时") : L("周")) \(amount)")
                                            .monospacedDigit().help(L("重置 \(PulseDateHelpers.formatLocalClock(item.resetsAt))"))
                                    }
                                }
                            }.font(.caption)
                        }
                    }
                } else {
                    Text(appState.preferences.autoAuthEnabled
                         ? L("请确认已登录 Antigravity，并安装支持 usage 的官方 agy。也可导入额度文件。")
                         : L("自动复用本机登录已关闭。可打开上方开关，或导入额度文件。"))
                        .font(.caption).foregroundStyle(.secondary)
                    Link(L("官方额度命令说明"), destination: URL(string: "https://antigravity.google/docs/cli/commands/usage/")!)
                }
                Text(L("5 小时和周额度来自官方 agy usage 或已授权的额度源。各模型组独立计算，本地 Token 记录仅用于用量统计。"))
                    .font(.caption).foregroundStyle(.secondary)
                LabeledContent(L("DeepSeek (dsh) 状态"), value: appState.quotaStates[.deepseek]?.health.sourceText ?? L("未连接"))
                HStack {
                    Button(L("导入额度 JSON…")) { chooseQuotaFile(watch: false) }
                    Button(L("持续读取文件…")) { chooseQuotaFile(watch: true) }
                    if !appState.preferences.watchedQuotaPath.isEmpty {
                        Button(L("停止读取")) {
                            appState.preferences.watchedQuotaPath = ""
                            appState.quotaFileStatus = L("已停止同步，历史快照仍保留")
                        }
                    }
                }
                if !appState.preferences.watchedQuotaPath.isEmpty {
                    Text(appState.preferences.watchedQuotaPath).lineLimit(1).truncationMode(.middle).font(.caption.monospaced())
                }
                if let msg = appState.quotaFileStatus { Text(msg).font(.caption) }
                Text(L("支持 Antigravity 用量或状态栏 JSON。持续读取会在刷新时检查选中的文件，快照按文件的修改时间计算。仅有本地日志时只统计用量。"))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section(L("自定义积分网关")) {
                TextField(L("网关名称"), text: $appState.preferences.customGatewayName)
                TextField(L("网关 Base URL（如 https://gateway.example.com）"), text: $appState.preferences.customGatewayURL)
                TextField(L("每日预算 · Credit"), text: $appState.preferences.customGatewayDailyLimit)
                TextField(L("每周预算 · Credit"), text: $appState.preferences.customGatewayWeeklyLimit)
                TextField(L("每月预算 · Credit"), text: $appState.preferences.customGatewayMonthlyLimit)
                Toggle(L("周 / 月留空时按手动日预算 × 周期天数推算"), isOn: $appState.preferences.gatewayDerive)
                Picker(L("每周起点"), selection: $appState.preferences.gatewayWeekStart) {
                    ForEach([2,3,4,5,6,7,1], id: \.self) { i in
                        Text([L("周日"),L("周一"),L("周二"),L("周三"),L("周四"),L("周五"),L("周六")][i-1]).tag(i)
                    }
                }
                Stepper(L("每月 \(appState.preferences.gatewayMonthStart) 日开始"), value: $appState.preferences.gatewayMonthStart, in: 1...28)
                Picker(L("网关结算时区"), selection: $appState.preferences.gatewayLocalTime) {
                    Text("UTC+8").tag(false)
                    Text(L("本机 · \(TimeZone.current.identifier)")).tag(true)
                }
                Text(L("可留空，0 表示零预算。请匹配网关的自然日时区。周、月需要逐日积分，缺失时不推测。计入手动预算的积分与 API 估价独立。"))
                    .font(.caption).foregroundStyle(.secondary)
                Button(L("刷新预算")) { Task { await appState.refreshProvider(.customCredits) } }
                APIKeyRow(label: L("网关 API Key"), account: "customCredits.apiKey", appState: appState, row: ui.apiKeyRow(for: "customCredits.apiKey", saved: appState.keychain.readSecret(account: "customCredits.apiKey") != nil))
            }
            Section(L("API Key（存入 macOS 钥匙串）")) {
                APIKeyRow(label: L("DeepSeek 官方余额"), account: "deepseek.apiKey", appState: appState, row: ui.apiKeyRow(for: "deepseek.apiKey", saved: appState.keychain.readSecret(account: "deepseek.apiKey") != nil))
                APIKeyRow(label: "Command Code", account: "commandCode.apiKey", appState: appState, row: ui.apiKeyRow(for: "commandCode.apiKey", saved: appState.keychain.readSecret(account: "commandCode.apiKey") != nil))
                APIKeyRow(label: "Token Harbor", account: "tokenHarbor.apiKey", appState: appState, row: ui.apiKeyRow(for: "tokenHarbor.apiKey", saved: appState.keychain.readSecret(account: "tokenHarbor.apiKey") != nil))
            }
        }
        .formStyle(.grouped)
    }

    // MARK: - 模型价格

    private func chooseClaudeLogRoot() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.message = L("选择 Claude 配置目录（含 projects）或 projects 目录")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard !appState.preferences.claudeExtraLogRoots.contains(url.path) else { return }
        appState.preferences.claudeExtraLogRoots.append(url.path)
        Task { await appState.refreshProvider(.claude) }
    }

    private func chooseQuotaFile(watch: Bool) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task {
            if await appState.importAntigravityQuotaJSON(from: url), watch {
                appState.preferences.watchedQuotaPath = url.path
            }
        }
    }

    private var validPrice: Bool {
        guard !ui.newModel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        return [ui.newInput, ui.newOutput, ui.newCacheRead].allSatisfy {
            guard let number = Double($0) else { return false }
            return number.isFinite && number >= 0
        }
    }

    private var pricingTab: some View {
        let unpricedSet = Set(appState.activeReport.cost.unpricedModels + appState.todaySummary.unpricedModels)
        let unpricedList = unpricedSet.sorted()
        let q = ui.pricingSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let rules = appState.pricingEngine.allDisplayRules().filter { r in
            guard !q.isEmpty else { return true }
            return r.model.lowercased().contains(q) || r.source.lowercased().contains(q)
        }

        return Form {
            Section(L("添加或覆盖自定义模型价格（USD / 百万 Token）")) {
                TextField(L("模型名"), text: $ui.newModel)
                HStack(spacing: 16) {
                    TextField(L("输入"), text: $ui.newInput)
                    TextField(L("输出"), text: $ui.newOutput)
                    TextField(L("缓存读"), text: $ui.newCacheRead)
                }.lineLimit(1)
                HStack(spacing: 12) {
                    TextField(L("来源备注"), text: $ui.newSource, prompt: Text(L("用户自定义"))).lineLimit(1)
                    Button(L("保存")) {
                        guard validPrice else { return }
                        let rule = CustomPricingRecord(
                            modelPattern: ui.newModel.trimmingCharacters(in: .whitespaces),
                            inputPerMTok: Double(ui.newInput) ?? 0,
                            outputPerMTok: Double(ui.newOutput) ?? 0,
                            cacheReadPerMTok: Double(ui.newCacheRead) ?? 0,
                            effectiveDate: PulseDateHelpers.localDayString(from: ui.priceDate),
                            // Stored in Chinese like every label in the database, and translated when shown.
                            sourceNote: ui.newSource.isEmpty ? "用户自定义" : ui.newSource
                        )
                        Task { await appState.saveCustomPricing(rule) }
                        ui.newModel = ""; ui.newInput = ""; ui.newOutput = ""; ui.newCacheRead = ""
                    }
                    .buttonStyle(.glassProminent)
                    .disabled(!validPrice)
                }
                DatePicker(L("价格生效日期"), selection: $ui.priceDate, in: ...Date(), displayedComponents: .date)
                Text(L("补历史价格时，请选首次使用之前的日期。三项单价都需填写，免费项目请填 0。"))
                    .font(.caption).foregroundStyle(.secondary)

                if !unpricedList.isEmpty {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(L("检测到未定价模型（点击填入上方输入框）："))
                            .font(.caption2)
                            .foregroundStyle(.orange)
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 6) {
                                ForEach(unpricedList, id: \.self) { m in
                                    Button(m) {
                                        ui.newModel = m
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.mini)
                                }
                            }
                        }
                    }
                }
            }

            Section {
                ForEach(rules) { r in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(r.model).font(.body.monospaced())
                                if r.isCustom {
                                    Text(L("自定义")).font(.caption2).padding(.horizontal, 5).padding(.vertical, 1).background(.tint.opacity(0.2), in: Capsule())
                                }
                            }
                            Text("\(r.effectiveDate) · \(Localization.display(r.source))")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Spacer()
                        Text(String(format: "$%.2f / $%.2f / $%.3f", r.inputPerMTok, r.outputPerMTok, r.cacheReadPerMTok))
                            .font(.caption.monospacedDigit())
                        if r.isCustom, let cid = r.customRuleId {
                            Button {
                                Task { await appState.deleteCustomPricing(id: cid) }
                            } label: {
                                Image(systemName: "trash")
                            }
                            .buttonStyle(.borderless)
                            .foregroundStyle(.secondary)
                        }
                    }
                }
            } header: {
                HStack(spacing: 10) {
                    Text(L("当前生效价格表（\(rules.count)）"))
                    Spacer()
                    TextField(L("搜索模型或来源…"), text: $ui.pricingSearchQuery, prompt: Text(L("搜索模型或来源…")))
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 190)
                    Button(ui.isSyncingPricing ? L("同步中…") : L("同步 OpenRouter")) {
                        ui.isSyncingPricing = true
                        Task {
                            await appState.syncOpenRouterPricing()
                            ui.isSyncingPricing = false
                        }
                    }
                    .controlSize(.small)
                    .disabled(ui.isSyncingPricing)
                }
            }
        }
        .formStyle(.grouped)
    }

    // MARK: - 提醒（默认关闭）

    private var alertsTab: some View {
        let config = appState.preferences.alertsConfig
        return Form {
            Section(L("通知总开关（默认关闭）")) {
                Toggle(L("启用 Pulse 提醒"), isOn: $appState.preferences.alertsConfig.enabled)
                LabeledContent(L("系统通知权限")) {
                    HStack(spacing: 10) {
                        Text(appState.notificationPermissionLabel).foregroundStyle(.secondary)
                        switch appState.notificationPermission {
                        case .notAsked: Button(L("请求通知权限")) { Task { await appState.requestNotificationPermission() } }
                        case .denied: Button(L("打开系统设置…")) { appState.openNotificationSettings() }
                        default: EmptyView()
                        }
                    }
                }
                LabeledContent(ui.testNotice ?? L("确认通知能正常显示")) {
                    Button(L("发送测试通知")) {
                        Task { ui.testNotice = await appState.sendTestNotification() ? L("已交给系统，请看屏幕右上角") : L("系统没有允许 Pulse 发送通知") }
                    }
                }
                if config.enabled, appState.notificationPermission == .denied || appState.notificationPermission == .notAsked {
                    Label(L("还没有通知权限，提醒不会显示。"), systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.orange)
                }
            }
            Section {
                Toggle(L("剩余低于 20% 时提醒"), isOn: $appState.preferences.alertsConfig.low20Enabled)
                Toggle(L("剩余低于 5% 时提醒"), isOn: $appState.preferences.alertsConfig.low5Enabled)
                Toggle(L("预计在重置前用尽时提醒"), isOn: $appState.preferences.alertsConfig.predictiveBurnRateEnabled)
                if config.predictiveBurnRateEnabled {
                    Picker(L("提醒时机"), selection: $appState.preferences.alertsConfig.exhaustionLead) {
                        ForEach(ExhaustionLead.allCases) { Text($0.title).tag($0) }
                    }
                }
            } header: {
                Text(L("即将用尽"))
            } footer: {
                Text(L("临近指 5 小时窗口提前 1 小时，周或月额度提前 1 天。同一窗口在一次重置前每种提醒只发一次。"))
            }
            .disabled(!config.enabled)
            Section {
                Toggle(L("额度恢复后提醒"), isOn: $appState.preferences.alertsConfig.resetRecoveryEnabled)
                if config.resetRecoveryEnabled {
                    Toggle(L("只在额度曾低于 20% 时提醒"), isOn: $appState.preferences.alertsConfig.recoveryOnlyAfterLow)
                }
            } header: {
                Text(L("额度恢复"))
            } footer: {
                Text(L("重新读取到额度确实恢复后才提醒。断网或数据过期时不会发送。"))
            }
            .disabled(!config.enabled)
            Section {
                Toggle(L("用量明显高于平时时提醒"), isOn: $appState.preferences.alertsConfig.unusualUsageEnabled)
                if config.unusualUsageEnabled {
                    Picker(L("判断标准"), selection: $appState.preferences.alertsConfig.unusualUsageLevel) {
                        ForEach(UnusualUsageLevel.allCases) { Text($0.title).tag($0) }
                    }
                }
            } header: {
                Text(L("异常消耗"))
            } footer: {
                Text(L("把过去一小时与这个工具自己近 28 天的记录比较，至少要有 7 天记录。每个工具每天最多提醒一次。"))
            }
            .disabled(!config.enabled)
            if !appState.recentAlerts.isEmpty {
                Section(L("最近的提醒")) {
                    ForEach(appState.recentAlerts) { alert in
                        HStack(spacing: 8) {
                            ProviderIconView(provider: alert.provider, size: 14)
                            Text("\(alert.provider.displayName) · \(alert.kind.title)")
                            Spacer()
                            Text(PulseDateHelpers.formatLocalClock(alert.date)).monospacedDigit().foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .task { await appState.refreshAlertStatus() }
    }

    // MARK: - 软件更新（Sparkle 2）

    private var updatesTab: some View {
        Form {
            Section(L("当前版本")) {
                LabeledContent(L("版本号"), value: "v\(appState.updater.currentVersion) (Build \(appState.updater.currentBuild))")
                LabeledContent("Bundle Identifier", value: appState.updater.bundleIdentifier)
                LabeledContent(L("EdDSA 签名校验"), value: appState.updater.hasEdDSAPublicKey ? L("已启用（内置公钥）") : L("未配置公钥"))
                LabeledContent(L("上次检查时间")) {
                    if let last = appState.updater.lastUpdateCheckDate {
                        Text(PulseDateHelpers.age(of: last))
                    } else {
                        Text(L("尚未检查")).foregroundStyle(.secondary)
                    }
                }
                if let newVer = appState.updater.availableVersion {
                    LabeledContent(L("可用更新")) {
                        Text("v\(newVer)\(appState.updater.availableBuild.map { " (Build \($0))" } ?? "")")
                            .fontWeight(.semibold)
                            .foregroundStyle(Color.accentColor)
                    }
                }
                HStack(spacing: 12) {
                    Button(appState.updater.isChecking ? L("正在检查…") : L("立即检查更新…")) {
                        appState.updater.checkForUpdates()
                    }
                    .buttonStyle(.glassProminent)
                    .disabled(!appState.updater.isAvailableInCurrentBundle || appState.updater.isChecking)

                    Button(L("重置已跳过的版本")) {
                        appState.updater.resetSkippedVersions()
                    }
                    .disabled(!appState.updater.isAvailableInCurrentBundle)
                }
            }
            Section(L("更新策略与通道")) {
                Toggle(L("启动时自动检查更新"), isOn: $appState.updater.checkOnLaunch)
                Toggle(L("定期自动检查更新"), isOn: $appState.updater.automaticallyChecksForUpdates)
                Picker(L("自动检查频率"), selection: $appState.updater.checkIntervalSeconds) {
                    ForEach(UpdateCheckInterval.allCases) { item in
                        Text(item.displayName).tag(item.rawValue)
                    }
                }
                .disabled(!appState.updater.automaticallyChecksForUpdates)
                Toggle(L("在后台自动下载可用更新"), isOn: $appState.updater.automaticallyDownloadsUpdates)
                    .disabled(!appState.updater.automaticallyChecksForUpdates)
                Picker(L("更新通道"), selection: $appState.updater.channel) {
                    ForEach(UpdateChannel.allCases) { ch in
                        Text(ch.displayName).tag(ch)
                    }
                }
            }
            Section(L("更新源（HTTPS + EdDSA）")) {
                Text(appState.updater.feedURLString)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
        }
        .formStyle(.grouped)
    }

    // MARK: - 关于与开源致谢

    private var aboutTab: some View {
        Form {
            Section {
                HStack(spacing: 14) {
                    if let icon = NSApp.applicationIconImage {
                        Image(nsImage: icon)
                            .resizable()
                            .frame(width: 56, height: 56)
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Pulse")
                            .font(.title2.weight(.semibold))
                        Text(L("原生 macOS AI 额度与 Token 追踪工具 · v\(appState.updater.currentVersion) (Build \(appState.updater.currentBuild))"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text(L("Mac First, Native Always. 基于 Swift 6、SwiftUI、AppKit 与 Swift Charts 构建，支持 macOS 26/27 Liquid Glass，零 Node.js、零 WebView。"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 4)
            }
            Section(L("开源致谢")) {
                Text(L("""
                Pulse 在研发过程中参考并复用了以下 MIT 开源项目的设计、算法与单色矢量图标，特此致谢并保留其版权与许可声明：

                • AI Token Meter (codex-token-meter) — Copyright (c) 2026 prefect12 (MIT License)
                • AI Usage (ai-usage-menubar) — Copyright (c) 2026 Burak Gon (MIT License)
                  - 包含单色矢量平台图标、菜单栏合成渲染与耗尽速率预测算法
                  - 上游参考 OpenUsage — Copyright (c) 2026 Robin Ebers (MIT License)
                  - 上游参考 CodexBar — Copyright (c) 2026 Peter Steinberger (MIT License)
                • TokenTracker — Copyright (c) 2026 xiufengsun (MIT License)
                  - 包含官方品牌矢量图标（deepseek、gemini、opencode、muse、commandcode）
                  - 参考 DeepSeek Harness (dsh) 会话格式、多源解析与洞察设计
                • Sparkle 2 — Copyright (c) 2006–2026 Andy Matuschak and Sparkle Project contributors (MIT License)

                注：Pulse 未使用任何 Commons Clause 组件、Apache-2.0 动画帧、未公开本机端口探测或硬编码 OAuth 客户端密钥。
                """))
                .font(.caption)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
            }
        }
        .formStyle(.grouped)
    }
}

@MainActor
@Observable
final class APIKeyRowState {
    var input = ""
    var saved: Bool
    init(saved: Bool) { self.saved = saved }
}

private struct APIKeyRow: View {
    let label: String
    let account: String
    let appState: PulseAppState
    @Bindable var row: APIKeyRowState

    var body: some View {
        HStack {
            Text(label).frame(width: 150, alignment: .leading)
            SecureField(L("粘贴 API Key / Token"), text: $row.input)
            Button(L("保存")) {
                if appState.keychain.writeSecret(row.input.trimmingCharacters(in: .whitespacesAndNewlines), account: account) {
                    row.input = ""
                    row.saved = true
                    if account.hasPrefix("codex.oauth.") { appState.codexLoginChanged(force: true) }
                    else { Task { await appState.refreshAll(force: true) } }
                }
            }
            .disabled(row.input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            if row.saved {
                Button(L("清除")) {
                    _ = appState.keychain.deleteSecret(account: account)
                    row.saved = false
                    if account.hasPrefix("codex.oauth.") { appState.codexLoginChanged(force: true) }
                }
            }
        }
    }
}

private struct DragHandle: View {
    var body: some View {
        Image(systemName: "line.3.horizontal").font(.caption).foregroundStyle(.tertiary).accessibilityHidden(true)
    }
}

extension View {
    /// Drag an item onto another one to put it in that place.
    fileprivate func reorderable(_ id: String, moved: @escaping (String) -> Void) -> some View {
        contentShape(Rectangle())
            .draggable(id)
            .dropDestination(for: String.self) { items, _ in
                guard let item = items.first, item != id else { return false }
                moved(item)
                return true
            }
    }
}
