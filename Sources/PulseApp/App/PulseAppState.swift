import AppKit
import Foundation
import Observation
import PulseCore
import PulseMacServices
import PulseWidgetShared
import WidgetKit

public enum MenuBarDisplayStyle: String, CaseIterable, Identifiable, Codable, Sendable {
    case dualCompact = "dualCompact"
    case singlePrimary = "singlePrimary"
    case iconOnly = "iconOnly"
    case withTodayStats = "withTodayStats"

    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .dualCompact: "图标 + 并列数值（推荐）"
        case .singlePrimary: "单平台主指标"
        case .iconOnly: "仅图标"
        case .withTodayStats: "附加今日 Token 与估值"
        }
    }
}

enum MenuBarDensity: String, CaseIterable {
    case standard, compact, minimal
    var title: String {
        switch self {
        case .standard: "标准"
        case .compact: "精简"
        case .minimal: "极简"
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
    public var tokenUnitStyle: TokenUnitStyle {
        didSet { defaults.set(tokenUnitStyle.rawValue, forKey: "display.tokenUnitStyle") }
    }
    public var appearanceMode: AppAppearanceMode {
        didSet { defaults.set(appearanceMode.rawValue, forKey: "display.appearanceMode") }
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
    var menuBarDensity: MenuBarDensity {
        didSet { defaults.set(menuBarDensity.rawValue, forKey: "menuBar.density") }
    }
    private var accountLabels: [String: Bool] {
        didSet { defaults.set(accountLabels, forKey: "menuBar.accountLabels") }
    }
    var showMenuBarAccount: Bool {
        get { accountLabels[menuBarDensity.rawValue] ?? (menuBarDensity == .standard) }
        set { accountLabels[menuBarDensity.rawValue] = newValue }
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
    public var menuBarMetricSelections: [ProviderID: [MenuBarMetricID]] {
        didSet {
            let encoded = Dictionary(uniqueKeysWithValues: menuBarMetricSelections.map { ($0.key.rawValue, $0.value.map(\.rawValue)) })
            defaults.set(encoded, forKey: "providers.menuBarMetrics.v2")
        }
    }
    public var pinnedMetricByProvider: [ProviderID: String] {
        didSet {
            let raw = Dictionary(uniqueKeysWithValues: pinnedMetricByProvider.map { ($0.key.rawValue, $0.value) })
            defaults.set(raw, forKey: "providers.pinnedMetric")
        }
    }
    public var hiddenAntigravityPools: Set<String> {
        didSet { defaults.set(hiddenAntigravityPools.sorted(), forKey: "antigravity.hiddenQuotaPools") }
    }

    public var antigravityPinnedPoolId: String {
        didSet { defaults.set(antigravityPinnedPoolId, forKey: "antigravity.pinnedPoolId") }
    }
    public var watchedQuotaPath: String {
        didSet { defaults.set(watchedQuotaPath, forKey: "antigravity.watchFile") }
    }
    public var codexMenuPin: String? {
        didSet { defaults.set(codexMenuPin, forKey: "codex.menuAccount") }
    }
    public var codexNotes: [String: String] {
        didSet { defaults.set(codexNotes, forKey: "codex.accountNotes") }
    }
    public var codexOnlineOptIn: Bool {
        didSet { defaults.set(codexOnlineOptIn, forKey: "codex.onlineOptIn") }
    }
    public var autoAuthEnabled: Bool {
        didSet { defaults.set(autoAuthEnabled, forKey: "auth.autoReadLocal.v2") }
    }
    public var claudeOnlineOptIn: Bool {
        didSet { defaults.set(claudeOnlineOptIn, forKey: "claude.onlineOptIn") }
    }
    public var claudeReadUsageCache: Bool {
        didSet { defaults.set(claudeReadUsageCache, forKey: "claude.readUsageCache") }
    }
    public var claudeDetectDesktop: Bool {
        didSet { defaults.set(claudeDetectDesktop, forKey: "claude.detectDesktop") }
    }
    public var claudeExtraLogRoots: [String] {
        didSet { defaults.set(claudeExtraLogRoots, forKey: "claude.extraLogRoots") }
    }
    public var sharingEnabled: Bool {
        didSet { defaults.set(sharingEnabled, forKey: "sharing.usageJSON.enabled") }
    }
    public var customGatewayURL: String {
        didSet { defaults.set(customGatewayURL, forKey: "customCredits.baseURL") }
    }
    public var customGatewayName: String {
        didSet { defaults.set(customGatewayName, forKey: "customCredits.displayName") }
    }
    public var customGatewayWeeklyLimit: String {
        didSet { defaults.set(customGatewayWeeklyLimit, forKey: "customCredits.weeklyLimit") }
    }
    public var customGatewayMonthlyLimit: String {
        didSet { defaults.set(customGatewayMonthlyLimit, forKey: "customCredits.monthlyLimit") }
    }
    public var gatewayDerive: Bool {
        didSet { defaults.set(gatewayDerive, forKey: "customCredits.derive") }
    }
    public var gatewayWeekStart: Int {
        didSet { defaults.set(gatewayWeekStart, forKey: "customCredits.weekStart") }
    }
    public var gatewayMonthStart: Int {
        didSet { defaults.set(gatewayMonthStart, forKey: "customCredits.monthStart") }
    }
    public var gatewayLocalTime: Bool {
        didSet { defaults.set(gatewayLocalTime, forKey: "customCredits.localTime") }
    }
    public var customGatewayDailyLimit: String {
        didSet { defaults.set(customGatewayDailyLimit, forKey: "customCredits.dailyLimit") }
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
        self.codexMenuPin = defaults.string(forKey: "codex.menuAccount")
        self.codexNotes = defaults.dictionary(forKey: "codex.accountNotes") as? [String: String] ?? [:]
        self.displayStyle = MenuBarDisplayStyle(rawValue: defaults.string(forKey: "menuBar.displayStyle") ?? "") ?? .dualCompact
        self.valueMode = UsageValueMode(rawValue: defaults.string(forKey: "menuBar.valueMode") ?? "") ?? .remaining
        self.tokenUnitStyle = TokenUnitStyle(rawValue: defaults.string(forKey: "display.tokenUnitStyle") ?? "") ?? .english
        self.appearanceMode = AppAppearanceMode(rawValue: defaults.string(forKey: "display.appearanceMode") ?? "") ?? .system
        let savedInterval = defaults.double(forKey: "refresh.intervalSeconds")
        self.refreshIntervalSeconds = savedInterval >= 15 ? savedInterval : 60
        self.wakeRefreshEnabled = defaults.object(forKey: "refresh.onWake") as? Bool ?? true
        self.currency = CurrencyCode(rawValue: defaults.string(forKey: "display.currency") ?? "") ?? .USD
        self.menuBarDensity = MenuBarDensity(rawValue: defaults.string(forKey: "menuBar.density") ?? "") ?? .standard
        self.accountLabels = defaults.dictionary(forKey: "menuBar.accountLabels") as? [String: Bool] ?? [:]
        self.compactMenuBar = defaults.object(forKey: "menuBar.compact") as? Bool ?? false

        if let rawTracked = defaults.stringArray(forKey: "providers.tracked") {
            self.trackedProviders = Set(rawTracked.compactMap(ProviderID.init(rawValue:)))
        } else {
            // Auto-detect locally installed AI tools on first launch
            var detected: Set<ProviderID> = [.codex, .antigravity]
            let home = FileManager.default.homeDirectoryForCurrentUser
            if FileManager.default.fileExists(atPath: home.appendingPathComponent(".dsh").path) {
                detected.insert(.deepseek)
            }
            if FileManager.default.fileExists(atPath: home.appendingPathComponent(".claude").path) {
                detected.insert(.claude)
            }
            if FileManager.default.fileExists(atPath: home.appendingPathComponent(".gemini/tmp").path) {
                detected.insert(.gemini)
            }
            if FileManager.default.fileExists(atPath: home.appendingPathComponent(".local/share/opencode/opencode.db").path) {
                detected.insert(.opencode)
            }
            self.trackedProviders = detected
        }

        if let rawVisible = defaults.stringArray(forKey: "providers.menuBarVisible") {
            self.menuBarVisibleProviders = rawVisible.compactMap(ProviderID.init(rawValue:))
        } else {
            self.menuBarVisibleProviders = [.codex, .antigravity]
        }

        if let rawOrder = defaults.stringArray(forKey: "providers.order") {
            var seen = Set<ProviderID>()
            var ordered = rawOrder.compactMap(ProviderID.init(rawValue:)).filter { seen.insert($0).inserted }
            for p in ProviderID.allCases where !ordered.contains(p) { ordered.append(p) }
            self.providerOrder = ordered
        } else {
            self.providerOrder = ProviderID.allCases
        }

        if let rawMetrics = defaults.dictionary(forKey: "providers.menuBarMetrics.v2") as? [String: [String]] {
            var map: [ProviderID: [MenuBarMetricID]] = [:]
            for (k, arr) in rawMetrics {
                if let p = ProviderID(rawValue: k) {
                    map[p] = arr.compactMap(MenuBarMetricID.init(rawValue:))
                }
            }
            // Ignore legacy balance pins. Keep a user's existing usage pin.
            if let metrics = map[.deepseek], metrics.contains(.balance) {
                map[.deepseek] = [.todayTokens]
            }
            self.menuBarMetricSelections = map
        } else {
            self.menuBarMetricSelections = [
                .codex: [.session],
                .antigravity: [.session, .weekly],
                .deepseek: [.todayTokens],
                .claude: [.session]
            ]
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

        self.hiddenAntigravityPools = Set(defaults.stringArray(forKey: "antigravity.hiddenQuotaPools") ?? [])
        self.antigravityPinnedPoolId = defaults.string(forKey: "antigravity.pinnedPoolId") ?? "gemini"
        self.watchedQuotaPath = defaults.string(forKey: "antigravity.watchFile") ?? ""
        self.codexOnlineOptIn = defaults.object(forKey: "codex.onlineOptIn") as? Bool ?? true
        self.autoAuthEnabled = defaults.object(forKey: "auth.autoReadLocal.v2") as? Bool ?? true
        self.claudeOnlineOptIn = defaults.bool(forKey: "claude.onlineOptIn")
        self.claudeReadUsageCache = defaults.bool(forKey: "claude.readUsageCache")
        self.claudeDetectDesktop = defaults.bool(forKey: "claude.detectDesktop")
        self.claudeExtraLogRoots = defaults.stringArray(forKey: "claude.extraLogRoots") ?? []
        self.sharingEnabled = defaults.bool(forKey: "sharing.usageJSON.enabled")
        self.customGatewayURL = defaults.string(forKey: "customCredits.baseURL") ?? ""
        self.customGatewayName = defaults.string(forKey: "customCredits.displayName") ?? "自定义积分网关"
        self.customGatewayWeeklyLimit = defaults.string(forKey: "customCredits.weeklyLimit") ?? ""
        self.customGatewayMonthlyLimit = defaults.string(forKey: "customCredits.monthlyLimit") ?? ""
        self.gatewayDerive = defaults.bool(forKey: "customCredits.derive")
        self.gatewayWeekStart = defaults.object(forKey: "customCredits.weekStart") as? Int ?? 2
        self.gatewayMonthStart = defaults.object(forKey: "customCredits.monthStart") as? Int ?? 1
        self.gatewayLocalTime = defaults.bool(forKey: "customCredits.localTime")
        self.customGatewayDailyLimit = defaults.string(forKey: "customCredits.dailyLimit") ?? ""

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
    public let serviceStatusClient: ServiceStatusClient
    public var updater: PulseUpdateManager

    private var quotaPaces: [String: QuotaPace] = [:]

    func pace(_ w: QuotaWindowSnapshot, now: Date = Date()) -> QuotaPace? {
        let state = w.provider == .codex ? codexStates[w.accountHash] ?? quotaStates[w.provider] : quotaStates[w.provider]
        guard isOnline, let state, !state.hasRefreshIssue, let pace = quotaPaces[w.id],
              pace.window == w, pace.isFresh(at: now) else { return nil }
        return pace
    }

    func forecast(_ w: QuotaWindowSnapshot, now: Date = Date()) -> Date? {
        pace(w, now: now)?.exhaustion(at: now)
    }

    public private(set) var quotaStates: [ProviderID: ProviderQuotaState] = [:]
    public private(set) var todaySummary: TodayMenuSummary = .empty
    public private(set) var recent30dByProvider: [ProviderID: (tokens: Int64, sessions: Int)] = [:]
    public private(set) var providersWithUsageEvents: Set<ProviderID> = []
    public private(set) var lifetimeStats: LifetimeOverviewStats = .empty
    public private(set) var activeReport: AnalyticsReport = .empty
    public private(set) var unfilteredRangeReport: AnalyticsReport = .empty
    public private(set) var heatmapCells: [DailyHeatmapCell] = []
    public private(set) var serviceStatuses: [ProviderServiceStatus] = []
    public private(set) var exchangeRates: [CurrencyCode: Double] = LiveExchangeRateStore.loadCachedRates()
    public private(set) var diskSnapshot: DiskStorageSnapshot?
    public private(set) var isScanningDisk = false
    public private(set) var isDashboardVisible = false
    public private(set) var projectGroups: [ProjectGroup] = []
    public private(set) var customPricingRules: [CustomPricingRecord] = []
    public private(set) var subscriptions: [SubscriptionConfig] = []
    private var pricingRevision: UInt64 = 0
    private var widgetCache: (key: String, metrics: WidgetMetricsBundle)?
    private var lastWidgetWrite: (key: String, snapshot: PulseWidgetSnapshot)?
    private var lastUsageRefreshKey: String?
    private var widgetGeneration: UInt64 = 0
    public private(set) var pricingEngine: PricingEngine = .loadDefault() {
        didSet { pricingRevision &+= 1 }
    }
    public private(set) var openRouterUpdatedAt: Date? = PricingEngine.openRouterCacheUpdatedAt()

    public private(set) var isRefreshing = false
    public private(set) var isOnline = true
    public private(set) var lastUpdatedAt: Date?
    public private(set) var dbCursorCount = 0
    public private(set) var dbEventCount = 0
    public private(set) var notificationPermissionLabel = "未请求"
    public private(set) var launchAtLoginEnabled = false
    public private(set) var launchAtLoginRequiresApproval = false
    public private(set) var lastErrorMessage: String?

    private static let savedRangeKey = "dashboard.lastCustomInterval"
    private static let savedPresetKey = "dashboard.selectedRangePreset"

    public var selectedRangePreset: TimeRangePreset = .days30 {
        didSet { UserDefaults.standard.set(selectedRangePreset.rawValue, forKey: Self.savedPresetKey) }
    }
    public var selectedProviderFilter: ProviderID?
    public var customStartDate: Date = Calendar.current.date(byAdding: .day, value: -29, to: Date()) ?? Date()
    public var customEndDate: Date = Date()
    public var savedCustomInterval: DateInterval?
    public var selectedBucketId: String?
    public var projectSearchQuery: String = ""
    var pricingDraft: String?
    var settingsDestination: SettingsSection?
    public var selectedProject: ProjectChoice?
    public var selectedCompany: ModelCompany?
    var rangeHeatmap = true
    var heatmapAnchor: Date {
        guard rangeHeatmap, selectedRangePreset == .custom, activeReport.endDate > activeReport.startDate else { return Date() }
        return min(Date(), activeReport.endDate.addingTimeInterval(-1))
    }
    var visibleDays: [DailyHeatmapCell] {
        let cal = Calendar.current
        let anchor = cal.startOfDay(for: heatmapAnchor)
        let count = 364 + (cal.component(.weekday, from: anchor) + 5) % 7
        let first = cal.date(byAdding: .day, value: -count, to: anchor) ?? anchor
        return (rangeHeatmap ? activeReport.days : heatmapCells).filter { $0.date >= first && $0.date <= anchor }
    }
    private var heatmapSelection: UsageSelection?
    var currentSelection: UsageSelection {
        UsageSelection(provider: selectedProviderFilter, query: projectSearchQuery, projectID: selectedProject?.id,
                       company: selectedCompany, calendar: .current)
    }
    var reportRange: (start: Date, end: Date, isHourly: Bool) {
        PulseDateHelpers.dateRange(for: selectedRangePreset, customStart: customStartDate, customEnd: customEndDate, exclusiveEnd: true)
    }
    func selectInterval(_ range: DateInterval) {
        customStartDate = range.start
        customEndDate = range.end
        selectedRangePreset = .custom
        selectedBucketId = nil
        Task { await reloadReports(refreshData: false) }
    }
    func saveAndSelectCustomInterval(_ interval: DateInterval) {
        savedCustomInterval = interval
        UserDefaults.standard.set([interval.start, interval.end], forKey: Self.savedRangeKey)
        selectInterval(interval)
    }
    func selectSavedCustomInterval() {
        guard let saved = savedCustomInterval else { return }
        selectInterval(saved)
    }
    func clearSavedCustomInterval() {
        savedCustomInterval = nil
        UserDefaults.standard.removeObject(forKey: Self.savedRangeKey)
        if selectedRangePreset == .custom {
            selectedRangePreset = .days30
            selectedBucketId = nil
            Task { await reloadReports(refreshData: false) }
        }
    }
    public func clearDrilldown() {
        selectedProject = nil
        selectedCompany = nil
        selectedBucketId = nil
        projectSearchQuery = ""
    }

    private var cadenceTask: Task<Void, Never>?
    private var summaryNeedsRefresh = true
    private var overviewNeedsRefresh = true
    private var reloadTask: Task<Void, Never>?
    private var statusLineWatcher: DirectoryFileWatcher?
    private var fileWatcher: DirectoryFileWatcher?
    private var loginWatcher: DirectoryFileWatcher?
    private var desktopFocus: CodexDesktopFocus?
    private var accountChangeTask: Task<Void, Never>?
    private var needsCodexRefresh = false
    public private(set) var codexDirectory = CodexAccountDirectory()
    public private(set) var codexStates: [String: ProviderQuotaState] = [:]
    public private(set) var activeCodexID: String?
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
        self.serviceStatusClient = ServiceStatusClient(http: self.httpClient)

        var restoredCustomInterval: DateInterval?
        if let dates = UserDefaults.standard.array(forKey: Self.savedRangeKey) as? [Date],
           dates.count == 2, dates[0] < dates[1], dates[0] <= Date() {
            let saved = DateInterval(start: dates[0], end: dates[1])
            restoredCustomInterval = saved
            self.savedCustomInterval = saved
            self.customStartDate = saved.start
            self.customEndDate = saved.end
        }
        if let rawPreset = UserDefaults.standard.string(forKey: Self.savedPresetKey),
           let preset = TimeRangePreset(rawValue: rawPreset),
           preset != .custom || restoredCustomInterval != nil {
            self.selectedRangePreset = preset
        }

        let keychain = self.keychain
        let http = self.httpClient
        let cmd = self.commandRunner

        let codexOnlineReader: @Sendable () -> Bool = {
            if UserDefaults.standard.object(forKey: "codex.onlineOptIn") == nil { return true }
            return UserDefaults.standard.bool(forKey: "codex.onlineOptIn")
        }
        let autoAuthReader: @Sendable () -> Bool = {
            if UserDefaults.standard.object(forKey: "auth.autoReadLocal.v2") == nil { return true }
            return UserDefaults.standard.bool(forKey: "auth.autoReadLocal.v2")
        }
        let gatewayConfigReader: @Sendable () -> CustomCreditsGatewayConfig = {
            let d = UserDefaults.standard
            func amount(_ key: String) -> Double? {
                let value = (d.string(forKey: "customCredits." + key) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                return value.isEmpty ? nil : Double(value) ?? .nan
            }
            return CustomCreditsGatewayConfig(
                baseURL: d.string(forKey: "customCredits.baseURL") ?? "",
                displayName: d.string(forKey: "customCredits.displayName") ?? "自定义积分网关",
                dailyLimit: amount("dailyLimit"), weeklyLimit: amount("weeklyLimit"), monthlyLimit: amount("monthlyLimit"),
                deriveLimits: d.bool(forKey: "customCredits.derive"),
                weekStart: d.integer(forKey: "customCredits.weekStart"), monthStart: d.integer(forKey: "customCredits.monthStart"),
                timeZone: d.bool(forKey: "customCredits.localTime") ? .current : TimeZone(secondsFromGMT: 28800)!
            )
        }

        var map: [ProviderID: any ProviderAdapter] = [:]
        map[.codex] = CodexProviderAdapter(
            store: store,
            zstd: SystemZstdDecompressor(),
            http: http,
            credentials: keychain,
            autoAuthEnabled: autoAuthReader,
            onlineEnabled: codexOnlineReader
        )
        map[.antigravity] = AntigravityProviderAdapter(
            commandRunner: cmd,
            store: store,
            http: http,
            credentials: keychain,
            autoAuthEnabled: autoAuthReader
        )
        map[.deepseek] = DeepSeekProviderAdapter(
            store: store,
            zstd: SystemZstdDecompressor(),
            http: http,
            credentials: keychain,
            commandRunner: cmd
        )
        map[.claude] = ClaudeProviderAdapter(
            store: store,
            http: http,
            commandRunner: cmd,
            autoAuthEnabled: { UserDefaults.standard.bool(forKey: "claude.onlineOptIn") && autoAuthReader() },
            sourceOptions: {
                let d = UserDefaults.standard
                return ClaudeSourceOptions(
                    detectDesktop: d.bool(forKey: "claude.detectDesktop"),
                    readUsageCache: d.bool(forKey: "claude.readUsageCache"),
                    extraRoots: d.stringArray(forKey: "claude.extraLogRoots") ?? []
                )
            }
        )
        map[.gemini] = GeminiCLIProviderAdapter(store: store)
        map[.opencode] = OpenCodeProviderAdapter(store: store)
        map[.commandCode] = CommandCodeProviderAdapter(
            store: store,
            http: http,
            credentials: keychain,
            commandRunner: cmd
        )
        map[.tokenHarbor] = TokenHarborProviderAdapter(
            http: http,
            credentials: keychain,
            commandRunner: cmd
        )
        map[.customCredits] = CustomCreditsProviderAdapter(
            http: http,
            credentials: keychain,
            configProvider: gatewayConfigReader
        )
        map[.muse] = MuseProviderAdapter(commandRunner: cmd)
        map[.cursor] = LocalOnlyPlaceholderAdapter(
            providerID: .cursor,
            status: .disconnected,
            sourceLabel: "Cursor（即将支持）",
            message: "后续版本将接入 Cursor Connect RPC 配额"
        )
        map[.copilot] = LocalOnlyPlaceholderAdapter(
            providerID: .copilot,
            status: .disconnected,
            sourceLabel: "GitHub Copilot（即将支持）",
            message: "后续版本将接入 Copilot 配额快照"
        )
        map[.doubao] = LocalOnlyPlaceholderAdapter(
            providerID: .doubao,
            status: .unsupported,
            sourceLabel: "不兼容私有 Cookie 接口",
            message: "出于隐私与稳定性考虑，Pulse 不读取桌面端私有 Cookie 或触发钥匙串解密"
        )
        self.adapters = map

        for p in ProviderID.allCases {
            quotaStates[p] = ProviderQuotaState(
                provider: p,
                health: ProviderHealthRecord(provider: p, status: p == .doubao ? .unsupported : .disconnected, sourceLabel: p.displayName),
                windows: []
            )
        }
        applyAppearance()
    }

    public func start() {
        guard !isStarted else { return }
        isStarted = true
        syncLaunchAtLoginState()
        startCodexObservation()

        Task.detached(priority: .utility) {
            LoginShellEnvironment.shared.prewarm()
        }

        Task {
            await loadCachedState()
            notificationPermissionLabel = await NotificationService.authorizationStatus()
            await refreshAll(force: true)
            await refreshServiceStatuses(force: false)
            if !PricingEngine.isOpenRouterCacheFresh() {
                await syncOpenRouterPricing()
            }
            if !LiveExchangeRateStore.isCacheFresh() {
                await syncExchangeRates()
            }
            updater.performLaunchCheckIfNeeded()
        }

        NotificationCenter.default.addObserver(forName: .NSCalendarDayChanged, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.selectedBucketId = nil
                await self.reloadReports()
                await self.refreshWidgetSnapshot()
                self.writeSharedUsageJSONIfEnabled()
            }
        }

        NotificationCenter.default.addObserver(forName: .NSSystemTimeZoneDidChange, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.selectedBucketId = nil
                await self.reloadReports()
                await self.refreshWidgetSnapshot()
            }
        }

        // Low-power recursive FSEvents watcher covering Codex, Antigravity, DSH, Claude, Gemini CLI
        let home = FileManager.default.homeDirectoryForCurrentUser
        var watchRoots = CodexJSONLParser.defaultSessionRoots(home: home)
        watchRoots.append(home.appendingPathComponent(".gemini/antigravity/brain"))
        watchRoots.append(home.appendingPathComponent(".dsh/sessions"))
        watchRoots.append(home.appendingPathComponent(".claude/projects"))
        let statusDirectory = ClaudeStatusLine.directory(home: home)
        try? FileManager.default.createDirectory(at: statusDirectory, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        statusLineWatcher = DirectoryFileWatcher(directories: [statusDirectory], debounceSeconds: 2) { [weak self] in
            Task { @MainActor in
                guard let self, self.preferences.trackedProviders.contains(.claude) else { return }
                await self.refreshProvider(.claude)
            }
        }
        watchRoots.append(home.appendingPathComponent(".gemini/tmp"))
        fileWatcher = DirectoryFileWatcher(directories: watchRoots, debounceSeconds: 2.5) { [weak self] in
            Task { @MainActor in
                await self?.refreshAll(force: false)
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
        desktopFocus?.stop()
        desktopFocus = nil
        loginWatcher?.stop()
        loginWatcher = nil
        accountChangeTask?.cancel()
        accountChangeTask = nil
        statusLineWatcher?.stop()
        statusLineWatcher = nil
        fileWatcher?.stop()
        fileWatcher = nil
        lifecycleMonitor?.stop()
        lifecycleMonitor = nil
        if preferences.sharingEnabled {
            UsageSharingExporter.remove()
        }
    }

    public func applyAppearance() {
        switch preferences.appearanceMode {
        case .system: NSApp.appearance = nil
        case .light: NSApp.appearance = NSAppearance(named: .aqua)
        case .dark: NSApp.appearance = NSAppearance(named: .darkAqua)
        }
    }

    public func syncLaunchAtLoginState() {
        launchAtLoginEnabled = LaunchAtLoginService.isEnabled
        launchAtLoginRequiresApproval = LaunchAtLoginService.requiresApproval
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
                if p == .codex, let adapter = adapters[.codex] as? CodexProviderAdapter {
                    let directory = await adapter.accountDirectory()
                    if !directory.accounts.isEmpty || preferences.autoAuthEnabled {
                        codexStates.removeAll()
                        installCodexDirectory(directory, cached: grouped[.codex] ?? [])
                        continue
                    }
                }
                let h = healthMap[p] ?? ProviderHealthRecord(provider: p, status: p == .doubao ? .unsupported : .disconnected, sourceLabel: p.displayName)
                quotaStates[p] = ProviderQuotaState(provider: p, health: h, windows: p == .customCredits ? [] : grouped[p] ?? [])
            }
            dbCursorCount = (try? await store.cursorCount()) ?? 0
            dbEventCount = (try? await store.eventCount()) ?? 0
            await reloadReports()
            await refreshWidgetSnapshot()
        } catch {
            lastErrorMessage = error.localizedDescription
        }
    }

    /// Parallel single-flight refresh across all tracked providers.
    public func refreshAll(force: Bool = true) async {
        guard !isRefreshing else { return }
        isRefreshing = true
        defer {
            isRefreshing = false
            runPendingCodexRefresh()
        }

        let now = Date()
        let targets = preferences.trackedProviders
        if targets.contains(.antigravity) { await refreshWatchedQuota() }


        let targetList = preferences.providerOrder.filter { targets.contains($0) }
        var didFetch = false
        await withTaskGroup(of: (ProviderID, ProviderFetchResult)?.self) { group in
            for provider in targetList {
                guard let adapter = adapters[provider] else { continue }
                let coord = self.coordinator
                group.addTask {
                    guard await coord.claimRefresh(provider, now: now, force: force) else { return nil }
                    if let agy = adapter as? AntigravityProviderAdapter {
                        return (provider, await agy.fetchQuota(now: now, force: force))
                    }
                    let res = await adapter.fetchQuota(now: now)
                    return (provider, res)
                }
            }
            for await item in group {
                if let (provider, result) = item {
                    didFetch = true
                    await applyFetchResult(provider, result: result, now: now)
                }
            }
        }


        guard didFetch else { return }
        if !targets.contains(.doubao) {
            quotaStates[.doubao]?.health.status = .unsupported
        }
        lastUpdatedAt = Date()
        dbCursorCount = (try? await store.cursorCount()) ?? 0
        dbEventCount = (try? await store.eventCount()) ?? 0
        await reloadUsageIfNeeded(force: force)
        await refreshWidgetSnapshot()
        writeSharedUsageJSONIfEnabled()
        await store.releaseMemory(checkpointWAL: false)
        PulseMemoryReclaimer.releaseUnusedMemory()
    }

    public private(set) var refreshingProviders = Set<ProviderID>()

    public func refreshProvider(_ provider: ProviderID, force: Bool = true) async {
        guard let adapter = adapters[provider] else { return }
        let now = Date()
        guard await coordinator.claimRefresh(provider, now: now, force: force) else { return }
        refreshingProviders.insert(provider)
        defer {
            refreshingProviders.remove(provider)
            if provider == .codex { runPendingCodexRefresh() }
        }
        if provider == .antigravity { await refreshWatchedQuota() }
        let result: ProviderFetchResult
        if let agy = adapter as? AntigravityProviderAdapter {
            result = await agy.fetchQuota(now: now, force: force)
        } else {
            result = await adapter.fetchQuota(now: now)
        }
        await applyFetchResult(provider, result: result, now: now)
        lastUpdatedAt = Date()
        dbCursorCount = (try? await store.cursorCount()) ?? 0
        dbEventCount = (try? await store.eventCount()) ?? 0
        await reloadUsageIfNeeded(force: force)
        await refreshWidgetSnapshot()
        writeSharedUsageJSONIfEnabled()
    }

    private func applyFetchResult(_ provider: ProviderID, result: ProviderFetchResult, now: Date) async {
        let health = await coordinator.completeRefresh(
            provider,
            result: result,
            interval: preferences.refreshIntervalSeconds,
            now: now
        )
        try? await store.upsertHealth(health)
        let localClaudeCache = ["claude_usage_cache", "claude_statusline", "claude_desktop_history"].contains(result.windows.first?.sourceKind ?? "")
        if !localClaudeCache && !result.windows.isEmpty && result.windows != quotaStates[provider]?.windows {
            try? await store.insertQuotaSnapshots(result.windows)
        }
        if provider == .codex, let report = result.codexAccounts, let adapter = adapters[.codex] as? CodexProviderAdapter {
            let directory = await adapter.accountDirectory()
            if directory != report.directory { needsCodexRefresh = true }
            codexStates = report.states.filter { key, state in
                directory.contains(key) && (preferences.codexOnlineOptIn || state.windows.allSatisfy { $0.sourceKind != "codex_wham_api" })
            }
            installCodexDirectory(directory)
        } else {
            if provider == .codex {
                codexStates.removeAll()
                codexDirectory = .init()
                activeCodexID = nil
            }
            let windowsToShow = provider == .claude || provider == .customCredits || result.status == .normal || !result.windows.isEmpty
                ? result.windows : (quotaStates[provider]?.windows ?? [])
            quotaStates[provider] = ProviderQuotaState(provider: provider, health: health, windows: windowsToShow)
        }

        var measured: [String: QuotaPace] = [:]
        let sources = provider == .codex && !codexStates.isEmpty
            ? Array(codexStates.values) : [quotaStates[provider]].compactMap { $0 }
        for state in sources where !state.hasRefreshIssue {
            for w in state.displayWindows where w.usedPercent != nil {
                measured[w.id] = await store.quotaPace(for: w)
            }
        }
        quotaPaces = quotaPaces.filter { $0.value.window.provider != provider }.merging(measured) { _, new in new }

        let current = quotaStates[provider]
        let actual = current?.displayWindows ?? []
        let isStale = current?.requiresConfirmation(at: now) != false || !preferences.trackedProviders.contains(provider)
        if !localClaudeCache && !result.windows.isEmpty && !isStale && isOnline &&
            (provider != .codex || result.windows.contains(where: { $0.accountHash == actual.first?.accountHash })) {
            var alerts = await alertEngine.evaluate(
                snapshots: actual,
                config: preferences.alertsConfig,
                isOnline: isOnline,
                isStale: isStale,
                store: store,
                now: now
            )
            // Optional predictive burn-rate alerts
            if preferences.alertsConfig.enabled && preferences.alertsConfig.predictiveBurnRateEnabled {
                for w in actual {
                    if let exhaust = forecast(w, now: now),
                       let cd = CompactCountdown.text(until: exhaust, from: now) {
                        let key = "burn:\(w.id):\(Int(w.resetsAt?.timeIntervalSince1970 ?? 0))"
                        if ((try? await store.hasAlertFired(dedupKey: key)) ?? false) == false {
                            try? await store.recordAlertFired(
                                dedupKey: key,
                                provider: w.provider,
                                accountHash: w.accountHash,
                                poolId: w.poolId,
                                windowId: w.windowId,
                                thresholdKind: "burn_rate",
                                windowResetEpoch: w.resetsAt?.timeIntervalSince1970,
                                triggeredAt: now
                            )
                            alerts.append(AlertNotificationPayload(
                                id: key,
                                provider: w.provider,
                                accountHash: w.accountHash,
                                poolId: w.poolId,
                                windowId: w.windowId,
                                kind: "burn_rate",
                                title: "\(w.provider.displayName) · 消耗过快",
                                body: "按当前速率，\(w.windowLabel)预计将在 \(cd) 后耗尽（早于重置时间）。"
                            ))
                        }
                    }
                }
            }
            if !alerts.isEmpty {
                await NotificationService.deliver(alerts)
            }
        }
    }

    // Provider health and quota changes alone do not invalidate the analytics report.
    private func reloadUsageIfNeeded(force: Bool) async {
        let day = Calendar.current.startOfDay(for: Date()).timeIntervalSince1970
        let key = await store.usageCacheKey().map { "\($0):\(day):\(pricingRevision)" }
        if !force, let key, key == lastUsageRefreshKey, !summaryNeedsRefresh,
           (!isDashboardVisible || !overviewNeedsRefresh) { return }
        await reloadReports()
        if !summaryNeedsRefresh, !Task.isCancelled { lastUsageRefreshKey = key }
    }

    // Keep the user's filters and last report ready while the AppKit view tree is detached.
    func suspendDashboard() {
        isDashboardVisible = false
        overviewNeedsRefresh = true
    }

    public func setDashboardVisible(_ visible: Bool) {
        isDashboardVisible = visible
        if visible {
            Task {
                await reloadReports(refreshData: false)
                guard isDashboardVisible else { return }
                await refreshServiceStatuses(force: false)
            }
        } else {
            reloadTask?.cancel()
            reloadTask = nil
            overviewNeedsRefresh = true
            activeReport = .empty
            unfilteredRangeReport = .empty
            lifetimeStats = .empty
            heatmapCells = []
            diskSnapshot = nil
            clearDrilldown()
            Task {
                await store.releaseMemory(checkpointWAL: false)
                PulseMemoryReclaimer.releaseUnusedMemory()
            }
        }
    }

    public func reloadReports(refreshData: Bool = true) async {
        if refreshData {
            summaryNeedsRefresh = true
            overviewNeedsRefresh = true
        }
        reloadTask?.cancel()
        let task = Task { [weak self] in
            guard let self else { return }
            let engine = AnalyticsEngine(pricing: self.pricingEngine)
            if self.summaryNeedsRefresh {
                let todayRange = PulseDateHelpers.dateRange(for: .today)
                if let summary = try? await engine.buildTodaySummary(
                    store: self.store,
                    startDate: todayRange.start,
                    endDate: todayRange.end
                ) {
                    guard !Task.isCancelled else { return }
                    self.todaySummary = summary
                }
                let d30Start = PulseDateHelpers.dateRange(for: .days30).start
                if let recents = try? await self.store.fetchProviderRecentTotals(since: d30Start) {
                    guard !Task.isCancelled else { return }
                    self.recent30dByProvider = recents
                }
                if let active = try? await self.store.fetchProvidersWithUsageEvents() {
                    guard !Task.isCancelled else { return }
                    self.providersWithUsageEvents = active
                    if let sel = self.selectedProviderFilter, !self.hasValidData(for: sel) {
                        self.selectedProviderFilter = nil
                    }
                }

                guard !Task.isCancelled else { return }
                self.summaryNeedsRefresh = false
            }
            guard !Task.isCancelled, self.isDashboardVisible else { return }

            if self.overviewNeedsRefresh {
                if let life = try? await self.store.fetchLifetimeOverviewStats() {
                    guard !Task.isCancelled, self.isDashboardVisible else { return }
                    self.lifetimeStats = life
                }
            }
            if self.overviewNeedsRefresh || self.heatmapSelection != self.currentSelection {
                await self.refreshHeatmap()
                guard !Task.isCancelled, self.isDashboardVisible else { return }
                self.overviewNeedsRefresh = false
            }

            let activeRange = self.reportRange
            if let report = try? await engine.buildReport(
                store: self.store,
                startDate: activeRange.start,
                endDate: activeRange.end,
                isHourly: activeRange.isHourly,
                projectGroups: self.projectGroups,
                subscriptions: self.subscriptions,
                selectedBucketId: self.selectedBucketId,
                projectSearchQuery: self.projectSearchQuery,
                projectID: self.selectedProject?.id,
                providerFilter: self.selectedProviderFilter,
                company: self.selectedCompany,
                currencyRatesFromUSD: self.exchangeRates
            ) {
                guard !Task.isCancelled, self.isDashboardVisible else { return }
                self.activeReport = report
                if self.selectedProviderFilter == nil && self.selectedCompany == nil {
                    self.unfilteredRangeReport = report
                }
            }
            guard self.isDashboardVisible, !Task.isCancelled else { return }
            if self.selectedProviderFilter != nil || self.selectedCompany != nil,
               let full = try? await engine.buildReport(
                store: self.store,
                startDate: activeRange.start,
                endDate: activeRange.end,
                isHourly: activeRange.isHourly,
                projectGroups: self.projectGroups,
                subscriptions: self.subscriptions,
                selectedBucketId: self.selectedBucketId,
                projectSearchQuery: self.projectSearchQuery,
                projectID: self.selectedProject?.id,
                currencyRatesFromUSD: self.exchangeRates
               ) {
                guard !Task.isCancelled, self.isDashboardVisible else { return }
                self.unfilteredRangeReport = full
            }
        }
        reloadTask = task
        await task.value
    }

    public func refreshHeatmap() async {
        let start = Calendar.current.date(byAdding: .day, value: -370, to: Date()) ?? Date()
        let filter = currentSelection
        let scoped = filter.company != nil || !filter.query.isEmpty || filter.projectID != nil
        let cells = try? await store.fetchDailyTotals(since: Calendar.current.startOfDay(for: start), provider: selectedProviderFilter,
                                                    selection: scoped ? filter : nil, groups: projectGroups)
        guard isDashboardVisible, !Task.isCancelled, let cells else { return }
        heatmapSelection = filter
        heatmapCells = cells
    }

    public func refreshServiceStatuses(force: Bool = true) async {
        serviceStatuses = await serviceStatusClient.fetchStatuses(force: force)
    }

    public func syncOpenRouterPricing() async {
        guard let url = URL(string: "https://openrouter.ai/api/v1/models?output_modalities=text"),
              let resp = try? await httpClient.send(PulseHTTPRequest(method: "GET", url: url, headers: ["Accept": "application/json"], timeoutSeconds: 15)),
              (200..<300).contains(resp.statusCode) else { return }
        let rules = PricingEngine.parseOpenRouterModelsJSON(resp.body)
        guard !rules.isEmpty else { return }
        try? PricingEngine.saveOpenRouterRules(rules)
        var pe = PricingEngine.loadDefault()
        pe.customRules = customPricingRules
        pricingEngine = pe
        openRouterUpdatedAt = Date()
        await reloadReports()
        await refreshWidgetSnapshot()
    }

    public func syncExchangeRates() async {
        guard let url = URL(string: "https://open.er-api.com/v6/latest/USD"),
              let resp = try? await httpClient.send(PulseHTTPRequest(method: "GET", url: url, headers: ["Accept": "application/json"], timeoutSeconds: 10)),
              (200..<300).contains(resp.statusCode),
              let parsed = LiveExchangeRateStore.parseAndSave(resp.body) else { return }
        exchangeRates = parsed
        await reloadReports()
        await refreshWidgetSnapshot()
    }

    public func scanLocalStorage() async {
        guard !isScanningDisk else { return }
        isScanningDisk = true
        defer { isScanningDisk = false }
        let snapshot = await Task.detached(priority: .utility) {
            LocalDiskStorageScanner.scan()
        }.value
        if isDashboardVisible { diskSnapshot = snapshot }
    }

    // MARK: - User Mutations

    public func setProviderTracked(_ pid: ProviderID, enabled: Bool) {
        if enabled {
            preferences.trackedProviders.insert(pid)
            Task { await refreshProvider(pid, force: true) }
        } else {
            preferences.trackedProviders.remove(pid)
        }
    }

    public func moveProvider(from index: Int, direction: Int) {
        let target = index + direction
        guard target >= 0 && target < preferences.providerOrder.count else { return }
        var copy = preferences.providerOrder
        let item = copy.remove(at: index)
        copy.insert(item, at: target)
        preferences.providerOrder = copy
    }

    public func toggleMenuBarMetric(_ metric: MenuBarMetricID, for provider: ProviderID) {
        var list = preferences.menuBarMetricSelections[provider] ?? MenuBarMetricID.defaults(for: provider)
        if let idx = list.firstIndex(of: metric) {
            list.remove(at: idx)
        } else {
            list.append(metric)
        }
        preferences.menuBarMetricSelections[provider] = list
    }

    public func primaryWindow(for provider: ProviderID) -> QuotaWindowSnapshot? {
        guard provider.showsQuota, let state = quotaStates[provider] else { return nil }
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
        await refreshWidgetSnapshot()
    }

    public func deleteCustomPricing(id: String) async {
        try? await store.deleteCustomPricingRule(id: id)
        customPricingRules = (try? await store.fetchCustomPricingRules()) ?? []
        var pe = PricingEngine.loadDefault()
        pe.customRules = customPricingRules
        pricingEngine = pe
        await reloadReports()
        await refreshWidgetSnapshot()
    }

    public func saveSubscription(_ sub: SubscriptionConfig) async -> Bool {
        do {
            try await store.upsertSubscription(sub)
            subscriptions = try await store.fetchSubscriptions()
            await reloadReports(refreshData: false)
            return true
        } catch {
            lastErrorMessage = error.localizedDescription
            return false
        }
    }

    public func setLaunchAtLogin(_ enabled: Bool) {
        do {
            try LaunchAtLoginService.setEnabled(enabled)
            syncLaunchAtLoginState()
        } catch {
            lastErrorMessage = "开机自启设置失败：\(error.localizedDescription)"
            syncLaunchAtLoginState()
        }
    }

    public func requestNotificationPermission() async {
        _ = await NotificationService.requestPermissionIfNeeded()
        notificationPermissionLabel = await NotificationService.authorizationStatus()
    }

    public func setSharingEnabled(_ enabled: Bool) {
        preferences.sharingEnabled = enabled
        if enabled {
            writeSharedUsageJSONIfEnabled()
        } else {
            UsageSharingExporter.remove()
        }
    }

    var quotaFileStatus: String?
    private var quotaFileStamp: Date?
    private func refreshWatchedQuota() async {
        let path = preferences.watchedQuotaPath
        guard !path.isEmpty else { return }
        _ = await importAntigravityQuotaJSON(from: URL(fileURLWithPath: path), automatic: true)
    }

    public func importAntigravityQuotaJSON(from url: URL, automatic: Bool = false) async -> Bool {
        do {
            let props = try url.resourceValues(forKeys: [.contentModificationDateKey, .isRegularFileKey, .fileSizeKey])
            guard props.isRegularFile == true, let date = props.contentModificationDate,
                  let size = props.fileSize, (1...2_097_152).contains(size), date <= Date().addingTimeInterval(60) else {
                quotaFileStatus = "请使用 2 MB 以内且修改时间有效的 JSON 文件"
                return false
            }
            if automatic && quotaFileStamp == date { return true }
            let payload = try await Task.detached(priority: .utility) {
                let file = try FileHandle(forReadingFrom: url)
                defer { try? file.close() }
                return try file.read(upToCount: 2_097_153) ?? Data()
            }.value
            if automatic && preferences.watchedQuotaPath != url.path { return false }
            let cli = AntigravityQuotaMapper.fromOfficialCLIJSON(payload, capturedAt: date)
            let windows = cli.isEmpty ? AntigravityQuotaMapper.fromStatuslineJSON(payload, capturedAt: date) : cli
            guard !windows.isEmpty, payload.count == size else {
                quotaFileStatus = "未读到有效的 Antigravity 额度，已保留原快照"
                return false
            }
            try await store.insertQuotaSnapshots(windows)
            let newest = quotaStates[.antigravity]?.windows.first?.capturedAt ?? .distantPast
            if newest <= date {
                let stale = Date().timeIntervalSince(date) > 1800
                let health = ProviderHealthRecord(provider: .antigravity, status: stale ? .stale : .normal,
                    sourceLabel: "Antigravity 配额文件", lastAttemptAt: Date(), lastSuccessAt: date, missedRefreshes: 0)
                try await store.upsertHealth(health)
                quotaStates[.antigravity] = ProviderQuotaState(provider: .antigravity, health: health, windows: windows)
            }
            quotaFileStatus = "已读取 \(windows.count) 个额度窗口 · 文件更新于 \(PulseDateHelpers.formatLocalClock(date))" + (newest > date ? " · 保留更新的快照" : "")
            if automatic { quotaFileStamp = date } else {
                lastUpdatedAt = Date()
                await refreshWidgetSnapshot()
                writeSharedUsageJSONIfEnabled()
            }
            return true
        } catch {
            quotaFileStatus = "读取失败 · " + error.localizedDescription
            return false
        }
    }

    public func exportData(format: ExportFormat, to url: URL, sessionIDs: Set<String>? = nil) async throws {
        let selection = UsageSelection(provider: selectedProviderFilter, bucketID: selectedBucketId, query: projectSearchQuery, projectID: selectedProject?.id, sessionIDs: sessionIDs, company: selectedCompany, calendar: .current)
        let range = (start: activeReport.startDate, end: activeReport.endDate)
        let data: Data
        switch format {
        case .json:
            data = try await store.exportJSON(from: range.start, to: range.end, selection: selection)
        case .csv:
            data = try await store.exportCSV(from: range.start, to: range.end, selection: selection)
        }
        try data.write(to: url, options: .atomic)
    }

    public func hasValidData(for provider: ProviderID) -> Bool {
        if providersWithUsageEvents.contains(provider) { return true }
        if (todaySummary.byProvider[provider]?.totalTokens ?? 0) > 0 { return true }
        if (recent30dByProvider[provider]?.tokens ?? 0) > 0 { return true }
        if let st = quotaStates[provider],
           st.windows.contains(where: { !$0.isEmptyPool && ($0.usedPercent != nil || $0.creditsRemaining != nil || $0.creditsUSD != nil) }) {
            return true
        }
        return false
    }

    public var trackedUsageProviders: [ProviderID] {
        preferences.providerOrder.filter { $0 != .doubao && preferences.trackedProviders.contains($0) }
    }

    public var trackedQuotaProviders: [ProviderID] {
        trackedUsageProviders.filter(\.showsQuota)
    }

    public func visibleQuotaWindows(_ state: ProviderQuotaState) -> [QuotaWindowSnapshot] {
        state.displayWindows.filter {
            state.provider != .antigravity || !preferences.hiddenAntigravityPools.contains($0.poolId)
        }
    }

    public var visibleQuotaProviders: [ProviderID] {
        trackedQuotaProviders.filter { id in
            guard id == .antigravity, let state = quotaStates[id] else { return true }
            return state.displayWindows.isEmpty || !visibleQuotaWindows(state).isEmpty
        }
    }

    public func moveQuotaProvider(_ id: ProviderID, direction: Int) {
        let cards = trackedQuotaProviders
        var order = preferences.providerOrder
        guard let index = cards.firstIndex(of: id), cards.indices.contains(index + direction),
              let from = order.firstIndex(of: id),
              let to = order.firstIndex(of: cards[index + direction]) else { return }
        order.swapAt(from, to)
        preferences.providerOrder = order
    }

    public var providersWithData: [ProviderID] {
        preferences.providerOrder.filter { $0 != .doubao && hasValidData(for: $0) }
    }

    public func clearAllPulseData() async {
        preferences.codexMenuPin = nil
        preferences.codexNotes = [:]
        codexStates.removeAll()
        try? await store.clearAllPulseData()
        await loadCachedState()
        providersWithUsageEvents = []
        recent30dByProvider = [:]
        lifetimeStats = .empty
        unfilteredRangeReport = .empty
        heatmapCells = []
        await refreshWidgetSnapshot()
    }

    public func writeSharedUsageJSONIfEnabled() {
        guard preferences.sharingEnabled else { return }
        let sharedProviders = preferences.providerOrder
            .filter { preferences.trackedProviders.contains($0) }
            .compactMap { pid -> UsageShareDocument.SharedProvider? in
                guard let st = quotaStates[pid] else { return nil }
                let wins = st.windows.map { w in
                    UsageShareDocument.SharedWindow(
                        poolId: w.poolId,
                        poolName: w.displayPoolName,
                        windowId: w.windowId,
                        windowLabel: w.windowMinutes == 300 ? "5 小时" : (w.windowMinutes == 10_080 ? "周额度" : w.windowLabel),
                        remainingPercent: w.remainingPercent,
                        usedPercent: w.usedPercent,
                        resetsAt: w.resetsAt,
                        runsOutAt: forecast(w),
                        creditsRemaining: w.creditsRemaining,
                        creditsUSD: w.creditsUSD,
                        resetsAvailableCount: w.resetsAvailableCount
                    )
                }
                return UsageShareDocument.SharedProvider(
                    id: pid.rawValue,
                    displayName: pid.displayName,
                    status: st.health.status.rawValue,
                    planName: st.windows.first(where: { $0.planName != nil })?.planName,
                    sourceLabel: st.health.sourceLabel,
                    windows: wins,
                    error: st.health.errorMessage
                )
            }
        let doc = UsageShareDocument(
            schemaVersion: 1,
            updatedAt: Date(),
            todayTotalTokens: todaySummary.totalTokens,
            todayEstimatedAPIEquivalentUSD: todaySummary.estimatedAPIEquivalentUSD,
            todayCacheSavingsUSD: todaySummary.cacheSavingsUSD,
            providers: sharedProviders
        )
        try? UsageSharingExporter.write(doc)
    }

    public func triggerWidgetSnapshotRefresh() {
        Task { await refreshWidgetSnapshot() }
    }

    public func refreshWidgetSnapshot() async {
        let now = Date()
        let engine = AnalyticsEngine(pricing: pricingEngine)
        widgetGeneration &+= 1
        let generation = widgetGeneration
        let key = await store.usageCacheKey().map { "\($0):\(Calendar.current.startOfDay(for: now).timeIntervalSince1970):\(pricingRevision)" }
        guard generation == widgetGeneration else { return }
        let metrics: WidgetMetricsBundle?
        if let cached = widgetCache, cached.key == key {
            metrics = cached.metrics
        } else {
            metrics = try? await engine.buildWidgetMetrics(store: store, now: now)
            guard generation == widgetGeneration else { return }
            if let key, let metrics { widgetCache = (key, metrics) }
        }

        // Keep each main pool's session and weekly limits adjacent, followed by secondary pools.
        var mainEntries: [PulseWidgetQuotaEntry] = []
        var otherEntries: [PulseWidgetQuotaEntry] = []
        for pid in trackedQuotaProviders {
            guard let state = quotaStates[pid] else { continue }
            let isStale = state.hasRefreshIssue
            let primaryPool = pid == .antigravity ? "gemini" : pid.rawValue
            let sortedWindows = state.displayWindows.filter { $0.remainingPercent != nil || $0.usedPercent != nil }
            guard !sortedWindows.isEmpty else { continue }

            let entries: [PulseWidgetQuotaEntry] = sortedWindows.compactMap { w in
                let remaining = w.remainingPercent ?? w.usedPercent.map { max(0, min(100, 100 - $0)) } ?? 0
                let used = w.usedPercent ?? max(0, min(100, 100 - remaining))
                let stale = isStale || (w.resetsAt.map { $0 <= now } ?? false)
                return PulseWidgetQuotaEntry(
                    id: "\(pid.rawValue):\(w.poolId):\(w.windowId)",
                    providerId: pid.rawValue,
                    providerName: pid.displayName,
                    abbreviation: pid.menuBarAbbreviation,
                    poolName: w.displayPoolName,
                    windowLabel: w.windowMinutes == 300 ? "5 小时" : (w.windowMinutes == 10_080 ? "周额度" : w.windowLabel),
                    remainingPercent: remaining,
                    usedPercent: used,
                    resetsAt: w.resetsAt,
                    isStale: stale,
                    isAtRisk: !stale && forecast(w, now: now) != nil
                )
            }
            for (w, item) in zip(sortedWindows, entries) {
                if w.poolId == primaryPool && (pid == .codex || pid == .antigravity)
                    && (w.windowId == "weekly" || w.windowId == "session") {
                    mainEntries.append(item)
                } else {
                    otherEntries.append(item)
                }
            }
        }
        let quotaEntries = mainEntries + otherEntries

        let rate = exchangeRates[preferences.currency] ?? 1.0
        let snap: PulseWidgetSnapshot
        if let m = metrics {
            snap = PulseWidgetSnapshot(
                updatedAt: now,
                currencySymbol: preferences.currency.symbol,
                currencyRate: rate,
                tokenUnitStyle: preferences.tokenUnitStyle.rawValue,
                showRemainingMode: preferences.valueMode == .remaining,
                todayTotalTokens: m.todayTokens,
                yesterdayTotalTokens: m.yesterdayTokens,
                todayDeltaPercent: m.todayDeltaPercent,
                todayEstimatedAPIEquivalentUSD: m.todayCostUSD,
                todayCacheSavingsUSD: m.todayCacheSavingsUSD,
                todayHasUnpricedUsage: m.todayHasUnpricedUsage,
                last7dTokens: m.last7dTokens,
                last7dEstimatedUSD: m.last7dCostUSD,
                last30dTokens: m.last30dTokens,
                last30dEstimatedUSD: m.last30dCostUSD,
                allTimeTokens: m.allTimeTokens,
                dailyTrend: m.dailyTrend.map { PulseWidgetDailyPoint(day: $0.day, tokens: $0.tokens) },
                todayProviders: m.todayProviders.map {
                    PulseWidgetProviderEntry(id: $0.provider.rawValue, name: $0.provider.displayName, tokens: $0.tokens, sharePercent: $0.sharePercent)
                },
                todayModels: m.todayModels.map {
                    PulseWidgetModelEntry(id: "\($0.provider.rawValue):\($0.modelId)", name: $0.modelId, providerId: $0.provider.rawValue, tokens: $0.tokens, sharePercent: $0.sharePercent)
                },
                topModelsPeriodLabel: m.topModelsPeriodLabel,
                topModels: m.topModels.map {
                    PulseWidgetModelEntry(id: "\($0.provider.rawValue):\($0.modelId)", name: $0.modelId, providerId: $0.provider.rawValue, tokens: $0.tokens, sharePercent: $0.sharePercent)
                },
                quotas: quotaEntries,
                heatmap: PulseWidgetHeatmap(weeks: m.heatmapWeeks, activeDays: m.activeDays, streakDays: m.streakDays)
            )
        } else {
            snap = PulseWidgetSnapshot(
                updatedAt: now,
                currencySymbol: preferences.currency.symbol,
                currencyRate: rate,
                tokenUnitStyle: preferences.tokenUnitStyle.rawValue,
                showRemainingMode: preferences.valueMode == .remaining,
                todayTotalTokens: todaySummary.totalTokens,
                todayEstimatedAPIEquivalentUSD: todaySummary.estimatedAPIEquivalentUSD,
                todayCacheSavingsUSD: todaySummary.cacheSavingsUSD,
                todayHasUnpricedUsage: todaySummary.hasUnpricedUsage,
                quotas: quotaEntries
            )
        }
        if let key, let previous = lastWidgetWrite, previous.key == key, metrics != nil,
           previous.snapshot.quotas == snap.quotas,
           previous.snapshot.currencyRate == snap.currencyRate,
           previous.snapshot.currencySymbol == snap.currencySymbol,
           previous.snapshot.tokenUnitStyle == snap.tokenUnitStyle,
           previous.snapshot.showRemainingMode == snap.showRemainingMode,
           now.timeIntervalSince(previous.snapshot.updatedAt) < 600 { return }
        guard PulseWidgetSnapshotStore.write(snap) else { return }
        if let key, metrics != nil { lastWidgetWrite = (key, snap) } else { lastWidgetWrite = nil }
        WidgetCenter.shared.reloadAllTimelines()
    }
}

public enum ExportFormat: String, Sendable {
    case json
    case csv
}

// MARK: - Codex account routing
extension PulseAppState {
    var menuCodexID: String? {
        codexDirectory.selectedID(pin: preferences.codexMenuPin, active: activeCodexID)
    }

    var menuCodexAccount: CodexAccount? {
        let selected = menuCodexID
        return codexDirectory.accounts.first { $0.id == selected }
    }

    var codexFollowsDesktop: Bool { !codexDirectory.contains(preferences.codexMenuPin) }

    func codexName(_ account: CodexAccount) -> String {
        let label = account.displayName(notes: preferences.codexNotes)
        if codexDirectory.accounts.contains(where: {
            $0.id != account.id && $0.displayName(notes: preferences.codexNotes) == label
        }) { return "\(label) · \(account.shortID)" }
        return label
    }

    /// Use a short, unambiguous label. Never put a full address in the system menu bar.
    var codexStatusTag: String? {
        guard codexDirectory.accounts.count > 1, let account = menuCodexAccount else { return nil }
        let short = String(codexName(account).prefix(2))
        if codexDirectory.accounts.contains(where: { $0.id != account.id && codexName($0).hasPrefix(short) }) {
            return account.shortID
        }
        return short
    }

    func saveCodexNote(_ note: String, for id: String) {
        guard codexDirectory.contains(id) else { return }
        let clean = CodexAccount.cleanNote(note)
        preferences.codexNotes[id] = clean.isEmpty ? nil : clean
    }

    func selectCodexAccount(_ id: String?) {
        guard id == nil || codexDirectory.contains(id) else { return }
        preferences.codexMenuPin = id
        updateCodexProjection(notify: true)
    }

    private func startCodexObservation() {
        guard let adapter = adapters[.codex] as? CodexProviderAdapter else { return }
        let source = adapter.accountSource
        desktopFocus = CodexDesktopFocus(source: source) { [weak self] in
            self?.updateCodexProjection(notify: true)
        }
        desktopFocus?.start()
        loginWatcher = source.watchLogins { [weak self] in
            Task { @MainActor in self?.codexLoginChanged() }
        }
    }

    /// A new local sign-in takes effect even while a previous network refresh is in flight.
    func codexLoginChanged(force: Bool = false) {
        guard preferences.trackedProviders.contains(.codex), let adapter = adapters[.codex] as? CodexProviderAdapter else { return }
        accountChangeTask?.cancel()
        accountChangeTask = Task { [weak self] in
            if !force { try? await Task.sleep(for: .milliseconds(300)) }
            guard !Task.isCancelled else { return }
            let next = await adapter.accountDirectory()
            guard !Task.isCancelled, let self, self.isStarted else { return }
            let changed = next != self.codexDirectory
            if changed || force {
                let previous = self.codexDirectory
                if force { self.codexStates.removeAll() }
                self.installCodexDirectory(next)
                self.triggerWidgetSnapshotRefresh()
                self.writeSharedUsageJSONIfEnabled()
                // Switching focus or renaming a Switcher profile requires no network request.
                if force || Set(previous.accounts.map(\.id)) != Set(next.accounts.map(\.id)) {
                    self.needsCodexRefresh = true
                    self.runPendingCodexRefresh()
                }
            } else {
                self.updateCodexProjection(notify: true)
            }
        }
    }

    private func runPendingCodexRefresh() {
        guard needsCodexRefresh, isStarted, preferences.trackedProviders.contains(.codex),
              !isRefreshing, !refreshingProviders.contains(.codex) else { return }
        needsCodexRefresh = false
        Task { [weak self] in await self?.refreshProvider(.codex, force: true) }
    }

    private func installCodexDirectory(_ directory: CodexAccountDirectory, cached: [QuotaWindowSnapshot] = []) {
        codexDirectory = directory
        codexStates = codexStates.filter { directory.contains($0.key) }
        for account in directory.accounts where codexStates[account.id] == nil {
            let candidates = cached.filter {
                $0.accountHash == account.id && (preferences.codexOnlineOptIn || $0.sourceKind != "codex_wham_api")
            }
            let date = candidates.map(\.capturedAt).max()
            let prior = candidates.filter { $0.capturedAt == date }
            let health = ProviderHealthRecord(provider: .codex, status: .stale, sourceLabel: "等待同步",
                                              lastSuccessAt: date, errorMessage: prior.isEmpty ? "正在读取额度…" : "上次同步 · 等待更新")
            codexStates[account.id] = ProviderQuotaState(provider: .codex, health: health, windows: prior)
        }
        updateCodexProjection(notify: false)
    }

    /// Single-account surfaces (status item, sidebar, widget and opt-in usage export)
    /// always project the same account. Changing this never switches Codex itself.
    private func updateCodexProjection(notify: Bool) {
        guard !codexDirectory.accounts.isEmpty else {
            activeCodexID = nil
            if !notify {
                let health = ProviderHealthRecord(provider: .codex, status: .disconnected, sourceLabel: "Codex 账号",
                                                  errorMessage: "暂无已登录的 Codex 账号")
                quotaStates[.codex] = ProviderQuotaState(provider: .codex, health: health, windows: [])
            }
            return
        }
        let focused = desktopFocus?.focusedAccount(in: codexDirectory)
        let current = codexDirectory.selectedID(pin: nil, active: focused)
        if activeCodexID != current { activeCodexID = current }
        guard let id = menuCodexID, let state = codexStates[id], state != quotaStates[.codex] else { return }
        quotaStates[.codex] = state
        if notify {
            triggerWidgetSnapshotRefresh()
            writeSharedUsageJSONIfEnabled()
        }
    }
}
