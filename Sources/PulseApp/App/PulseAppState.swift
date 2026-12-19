import Foundation
import Observation
import PulseCore
import PulseMacServices
import PulseWidgetShared

public enum MenuBarDisplayStyle: String, CaseIterable, Identifiable, Codable, Sendable {
    case dualCompact = "dualCompact"       // C 55%  A 42%
    case singlePrimary = "singlePrimary"   // C 55%
    case iconOnly = "iconOnly"             // template icon
    case withTodayStats = "withTodayStats" // C 55%  A 42%  107M $12.34

    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .dualCompact: "并列紧凑（C 55% A 42%）"
        case .singlePrimary: "单平台主指标"
        case .iconOnly: "仅模板图标"
        case .withTodayStats: "附加今日 Token 与估值"
        }
    }
}

public enum UsageValueMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case remaining
    case used

    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .remaining: "剩余比例"
        case .used: "已用比例"
        }
    }
}

@MainActor
@Observable
public final class PulsePreferences {
    private let defaults: UserDefaults

    public var displayStyle: MenuBarDisplayStyle {
        didSet { defaults.set(displayStyle.rawValue, forKey: "menuBar.displayStyle") }
    }
    public var valueMode: UsageValueMode {
        didSet { defaults.set(valueMode.rawValue, forKey: "menuBar.valueMode") }
    }
    public var refreshIntervalSeconds: Double {
        didSet { defaults.set(refreshIntervalSeconds, forKey: "refresh.intervalSeconds") }
    }
    public var wakeRefreshEnabled: Bool {
        didSet { defaults.set(wakeRefreshEnabled, forKey: "refresh.onWake") }
    }
    public var currency: CurrencyCode {
        didSet { defaults.set(currency.rawValue, forKey: "display.currency") }
    }
    public var compactMenuBar: Bool {
        didSet { defaults.set(compactMenuBar, forKey: "menuBar.compact") }
    }
    public var trackedProviders: Set<ProviderID> {
        didSet { defaults.set(trackedProviders.map(\.rawValue).sorted(), forKey: "providers.tracked") }
    }
    public var menuBarVisibleProviders: [ProviderID] {
        didSet { defaults.set(menuBarVisibleProviders.map(\.rawValue), forKey: "providers.menuBarVisible") }
    }
    public var providerOrder: [ProviderID] {
        didSet { defaults.set(providerOrder.map(\.rawValue), forKey: "providers.order") }
    }
    public var pinnedMetricByProvider: [ProviderID: String] {
        didSet {
            let raw = Dictionary(uniqueKeysWithValues: pinnedMetricByProvider.map { ($0.key.rawValue, $0.value) })
            defaults.set(raw, forKey: "providers.pinnedMetric")
        }
    }
    public var antigravityPinnedPoolId: String {
        didSet { defaults.set(antigravityPinnedPoolId, forKey: "antigravity.pinnedPoolId") }
    }
    public var codexOnlineOptIn: Bool {
        didSet { defaults.set(codexOnlineOptIn, forKey: "codex.onlineOptIn") }
    }
    public var alertsConfig: AlertsConfig {
        didSet {
            if let data = try? JSONEncoder().encode(alertsConfig) {
                defaults.set(data, forKey: "alerts.config")
            }
        }
    }

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.displayStyle = MenuBarDisplayStyle(rawValue: defaults.string(forKey: "menuBar.displayStyle") ?? "") ?? .dualCompact
        self.valueMode = UsageValueMode(rawValue: defaults.string(forKey: "menuBar.valueMode") ?? "") ?? .remaining
        let savedInterval = defaults.double(forKey: "refresh.intervalSeconds")
        self.refreshIntervalSeconds = savedInterval >= 15 ? savedInterval : 60
        self.wakeRefreshEnabled = defaults.object(forKey: "refresh.onWake") as? Bool ?? true
        self.currency = CurrencyCode(rawValue: defaults.string(forKey: "display.currency") ?? "") ?? .USD
        self.compactMenuBar = defaults.object(forKey: "menuBar.compact") as? Bool ?? false

        if let rawTracked = defaults.stringArray(forKey: "providers.tracked") {
            self.trackedProviders = Set(rawTracked.compactMap(ProviderID.init(rawValue:)))
        } else {
            self.trackedProviders = [.codex, .antigravity]
        }

        if let rawVisible = defaults.stringArray(forKey: "providers.menuBarVisible") {
            self.menuBarVisibleProviders = rawVisible.compactMap(ProviderID.init(rawValue:))
        } else {
            self.menuBarVisibleProviders = [.codex, .antigravity]
        }

        if let rawOrder = defaults.stringArray(forKey: "providers.order") {
            var ordered = rawOrder.compactMap(ProviderID.init(rawValue:))
            for p in ProviderID.allCases where !ordered.contains(p) { ordered.append(p) }
            self.providerOrder = ordered
        } else {
            self.providerOrder = ProviderID.allCases
        }

        if let rawPinned = defaults.dictionary(forKey: "providers.pinnedMetric") as? [String: String] {
            var map: [ProviderID: String] = [:]
            for (k, v) in rawPinned {
                if let p = ProviderID(rawValue: k) { map[p] = v }
            }
            self.pinnedMetricByProvider = map
        } else {
            self.pinnedMetricByProvider = [.codex: "session", .antigravity: "session"]
        }

        self.antigravityPinnedPoolId = defaults.string(forKey: "antigravity.pinnedPoolId") ?? "gemini"
        self.codexOnlineOptIn = defaults.bool(forKey: "codex.onlineOptIn")

        if let data = defaults.data(forKey: "alerts.config"),
           let cfg = try? JSONDecoder().decode(AlertsConfig.self, from: data) {
            self.alertsConfig = cfg
        } else {
            self.alertsConfig = .defaultOff
        }
    }
}

@MainActor
@Observable
public final class PulseAppState {
    public var preferences: PulsePreferences
    public let store: PulseSQLiteStore
    public let coordinator = RefreshCoordinator()
    public let alertEngine = QuotaAlertEngine()
    public let keychain = MacKeychainStore()
    public let commandRunner = SystemCommandRunner()
    public let httpClient = URLSessionHTTPClient()
    public var updater: PulseUpdateManager

    public private(set) var quotaStates: [ProviderID: ProviderQuotaState] = [:]
    public private(set) var todaySummary: TodayMenuSummary = .empty
    public private(set) var activeReport: AnalyticsReport = .empty
    public private(set) var isDashboardVisible = false
    public private(set) var projectGroups: [ProjectGroup] = []
    public private(set) var customPricingRules: [CustomPricingRecord] = []
    public private(set) var subscriptions: [SubscriptionConfig] = []
    public private(set) var pricingEngine: PricingEngine = .loadDefault()

    public private(set) var isRefreshing = false
    public private(set) var isOnline = true
    public private(set) var lastUpdatedAt: Date?
    public private(set) var dbCursorCount = 0
    public private(set) var dbEventCount = 0
    public private(set) var notificationPermissionLabel = "未请求"
    public private(set) var launchAtLoginEnabled = false
    public private(set) var lastErrorMessage: String?

    public var selectedRangePreset: TimeRangePreset = .days30
    public var customStartDate: Date = Calendar.current.date(byAdding: .day, value: -29, to: Date()) ?? Date()
    public var customEndDate: Date = Date()
    public var selectedBucketId: String?
    public var projectSearchQuery: String = ""

    private var cadenceTask: Task<Void, Never>?
    private var reloadTask: Task<Void, Never>?
    private var fileWatcher: DirectoryFileWatcher?
    private var lifecycleMonitor: SystemLifecycleMonitor?
    private var isStarted = false
    private let adapters: [ProviderID: any ProviderAdapter]

    public init(
        store: PulseSQLiteStore,
        preferences: PulsePreferences = PulsePreferences(),
        updater: PulseUpdateManager? = nil
    ) {
        self.store = store
        self.preferences = preferences
        self.updater = updater ?? PulseUpdateManager()

        let keychain = self.keychain
        let http = self.httpClient
        let cmd = self.commandRunner

        let codexOnlineReader: @Sendable () -> Bool = {
            UserDefaults.standard.bool(forKey: "codex.onlineOptIn")
        }

        var map: [ProviderID: any ProviderAdapter] = [:]
        map[.codex] = CodexProviderAdapter(
            store: store,
            zstd: SystemZstdDecompressor(),
            http: http,
            credentials: keychain,
            onlineEnabled: codexOnlineReader
        )
        map[.antigravity] = AntigravityProviderAdapter(commandRunner: cmd, store: store)

        if let ccURL = URL(string: "https://api.commandcode.ai/alpha/billing/credits") {
            map[.commandCode] = APIKeyQuotaAdapter(
                providerID: .commandCode,
                credentialAccount: "commandCode.apiKey",
                url: ccURL,
                sourceLabel: "Command Code API",
                http: http,
                credentials: keychain,
                mapper: AdditionalQuotaMappers.fromCommandCodeCredits
            )
        }
        if let thURL = URL(string: "https://tokenharbor.ai/api/cli/free-tier") {
            map[.tokenHarbor] = APIKeyQuotaAdapter(
                providerID: .tokenHarbor,
                credentialAccount: "tokenHarbor.apiKey",
                url: thURL,
                sourceLabel: "Token Harbor API",
                http: http,
                credentials: keychain,
                mapper: AdditionalQuotaMappers.fromTokenHarborFreeTier
            )
        }
        if let dsURL = URL(string: "https://api.deepseek.com/user/balance") {
            map[.deepseek] = APIKeyQuotaAdapter(
                providerID: .deepseek,
                credentialAccount: "deepseek.apiKey",
                url: dsURL,
                sourceLabel: "DeepSeek 官方余额 API",
                http: http,
                credentials: keychain,
                mapper: AdditionalQuotaMappers.fromDeepSeekBalance
            )
        }
        map[.customCredits] = LocalOnlyPlaceholderAdapter(
            providerID: .customCredits,
            status: .disconnected,
            sourceLabel: "自定义积分网关",
            message: "请在 设置 → 数据源 配置网关地址与 API Key"
        )
        map[.claude] = LocalOnlyPlaceholderAdapter(
            providerID: .claude,
            status: .disconnected,
            sourceLabel: "Claude Code 本地日志 / 状态栏",
            message: "未检测到 ~/.claude 本地日志或状态栏快照"
        )
        map[.muse] = CLIOnlyProviderAdapter(
            providerID: .muse,
            binaryName: "muse",
            sourceLabel: "官方 muse CLI",
            commandRunner: cmd
        )
        map[.gemini] = LocalOnlyPlaceholderAdapter(
            providerID: .gemini,
            status: .disconnected,
            sourceLabel: "Gemini CLI 本地日志",
            message: "未检测到 ~/.gemini/tmp 会话日志（不抓取非官方客户端密钥）"
        )
        map[.doubao] = LocalOnlyPlaceholderAdapter(
            providerID: .doubao,
            status: .unsupported,
            sourceLabel: "不兼容私有 Cookie 接口",
            message: "出于隐私与稳定性考虑，Pulse 不读取桌面端私有 Cookie 或触发钥匙串解密"
        )
        self.adapters = map

        // Initialize empty placeholder states in provider order
        for p in ProviderID.allCases {
            quotaStates[p] = ProviderQuotaState(
                provider: p,
                health: ProviderHealthRecord(provider: p, status: p == .doubao ? .unsupported : .disconnected, sourceLabel: p.displayName),
                windows: []
            )
        }
    }

    public func start() {
        guard !isStarted else { return }
        isStarted = true
        launchAtLoginEnabled = LaunchAtLoginService.isEnabled

        Task {
            await loadCachedState()
            notificationPermissionLabel = await NotificationService.authorizationStatus()
            await refreshAll(force: true)
            updater.performLaunchCheckIfNeeded()
        }

        // Low-power file watcher for Codex sessions (near-zero idle CPU)
        let codexRoots = CodexJSONLParser.defaultSessionRoots()
        fileWatcher = DirectoryFileWatcher(directories: codexRoots, debounceSeconds: 2.0) { [weak self] in
            Task { @MainActor in
                await self?.refreshProvider(.codex, force: true)
            }
        }

        lifecycleMonitor = SystemLifecycleMonitor(
            onWake: { [weak self] in
                Task { @MainActor in
                    guard let self, self.preferences.wakeRefreshEnabled else { return }
                    await self.coordinator.resetBackoff()
                    await self.refreshAll(force: true)
                }
            },
            onNetworkRestored: { [weak self] in
                Task { @MainActor in
                    guard let self else { return }
                    self.isOnline = true
                    await self.coordinator.resetBackoff()
                    await self.refreshAll(force: true)
                }
            },
            onConnectivityChanged: { [weak self] online in
                Task { @MainActor in
                    self?.isOnline = online
                }
            }
        )
        lifecycleMonitor?.start()
        restartCadenceLoop()
    }

    public func stop() {
        isStarted = false
        cadenceTask?.cancel()
        cadenceTask = nil
        reloadTask?.cancel()
        reloadTask = nil
        fileWatcher?.stop()
        fileWatcher = nil
        lifecycleMonitor?.stop()
        lifecycleMonitor = nil
    }

    public func restartCadenceLoop() {
        cadenceTask?.cancel()
        let interval = max(15, preferences.refreshIntervalSeconds)
        cadenceTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(interval))
                guard !Task.isCancelled else { return }
                await self?.refreshAll(force: false)
            }
        }
    }

    public func loadCachedState() async {
        do {
            customPricingRules = try await store.fetchCustomPricingRules()
            var pe = PricingEngine.loadDefault()
            pe.customRules = customPricingRules
            pricingEngine = pe
            projectGroups = try await store.fetchProjectGroups()
            subscriptions = try await store.fetchSubscriptions()
            let healthMap = try await store.fetchAllHealth()
            let snaps = try await store.fetchLatestQuotaSnapshots()
            let grouped = Dictionary(grouping: snaps, by: \.provider)
            for p in ProviderID.allCases {
                let h = healthMap[p] ?? ProviderHealthRecord(provider: p, status: p == .doubao ? .unsupported : .disconnected, sourceLabel: p.displayName)
                quotaStates[p] = ProviderQuotaState(provider: p, health: h, windows: grouped[p] ?? [])
            }
            dbCursorCount = (try? await store.cursorCount()) ?? 0
            dbEventCount = (try? await store.eventCount()) ?? 0
            await reloadReports()
        } catch {
            lastErrorMessage = error.localizedDescription
        }
    }

    public func refreshAll(force: Bool = true) async {
        guard !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }

        let now = Date()
        var targets = preferences.trackedProviders
        // Always include providers whose window reset countdown just hit zero for confirmation
        let allWindows = quotaStates.values.flatMap(\.windows)
        targets.formUnion(await coordinator.windowsNeedingResetConfirmation(allWindows, now: now))

        for provider in preferences.providerOrder where targets.contains(provider) {
            await refreshSingleProviderLocked(provider, force: force, now: now)
        }
        // Keep untracked providers' statuses accurate if they are unsupported
        if !targets.contains(.doubao) {
            quotaStates[.doubao]?.health.status = .unsupported
        }
        lastUpdatedAt = Date()
        dbCursorCount = (try? await store.cursorCount()) ?? 0
        dbEventCount = (try? await store.eventCount()) ?? 0
        await reloadReports()
        writeWidgetSnapshot()
        await store.releaseMemory(checkpointWAL: false)
        PulseMemoryReclaimer.releaseUnusedMemory()
    }

    public func refreshProvider(_ provider: ProviderID, force: Bool = true) async {
        let now = Date()
        await refreshSingleProviderLocked(provider, force: force, now: now)
        lastUpdatedAt = Date()
        await reloadReports()
        writeWidgetSnapshot()
    }

    private func refreshSingleProviderLocked(_ provider: ProviderID, force: Bool, now: Date) async {
        guard let adapter = adapters[provider] else { return }
        guard await coordinator.canRefresh(provider, now: now, force: force) else { return }
        await coordinator.beginRefresh(provider, now: now)

        let result = await adapter.fetchQuota(now: now)
        let health = await coordinator.completeRefresh(
            provider,
            result: result,
            interval: preferences.refreshIntervalSeconds,
            now: now
        )
        try? await store.upsertHealth(health)
        if !result.windows.isEmpty {
            try? await store.insertQuotaSnapshots(result.windows)
        }
        let windowsToShow = !result.windows.isEmpty ? result.windows : (quotaStates[provider]?.windows ?? [])
        quotaStates[provider] = ProviderQuotaState(provider: provider, health: health, windows: windowsToShow)

        // Evaluate alerts strictly on fresh, non-stale, online results
        let isStale = health.status == .stale || health.status == .disconnected || health.status == .permissionDenied
        if !result.windows.isEmpty && !isStale && isOnline {
            let alerts = await alertEngine.evaluate(
                snapshots: result.windows,
                config: preferences.alertsConfig,
                isOnline: isOnline,
                isStale: isStale,
                store: store,
                now: now
            )
            if !alerts.isEmpty {
                await NotificationService.deliver(alerts)
            }
        }
    }

    public func setDashboardVisible(_ visible: Bool) {
        isDashboardVisible = visible
        if visible {
            Task { await reloadReports() }
        } else {
            reloadTask?.cancel()
            activeReport = .empty
            selectedBucketId = nil
            Task {
                await store.releaseMemory(checkpointWAL: false)
                PulseMemoryReclaimer.releaseUnusedMemory()
            }
        }
    }

    public func reloadReports() async {
        reloadTask?.cancel()
        let task = Task { [weak self] in
            guard let self else { return }
            let engine = AnalyticsEngine(pricing: self.pricingEngine)
            let todayRange = PulseDateHelpers.dateRange(for: .today)
            if let summary = try? await engine.buildTodaySummary(
                store: self.store,
                startDate: todayRange.start,
                endDate: todayRange.end
            ) {
                guard !Task.isCancelled else { return }
                self.todaySummary = summary
            }

            guard self.isDashboardVisible else { return }

            let activeRange = PulseDateHelpers.dateRange(
                for: self.selectedRangePreset,
                customStart: self.customStartDate,
                customEnd: self.customEndDate
            )
            if let report = try? await engine.buildReport(
                store: self.store,
                startDate: activeRange.start,
                endDate: activeRange.end,
                isHourly: activeRange.isHourly,
                projectGroups: self.projectGroups,
                subscriptions: self.subscriptions,
                selectedBucketId: self.selectedBucketId,
                projectSearchQuery: self.projectSearchQuery
            ) {
                guard !Task.isCancelled, self.isDashboardVisible else { return }
                self.activeReport = report
            }
        }
        reloadTask = task
        await task.value
    }

    // MARK: - User Mutations

    public func primaryWindow(for provider: ProviderID) -> QuotaWindowSnapshot? {
        guard let state = quotaStates[provider] else { return nil }
        let nonEmpty = state.windows.filter { !$0.isEmptyPool }.sorted { $0.capturedAt > $1.capturedAt }
        if provider == .antigravity {
            let pool = preferences.antigravityPinnedPoolId
            return nonEmpty.first { $0.poolId == pool && $0.windowId == "session" }
                ?? nonEmpty.first { $0.poolId == pool }
                ?? nonEmpty.first
        }
        let metric = preferences.pinnedMetricByProvider[provider] ?? "session"
        return nonEmpty.first { $0.poolId == "codex" && $0.windowId == metric }
            ?? nonEmpty.first { $0.windowId == metric }
            ?? nonEmpty.first
    }

    public func saveProjectGroup(_ group: ProjectGroup) async {
        try? await store.upsertProjectGroup(group)
        projectGroups = (try? await store.fetchProjectGroups()) ?? []
        await reloadReports()
    }

    public func deleteProjectGroup(id: String) async {
        try? await store.deleteProjectGroup(id: id)
        projectGroups = (try? await store.fetchProjectGroups()) ?? []
        await reloadReports()
    }

    public func saveCustomPricing(_ rule: CustomPricingRecord) async {
        try? await store.upsertCustomPricingRule(rule)
        customPricingRules = (try? await store.fetchCustomPricingRules()) ?? []
        var pe = PricingEngine.loadDefault()
        pe.customRules = customPricingRules
        pricingEngine = pe
        await reloadReports()
    }

    public func deleteCustomPricing(id: String) async {
        try? await store.deleteCustomPricingRule(id: id)
        customPricingRules = (try? await store.fetchCustomPricingRules()) ?? []
        var pe = PricingEngine.loadDefault()
        pe.customRules = customPricingRules
        pricingEngine = pe
        await reloadReports()
    }

    public func saveSubscription(_ sub: SubscriptionConfig) async {
        try? await store.upsertSubscription(sub)
        subscriptions = (try? await store.fetchSubscriptions()) ?? []
        await reloadReports()
    }

    public func setLaunchAtLogin(_ enabled: Bool) {
        do {
            try LaunchAtLoginService.setEnabled(enabled)
            launchAtLoginEnabled = LaunchAtLoginService.isEnabled
        } catch {
            lastErrorMessage = "开机自启设置失败：\(error.localizedDescription)"
        }
    }

    public func requestNotificationPermission() async {
        _ = await NotificationService.requestPermissionIfNeeded()
        notificationPermissionLabel = await NotificationService.authorizationStatus()
    }

    public func importAntigravityQuotaJSON(from url: URL) async -> Bool {
        guard let data = try? Data(contentsOf: url) else { return false }
        let cliWindows = AntigravityQuotaMapper.fromOfficialCLIJSON(data)
        let statusWindows = cliWindows.isEmpty ? AntigravityQuotaMapper.fromStatuslineJSON(data) : cliWindows
        guard !statusWindows.isEmpty else {
            lastErrorMessage = "导入文件不包含有效的 Antigravity 配额字段"
            return false
        }
        try? await store.insertQuotaSnapshots(statusWindows)
        let health = ProviderHealthRecord(provider: .antigravity, status: .normal, sourceLabel: "手动导入 JSON", lastAttemptAt: Date(), lastSuccessAt: Date(), missedRefreshes: 0)
        try? await store.upsertHealth(health)
        quotaStates[.antigravity] = ProviderQuotaState(provider: .antigravity, health: health, windows: statusWindows)
        lastUpdatedAt = Date()
        writeWidgetSnapshot()
        return true
    }

    public func exportData(format: ExportFormat, to url: URL) async throws {
        let range = PulseDateHelpers.dateRange(for: selectedRangePreset, customStart: customStartDate, customEnd: customEndDate)
        let data: Data
        switch format {
        case .json:
            data = try await store.exportJSON(from: range.start, to: range.end)
        case .csv:
            data = try await store.exportCSV(from: range.start, to: range.end)
        }
        try data.write(to: url, options: .atomic)
    }

    public func clearAllPulseData() async {
        try? await store.clearAllPulseData()
        await loadCachedState()
        writeWidgetSnapshot()
    }

    public func writeWidgetSnapshot() {
        let entries: [PulseWidgetQuotaEntry] = preferences.menuBarVisibleProviders.compactMap { pid in
            guard let state = quotaStates[pid] else { return nil }
            let w = primaryWindow(for: pid)
            return PulseWidgetQuotaEntry(
                id: pid.rawValue,
                providerName: pid.displayName,
                abbreviation: pid.menuBarAbbreviation,
                poolName: w?.poolName ?? pid.displayName,
                windowLabel: w?.windowLabel ?? "未连接",
                remainingPercent: w?.remainingPercent,
                resetsAt: w?.resetsAt,
                isStale: state.health.status == .stale
            )
        }
        let snap = PulseWidgetSnapshot(
            updatedAt: Date(),
            todayTotalTokens: todaySummary.totalTokens,
            todayEstimatedAPIEquivalentUSD: todaySummary.estimatedAPIEquivalentUSD,
            todayHasUnpricedUsage: todaySummary.hasUnpricedUsage,
            quotas: entries
        )
        try? snap.writeAtomically()
    }
}

public enum ExportFormat: String, Sendable {
    case json
    case csv
}
