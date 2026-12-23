import AppKit
import Foundation
import PulseCore
import PulseMacServices
import SwiftUI

@main
struct PulseLauncher {
    static func main() {
        // Info.plist asks for the compact memory allocator. It is already in use now, and the tools that Pulse starts need not follow.
        unsetenv("MallocSpaceEfficient")
        let args = CommandLine.arguments
        let hasEarlierData = FileManager.default.fileExists(atPath: PulseSQLiteStore.defaultDatabaseURL().path)
        let language = AppLanguage.saved(in: .standard, hasEarlierData: hasEarlierData)

        if args.dropFirst().first == "--claude-statusline" {
            umask(0o077)
            Localization.select(language)
            let data = FileHandle.standardInput.readDataToEndOfFile()
            if let text = try? ClaudeStatusLine.capture(data, home: FileManager.default.homeDirectoryForCurrentUser, now: Date()) {
                print(text.isEmpty ? "Claude Code" : L("剩余 \(text)"))
            }
            return
        }

        // CLI mode 1: Read-only verification probe (never touches other apps or credentials)
        if args.contains("--verify-probe") {
            let customDBPath = args.first(where: { $0.hasPrefix("--db=") }).map { String($0.dropFirst("--db=".count)) }
            let dbURL = customDBPath.map { URL(fileURLWithPath: $0) } ?? PulseSQLiteStore.defaultDatabaseURL()
            let semaphore = DispatchSemaphore(value: 0)
            Task.detached {
                await runVerifyProbe(dbURL: dbURL)
                semaphore.signal()
            }
            semaphore.wait()
            return
        }

        // CLI mode 2: Official Antigravity statusline hook (reads stdin, persists ONLY numeric quota fields)
        if args.contains("--antigravity-statusline") {
            let data = FileHandle.standardInput.readDataToEndOfFile()
            let windows = AntigravityQuotaMapper.fromStatuslineJSON(data)
            if !windows.isEmpty {
                let semaphore = DispatchSemaphore(value: 0)
                Task.detached {
                    if let store = try? PulseSQLiteStore(databaseURL: PulseSQLiteStore.defaultDatabaseURL()) {
                        try? await store.insertQuotaSnapshots(windows)
                        try? await store.upsertHealth(ProviderHealthRecord(
                            provider: .antigravity,
                            status: .normal,
                            sourceLabel: "状态栏 hook",
                            lastAttemptAt: Date(),
                            lastSuccessAt: Date(),
                            missedRefreshes: 0
                        ))
                    }
                    semaphore.signal()
                }
                semaphore.wait()
            }
            return
        }

        // CLI mode 3: Headless Sparkle feed verification probe
        if let feedArg = args.first(where: { $0.hasPrefix("--verify-sparkle-feed=") }) {
            let feedURL = String(feedArg.dropFirst("--verify-sparkle-feed=".count))
            let channelArg = args.first(where: { $0.hasPrefix("--channel=") }).map { String($0.dropFirst("--channel=".count)) } ?? "stable"
            let channel: UpdateChannel = channelArg == "beta" ? .beta : .stable
            let app = NSApplication.shared
            app.setActivationPolicy(.accessory)
            runSparkleFeedVerification(feedURL: feedURL, channel: channel)
            app.run()
            return
        }

        // Normal native macOS SwiftUI App lifecycle
        language.apply(to: .standard)
        PulseSwiftUIApp.main()
    }

    @MainActor
    private static func runSparkleFeedVerification(feedURL: String, channel: UpdateChannel) {
        setenv("PULSE_UPDATE_FEED_URL", feedURL, 1)
        let updater = PulseUpdateManager(startingUpdater: false)
        updater.channel = channel
        let timeoutTask = Task {
            try? await Task.sleep(for: .seconds(15))
            if !Task.isCancelled {
                fputs("SPARKLE_PROBE:TIMEOUT\n", stderr)
                exit(2)
            }
        }
        updater.probeFeed(feedURL: feedURL, channel: channel) { found, version, build, error in
            timeoutTask.cancel()
            let payload: [String: Any] = [
                "channel": channel.rawValue,
                "feedURL": feedURL,
                "currentVersion": updater.currentVersion,
                "currentBuild": updater.currentBuild,
                "foundUpdate": found,
                "availableVersion": version as Any,
                "availableBuild": build as Any,
                "error": error as Any
            ]
            if let data = try? JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys]),
               let text = String(data: data, encoding: .utf8) {
                print(text)
            }
            exit(error == nil ? 0 : 1)
        }
    }

    nonisolated private static func runVerifyProbe(dbURL: URL) async {
        do {
            let t0 = Date()
            let store = try PulseSQLiteStore(databaseURL: dbURL)
            let codex = CodexProviderAdapter(store: store, zstd: SystemZstdDecompressor())
            let sync = await codex.syncLocalSessions()

            let antigravity = AntigravityProviderAdapter(commandRunner: SystemCommandRunner(), store: store)
            let agySync = await antigravity.syncLocalTranscripts()

            let dsh = DeepSeekProviderAdapter(
                store: store,
                zstd: SystemZstdDecompressor(),
                http: URLSessionHTTPClient(),
                credentials: MacKeychainStore(),
                commandRunner: SystemCommandRunner()
            )
            let dshSync = await dsh.syncLocalDshSessions()

            let elapsed = Date().timeIntervalSince(t0)

            let pricing = PricingEngine.loadDefault()
            let analytics = AnalyticsEngine(pricing: pricing)

            let todayRange = PulseDateHelpers.dateRange(for: .today)
            let todayReport = try await analytics.buildReport(
                store: store,
                startDate: todayRange.start,
                endDate: todayRange.end,
                isHourly: true,
                projectGroups: [],
                subscriptions: []
            )

            let d30Range = PulseDateHelpers.dateRange(for: .days30)
            let d30Report = try await analytics.buildReport(
                store: store,
                startDate: d30Range.start,
                endDate: d30Range.end,
                isHourly: false,
                projectGroups: [],
                subscriptions: []
            )

            let quotas = try await store.fetchLatestQuotaSnapshots(for: .codex)

            let payload: [String: Any] = [
                "db": dbURL.path,
                "schemaVersion": await store.schemaVersion(),
                "elapsedSeconds": round(elapsed * 1000) / 1000,
                "codex": [
                    "filesDiscovered": sync.filesDiscovered,
                    "filesParsed": sync.filesParsed,
                    "eventsIngested": sync.eventsIngested
                ],
                "antigravity": [
                    "filesDiscovered": agySync.filesDiscovered,
                    "filesParsed": agySync.filesParsed,
                    "eventsIngested": agySync.eventsIngested
                ],
                "dsh": [
                    "filesDiscovered": dshSync.filesDiscovered,
                    "filesParsed": dshSync.filesParsed,
                    "eventsIngested": dshSync.eventsIngested
                ],
                "dbTotalEvents": try await store.eventCount(),
                "dbQuotaSnapshots": try await store.quotaSnapshotCount(),
                "providerShares30d": d30Report.providerShares.map {
                    ["provider": $0.provider.rawValue, "tokens": $0.totalTokens, "events": $0.eventCount, "usd": round($0.estimatedUSD * 100) / 100]
                },
                "today": [
                    "totalTokens": todayReport.cost.totalTokens,
                    "cacheSavingsUSD": round(todayReport.cost.cacheSavingsUSD * 100) / 100,
                    "estimatedAPIEquivalentUSD": round(todayReport.cost.estimatedAPIEquivalentUSD * 100) / 100,
                    "models": todayReport.models.map { ["provider": $0.provider.rawValue, "model": $0.modelId, "tokens": $0.totalTokens, "priced": $0.isPriced, "usd": round($0.estimatedAPIEquivalentUSD * 100) / 100] }
                ],
                "days30": [
                    "totalTokens": d30Report.cost.totalTokens,
                    "cacheSavingsUSD": round(d30Report.cost.cacheSavingsUSD * 100) / 100,
                    "estimatedAPIEquivalentUSD": round(d30Report.cost.estimatedAPIEquivalentUSD * 100) / 100,
                    "activeDays": d30Report.activeDays,
                    "currentStreak": d30Report.currentStreak,
                    "ttftSamples": d30Report.sessionPerf.timedEventCount,
                    "models": d30Report.models.map { ["provider": $0.provider.rawValue, "model": $0.modelId, "tokens": $0.totalTokens, "priced": $0.isPriced, "usd": round($0.estimatedAPIEquivalentUSD * 100) / 100] }
                ],
                "quotas": quotas.map {
                    [
                        "pool": $0.poolId,
                        "window": $0.windowId,
                        "remainingPercent": $0.remainingPercent as Any,
                        "resetsAt": $0.resetsAt.map { ISO8601DateFormatter().string(from: $0) } as Any
                    ]
                }
            ]
            if let data = try? JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys]),
               let text = String(data: data, encoding: .utf8) {
                print(text)
            }
        } catch {
            fputs("verify-probe error: \(error)\n", stderr)
            exit(1)
        }
    }
}

struct PulseSwiftUIApp: App {
    @NSApplicationDelegateAdaptor(PulseAppDelegate.self) private var delegate
    private var runtime: PulseRuntime { PulseRuntime.shared }

    var body: some Scene {
        Window("Pulse", id: "dashboard") {
            DashboardSceneBridge(runtime: runtime)
        }
        .defaultSize(width: 1240, height: 780)
        .defaultLaunchBehavior(.suppressed)
        .windowToolbarStyle(.unified)
        .commands {
            PulseCommands(runtime: runtime)
        }

        Settings {
            SettingsSceneBridge(runtime: runtime)
        }
    }
}

extension View {
    /// Builds the content again when the language changes, and gives system controls such as date pickers the same one.
    func localized(_ appState: PulseAppState) -> some View {
        id(appState.preferences.language).environment(\.locale, Localization.locale)
    }
}

private struct DashboardSceneBridge: View {
    let runtime: PulseRuntime
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        // SwiftUI keeps the content of a closed window alive. Taking the pages out gives back most of what they used.
        Group {
            if runtime.appState.isDashboardVisible {
                DashboardView(
                    appState: runtime.appState,
                    ui: runtime.dashboardUI,
                    openSettings: { runtime.showSettings() }
                )
                .localized(runtime.appState)
            } else {
                Color.clear
            }
        }
        .frame(minWidth: DashboardView.minimumSize.width, minHeight: DashboardView.minimumSize.height)
        .onAppear {
            runtime.openDashboardScene = { openWindow(id: "dashboard") }
            runtime.openSettingsScene = { openSettings() }
            runtime.appState.setDashboardVisible(true)
        }
        .onDisappear {
            runtime.appState.setDashboardVisible(false)
        }
    }
}

private struct SettingsSceneBridge: View {
    let runtime: PulseRuntime
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        // Taken out for the same reason as the dashboard. A closed settings window also kept following every refresh,
        // and SwiftUI kept a little more memory each time.
        Group {
            if runtime.isSettingsVisible {
                SettingsView(appState: runtime.appState, ui: runtime.settingsUI)
                    .localized(runtime.appState)
            } else {
                Color.clear
            }
        }
        .frame(minWidth: 660, idealWidth: 720, minHeight: 500, idealHeight: 580)
        .onAppear {
            runtime.openDashboardScene = { openWindow(id: "dashboard") }
            runtime.openSettingsScene = { openSettings() }
            runtime.isSettingsVisible = true
        }
        .onDisappear { runtime.isSettingsVisible = false }
    }
}

struct PulseCommands: Commands {
    let runtime: PulseRuntime
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings

    var body: some Commands {
        let _ = runtime.appState.preferences.language
        CommandGroup(replacing: .appInfo) {
            Button(L("关于 Pulse")) {
                runtime.openDashboardScene = { openWindow(id: "dashboard") }
                runtime.openSettingsScene = { openSettings() }
                runtime.showSettings(section: .about)
            }
        }
        CommandGroup(after: .appInfo) {
            Button(L("检查更新…")) {
                runtime.appState.updater.checkForUpdates()
            }
            .disabled(!runtime.appState.updater.isAvailableInCurrentBundle)
        }
        CommandGroup(after: .sidebar) {
            Section(L("导航")) {
                Button(L("总览")) { runtime.showDashboard(page: .overview) }
                    .keyboardShortcut("1", modifiers: .command)
                Button(L("实时配额")) { runtime.showDashboard(page: .quotas) }
                    .keyboardShortcut("2", modifiers: .command)
                Button(L("会话与项目")) { runtime.showDashboard(page: .sessions) }
                    .keyboardShortcut("3", modifiers: .command)
                Button(L("时段与热力图")) { runtime.showDashboard(page: .activity) }
                    .keyboardShortcut("4", modifiers: .command)
                Button(L("成本与订阅")) { runtime.showDashboard(page: .costs) }
                    .keyboardShortcut("5", modifiers: .command)
                Button(L("洞察与诊断")) { runtime.showDashboard(page: .insights) }
                    .keyboardShortcut("6", modifiers: .command)
                Button(L("使用回顾")) { runtime.showDashboard(page: .recap) }
                    .keyboardShortcut("7", modifiers: .command)
            }
            Divider()
            Button(L("显示或隐藏检查器")) {
                runtime.dashboardUI.showInspector.toggle()
            }
            .keyboardShortcut("i", modifiers: [.option, .command])
            Button(L("刷新数据")) {
                Task { await runtime.appState.refreshAll(force: true) }
            }
            .keyboardShortcut("r", modifiers: .command)
            Button(L("切换币种 (USD / \(runtime.appState.preferences.localCurrency.rawValue))")) {
                runtime.appState.preferences.toggleCurrency()
            }
            .keyboardShortcut("c", modifiers: [.shift, .command])
        }
        CommandGroup(before: .windowArrangement) {
            Button(L("显示主窗口")) {
                runtime.openDashboardScene = { openWindow(id: "dashboard") }
                runtime.openSettingsScene = { openSettings() }
                NSApp.setActivationPolicy(.regular)
                NSApp.activate(ignoringOtherApps: true)
                openWindow(id: "dashboard")
            }
            .keyboardShortcut("0", modifiers: .command)
        }
    }
}

@MainActor
final class PulseAppDelegate: NSObject, NSApplicationDelegate {
    private var menuBar: MenuBarController?
    private var pendingWidgetURL: URL?
    private var windowCloseObserver: NSObjectProtocol?
    private var notificationClicks: NotificationClicks?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSWindow.allowsAutomaticWindowTabbing = false
        ProcessInfo.processInfo.disableAutomaticTermination("Pulse menu bar status item")
        ProcessInfo.processInfo.disableSuddenTermination()
        NSApp.setActivationPolicy(.accessory)

        let runtime = PulseRuntime.shared
        let bar = MenuBarController(
            appState: runtime.appState,
            openDashboard: { page, provider in
                runtime.showDashboard(page: page, providerFilter: provider)
            },
            openSettings: {
                runtime.showSettings()
            },
            quitApp: {
                NSApp.terminate(nil)
            }
        )
        self.menuBar = bar

        windowCloseObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification,
            object: nil,
            queue: .main
        ) { _ in
            Task { @MainActor in
                runtime.handleWindowDidClose()
            }
        }

        bar.start()
        notificationClicks = NotificationClicks { kind, provider in
            switch AlertKind(rawValue: kind) {
            case .unusualUsage:
                runtime.appState.selectedRangePreset = .today
                runtime.showDashboard(page: .sessions, providerFilter: provider)
                Task { await runtime.appState.reloadReports(refreshData: false) }
            case nil: runtime.showSettings(section: .alerts)
            default: runtime.showDashboard(page: .quotas)
            }
        }

        let isProfileMode = CommandLine.arguments.contains("--profile-exercise")
        if isProfileMode {
            runProfileExercise(runtime: runtime, menuBar: bar)
        } else {
            runtime.appState.start()
            if let url = pendingWidgetURL {
                pendingWidgetURL = nil
                application(NSApp, open: [url])
            }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            PulseRuntime.shared.showDashboard()
        }
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        if let windowCloseObserver {
            NotificationCenter.default.removeObserver(windowCloseObserver)
            self.windowCloseObserver = nil
        }
        PulseRuntime.shared.appState.stop()
        menuBar?.stop()
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        guard let url = urls.first, url.scheme?.lowercased() == "pulse" else { return }
        guard menuBar != nil else { pendingWidgetURL = url; return }
        let runtime = PulseRuntime.shared
        let route = (url.host ?? url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))).lowercased()
        switch route {
        case "today":
            runtime.showWidgetReport(.today, models: false)
        case "models", "models-today", "models-month":
            let period: TimeRangePreset = route == "models-today" ? .today : (route == "models-month" ? .days30 : .days7)
            runtime.showWidgetReport(period, models: true)
        case "quotas", "limits":
            runtime.showDashboard(page: .quotas)
            if !runtime.appState.isRefreshing {
                Task { await runtime.appState.refreshAll(force: true) }
            }
        case "activity", "heatmap":
            runtime.showDashboard(page: .activity, clearFilter: true)
        case "sessions", "projects":
            runtime.showDashboard(page: .sessions)
        case "costs", "subscriptions":
            runtime.showDashboard(page: .costs)
        case "insights", "diagnostics":
            runtime.showDashboard(page: .insights)
        default:
            runtime.showDashboard(page: .overview)
        }
    }

    private func runProfileExercise(runtime: PulseRuntime, menuBar: MenuBarController) {
        let state = runtime.appState
        func mark(_ tag: String) {
            fputs("PHASE:\(tag)\n", stderr)
            fflush(stderr)
        }
        Task { @MainActor in
            mark("COLD_SCAN_START")
            await state.loadCachedState()
            await state.refreshAll(force: true)
            mark("COLD_SCAN_DONE")

            try? await Task.sleep(for: .seconds(12))
            mark("IDLE_12S")

            mark("REFRESH_10X_START")
            for _ in 0..<10 {
                await state.refreshAll(force: true)
            }
            mark("REFRESH_10X_DONE")

            menuBar.showPopover()
            try? await Task.sleep(for: .seconds(3))
            mark("POPOVER_OPEN")
            menuBar.stop()
            try? await Task.sleep(for: .seconds(2))
            mark("POPOVER_CLOSED")

            runtime.showDashboard()
            try? await Task.sleep(for: .seconds(4))
            mark("DASHBOARD_OPEN")
            runtime.closeDashboard()
            try? await Task.sleep(for: .seconds(3))
            mark("DASHBOARD_CLOSED")

            runtime.showDashboard()
            try? await Task.sleep(for: .seconds(1))
            runtime.closeDashboard()
            runtime.showSettings()
            try? await Task.sleep(for: .seconds(1))
            runtime.closeSettings()
            try? await Task.sleep(for: .seconds(3))
            mark("WINDOWS_CYCLED_DONE")

            await state.coordinator.resetBackoff()
            await state.refreshAll(force: true)
            try? await Task.sleep(for: .seconds(2))
            mark("WAKE_REFRESH_DONE")

            mark("DONE")
            NSApp.terminate(nil)
        }
    }
}
