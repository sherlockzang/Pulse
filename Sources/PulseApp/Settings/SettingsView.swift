import PulseCore
import PulseMacServices
import SwiftUI
import UniformTypeIdentifiers

@MainActor
@Observable
final class SettingsUIState {
    var newModel = ""
    var newInput = ""
    var newOutput = ""
    var newCacheRead = ""
    var newSource = "用户自定义"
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

struct SettingsView: View {
    @Bindable var appState: PulseAppState
    @Bindable var ui: SettingsUIState

    var body: some View {
        TabView {
            generalTab
                .tabItem { Label("通用", systemImage: "gearshape") }
            menuBarTab
                .tabItem { Label("菜单栏", systemImage: "menubar.rectangle") }
            sourcesTab
                .tabItem { Label("数据源", systemImage: "externaldrive.connected.to.line.below") }
            pricingTab
                .tabItem { Label("模型价格", systemImage: "dollarsign.circle") }
            alertsTab
                .tabItem { Label("提醒", systemImage: "bell") }
            updatesTab
                .tabItem { Label("软件更新", systemImage: "arrow.triangle.2.circlepath") }
            aboutTab
                .tabItem { Label("关于与致谢", systemImage: "info.circle") }
        }
        .frame(width: 660, height: 520)
    }

    // MARK: - 通用

    private var generalTab: some View {
        Form {
            Section("运行与刷新") {
                Toggle("开机时自动启动 Pulse", isOn: Binding(
                    get: { appState.launchAtLoginEnabled },
                    set: { appState.setLaunchAtLogin($0) }
                ))
                Picker("后台刷新间隔", selection: $appState.preferences.refreshIntervalSeconds) {
                    Text("1 分钟（推荐）").tag(60.0)
                    Text("2 分钟").tag(120.0)
                    Text("5 分钟").tag(300.0)
                    Text("15 分钟").tag(900.0)
                }
                .onChange(of: appState.preferences.refreshIntervalSeconds) { _, _ in
                    appState.restartCadenceLoop()
                }
                Toggle("系统睡眠唤醒后立即刷新", isOn: $appState.preferences.wakeRefreshEnabled)
            }
            Section("显示货币与语言") {
                Picker("估值币种", selection: $appState.preferences.currency) {
                    ForEach(CurrencyCode.allCases) { c in
                        Text("\(c.rawValue) (\(c.symbol))").tag(c)
                    }
                }
                LabeledContent("界面语言", value: "简体中文（跟随系统区域）")
            }
        }
        .formStyle(.grouped)
    }

    // MARK: - 菜单栏

    private var menuBarTab: some View {
        Form {
            Section("外观与数值") {
                Picker("菜单栏样式", selection: $appState.preferences.displayStyle) {
                    ForEach(MenuBarDisplayStyle.allCases) { style in
                        Text(style.label).tag(style)
                    }
                }
                Picker("百分比口径", selection: $appState.preferences.valueMode) {
                    ForEach(UsageValueMode.allCases) { mode in
                        Text(mode.label).tag(mode)
                    }
                }
                Toggle("紧凑间距", isOn: $appState.preferences.compactMenuBar)
                Picker("Antigravity 固定模型组", selection: $appState.preferences.antigravityPinnedPoolId) {
                    Text("Gemini").tag("gemini")
                    Text("Claude / 第三方池").tag("3p")
                    Text("Gemini 4 Argon").tag("argon")
                }
            }
            Section("平台追踪与菜单栏常显") {
                ForEach(appState.preferences.providerOrder) { pid in
                    HStack {
                        Label(pid.displayName, systemImage: pid.symbolName)
                        Spacer()
                        Toggle("追踪", isOn: Binding(
                            get: { appState.preferences.trackedProviders.contains(pid) },
                            set: { on in
                                if on { appState.preferences.trackedProviders.insert(pid) }
                                else { appState.preferences.trackedProviders.remove(pid) }
                            }
                        ))
                        .toggleStyle(.checkbox)
                        .disabled(pid == .doubao)

                        Toggle("常显", isOn: Binding(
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
                        .disabled(pid == .doubao)
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    // MARK: - 数据源

    private var sourcesTab: some View {
        Form {
            Section("Codex") {
                LabeledContent("本地会话日志", value: "~/.codex/sessions（只读增量）")
                Toggle("允许联网查询实时额度与重置次数（可选）", isOn: $appState.preferences.codexOnlineOptIn)
                if appState.preferences.codexOnlineOptIn {
                    APIKeyRow(label: "Access Token", account: "codex.oauth.accessToken", appState: appState, row: ui.apiKeyRow(for: "codex.oauth.accessToken", saved: appState.keychain.readSecret(account: "codex.oauth.accessToken") != nil))
                    APIKeyRow(label: "Account ID（可选）", account: "codex.oauth.accountId", appState: appState, row: ui.apiKeyRow(for: "codex.oauth.accountId", saved: appState.keychain.readSecret(account: "codex.oauth.accountId") != nil))
                }
                Text("默认仅读取本地日志中的 rate_limits 快照（零外联）。开启后仅在您于钥匙串存入授权凭据时查询 chatgpt.com/backend-api/wham/usage。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section("Antigravity（仅使用官方接口）") {
                LabeledContent("状态", value: appState.quotaStates[.antigravity]?.health.status.localizedLabel ?? "未连接")
                Button("导入 Antigravity 配额 JSON…") {
                    let panel = NSOpenPanel()
                    panel.allowedContentTypes = [.json]
                    if panel.runModal() == .OK, let url = panel.url {
                        Task { _ = await appState.importAntigravityQuotaJSON(from: url) }
                    }
                }
                Text("Pulse 不探测未公开的本机端口。安装官方 agy CLI 后可自动调用 `agy usage --json`，也可通过 `Pulse --antigravity-statusline` 接收状态栏快照。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section("API Key（存入 macOS 钥匙串）") {
                APIKeyRow(label: "Command Code", account: "commandCode.apiKey", appState: appState, row: ui.apiKeyRow(for: "commandCode.apiKey", saved: appState.keychain.readSecret(account: "commandCode.apiKey") != nil))
                APIKeyRow(label: "Token Harbor", account: "tokenHarbor.apiKey", appState: appState, row: ui.apiKeyRow(for: "tokenHarbor.apiKey", saved: appState.keychain.readSecret(account: "tokenHarbor.apiKey") != nil))
                APIKeyRow(label: "DeepSeek 官方余额", account: "deepseek.apiKey", appState: appState, row: ui.apiKeyRow(for: "deepseek.apiKey", saved: appState.keychain.readSecret(account: "deepseek.apiKey") != nil))
            }
        }
        .formStyle(.grouped)
    }

    // MARK: - 模型价格

    private var pricingTab: some View {
        VStack(alignment: .leading, spacing: 12) {
            GroupBox("添加或覆盖自定义模型价格（USD / 百万 Token）") {
                HStack(spacing: 8) {
                    TextField("模型名（如 codex-auto-review）", text: $ui.newModel)
                    TextField("输入", text: $ui.newInput).frame(width: 60)
                    TextField("输出", text: $ui.newOutput).frame(width: 60)
                    TextField("缓存读", text: $ui.newCacheRead).frame(width: 60)
                    TextField("来源备注", text: $ui.newSource).frame(width: 110)
                    Button("保存") {
                        guard !ui.newModel.trimmingCharacters(in: .whitespaces).isEmpty else { return }
                        let rule = CustomPricingRecord(
                            modelPattern: ui.newModel.trimmingCharacters(in: .whitespaces),
                            inputPerMTok: Double(ui.newInput) ?? 0,
                            outputPerMTok: Double(ui.newOutput) ?? 0,
                            cacheReadPerMTok: Double(ui.newCacheRead) ?? 0,
                            effectiveDate: PulseDateHelpers.localDayString(from: Date()),
                            sourceNote: ui.newSource
                        )
                        Task { await appState.saveCustomPricing(rule) }
                        ui.newModel = ""; ui.newInput = ""; ui.newOutput = ""; ui.newCacheRead = ""
                    }
                }
                .padding(6)
            }

            List(appState.pricingEngine.allDisplayRules()) { r in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(r.model).font(.body.monospaced())
                            if r.isCustom {
                                Text("自定义").font(.caption2).padding(.horizontal, 5).padding(.vertical, 1).background(.tint.opacity(0.2), in: Capsule())
                            }
                        }
                        Text("\(r.effectiveDate) · \(r.source)")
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
                        .help("删除此自定义价格规则")
                        .accessibilityLabel("删除自定义价格规则 \(r.model)")
                    }
                }
            }
        }
        .padding(16)
    }

    // MARK: - 提醒（默认关闭）

    private var alertsTab: some View {
        Form {
            Section("通知总开关（默认关闭）") {
                Toggle("启用 Pulse 配额提醒", isOn: $appState.preferences.alertsConfig.enabled)
                LabeledContent("系统通知权限", value: appState.notificationPermissionLabel)
                Button("请求通知权限") {
                    Task { await appState.requestNotificationPermission() }
                }
            }
            Section("触发条件（按账户 / 池 / 窗口 / 阈值去重）") {
                Toggle("剩余低于 20% 时提醒", isOn: $appState.preferences.alertsConfig.low20Enabled)
                    .disabled(!appState.preferences.alertsConfig.enabled)
                Toggle("剩余低于 5% 时提醒", isOn: $appState.preferences.alertsConfig.low5Enabled)
                    .disabled(!appState.preferences.alertsConfig.enabled)
                Toggle("额度恢复后提醒（需重新读取确认）", isOn: $appState.preferences.alertsConfig.resetRecoveryEnabled)
                    .disabled(!appState.preferences.alertsConfig.enabled)
                Text("断网或数据过期时绝不发送恢复通知；倒计时归零后必须重新读取到有效增长才会提醒。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    // MARK: - 软件更新（Sparkle 2）

    private var updatesTab: some View {
        Form {
            Section("当前版本") {
                LabeledContent("版本号", value: "v\(appState.updater.currentVersion) (Build \(appState.updater.currentBuild))")
                LabeledContent("Bundle Identifier", value: appState.updater.bundleIdentifier)
                LabeledContent("EdDSA 签名校验", value: appState.updater.hasEdDSAPublicKey ? "已启用（内置公钥）" : "未配置公钥")
                LabeledContent("上次检查时间") {
                    if let last = appState.updater.lastUpdateCheckDate {
                        Text(last, style: .relative)
                    } else {
                        Text("尚未检查")
                            .foregroundStyle(.secondary)
                    }
                }
                if let newVer = appState.updater.availableVersion {
                    LabeledContent("可用更新") {
                        Text("v\(newVer)\(appState.updater.availableBuild.map { " (Build \($0))" } ?? "")")
                            .fontWeight(.semibold)
                            .foregroundStyle(Color.accentColor)
                    }
                }
                if let err = appState.updater.lastErrorMessage {
                    Text(err)
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
                HStack(spacing: 12) {
                    Button(appState.updater.isChecking ? "正在检查…" : "立即检查更新…") {
                        appState.updater.checkForUpdates()
                    }
                    .disabled(!appState.updater.isAvailableInCurrentBundle || appState.updater.isChecking)

                    Button("重置已跳过的版本") {
                        appState.updater.resetSkippedVersions()
                    }
                    .disabled(!appState.updater.isAvailableInCurrentBundle)
                }
            }

            Section("更新策略与通道") {
                Toggle("启动时自动检查更新", isOn: $appState.updater.checkOnLaunch)
                Toggle("定期自动检查更新", isOn: $appState.updater.automaticallyChecksForUpdates)
                Picker("自动检查频率", selection: $appState.updater.checkIntervalSeconds) {
                    ForEach(UpdateCheckInterval.allCases) { item in
                        Text(item.displayName).tag(item.rawValue)
                    }
                }
                .disabled(!appState.updater.automaticallyChecksForUpdates)
                Toggle("在后台自动下载可用更新", isOn: $appState.updater.automaticallyDownloadsUpdates)
                    .disabled(!appState.updater.automaticallyChecksForUpdates)
                Picker("更新通道", selection: $appState.updater.channel) {
                    ForEach(UpdateChannel.allCases) { ch in
                        Text(ch.displayName).tag(ch)
                    }
                }
                Text(appState.updater.channel.summary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("更新源（HTTPS + EdDSA）") {
                Text(appState.updater.feedURLString)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                Text("通过 Sparkle 2 验证 EdDSA 签名与安装包完整性，更新前自动保留全部用户设置、历史数据库、自定义模型与价格配置。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    // MARK: - 关于与开源致谢

    private var aboutTab: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 12) {
                    Image(systemName: "waveform.path.ecg.rectangle")
                        .font(.system(size: 36))
                        .foregroundStyle(.tint)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Pulse")
                            .font(.title2.weight(.semibold))
                        Text("原生 macOS AI 额度与 Token 追踪工具 · v1.0.0")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Text("Mac First, Native Always. 基于 Swift 6、SwiftUI、AppKit 与 Swift Charts 构建，零 Node.js、零 WebView、零外部运行时依赖。")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)

                Divider()
                Text("开源致谢").font(.headline)

                Text("""
                Pulse 在研发过程中参考并改编了以下 MIT 开源项目的设计与算法，特此致谢并保留其版权与许可声明：

                • AI Token Meter (codex-token-meter) — Copyright (c) 2026 prefect12 (MIT License)
                • AI Usage (ai-usage-menubar) — Copyright (c) 2026 Burak Gon (MIT License)
                  - 上游参考 OpenUsage — Copyright (c) 2026 Robin Ebers (MIT License)
                  - 上游参考 CodexBar — Copyright (c) 2026 Peter Steinberger (MIT License)
                • TokenTracker — Copyright (c) 2026 xiufengsun (MIT License)
                • Sparkle 2 — Copyright (c) 2006–2026 Andy Matuschak and Sparkle Project contributors (MIT License)

                注：Pulse 未使用任何 Commons Clause 组件、Apache-2.0 动画帧、第三方商标图标、私有数据库或原有应用二进制代码。

                MIT License

                Copyright (c) 2026 prefect12 (AI Token Meter / codex-token-meter)
                Copyright (c) 2026 Burak Gon (AI Usage / ai-usage-menubar)
                Copyright (c) 2026 Robin Ebers (OpenUsage)
                Copyright (c) 2026 Peter Steinberger (CodexBar)
                Copyright (c) 2026 xiufengsun (TokenTracker)

                Permission is hereby granted, free of charge, to any person obtaining a copy
                of this software and associated documentation files (the "Software"), to deal
                in the Software without restriction, including without limitation the rights
                to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
                copies of the Software, and to permit persons to whom the Software is
                furnished to do so, subject to the following conditions:

                The above copyright notice and this permission notice shall be included in all
                copies or substantial portions of the Software.

                THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
                IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
                FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
                AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
                LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
                OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
                SOFTWARE.
                """)
                .font(.caption)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
            }
            .padding(20)
        }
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
            Text(label).frame(width: 140, alignment: .leading)
            SecureField("粘贴 API Key", text: $row.input)
            Button("保存") {
                if appState.keychain.writeSecret(row.input.trimmingCharacters(in: .whitespacesAndNewlines), account: account) {
                    row.input = ""
                    row.saved = true
                    Task { await appState.refreshAll(force: true) }
                }
            }
            .disabled(row.input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            if row.saved {
                Button("清除") {
                    _ = appState.keychain.deleteSecret(account: account)
                    row.saved = false
                }
            }
        }
    }
}
