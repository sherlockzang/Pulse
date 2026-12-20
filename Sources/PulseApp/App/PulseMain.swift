import AppKit
import Foundation
import PulseCore
import PulseMacServices

@main
struct PulseLauncher {
    static func main() {
        let args = CommandLine.arguments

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

        // Normal native macOS menu bar GUI launch (also supports opt-in --profile-exercise and --verify-sparkle-feed)
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let delegate = PulseAppDelegate(arguments: args)
        app.delegate = delegate
        withExtendedLifetime(delegate) {
            app.run()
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

@MainActor
final class PulseAppDelegate: NSObject, NSApplicationDelegate {
    private let launchArguments: [String]
    private var appState: PulseAppState?
    private var menuBar: MenuBarController?
    private var windows: WindowCoordinator?
    private var pendingWidgetURL: URL?

    init(arguments: [String]) {
        self.launchArguments = arguments
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSWindow.allowsAutomaticWindowTabbing = false
        if let feedArg = launchArguments.first(where: { $0.hasPrefix("--verify-sparkle-feed=") }) {
            let feedURL = String(feedArg.dropFirst("--verify-sparkle-feed=".count))
            let channelArg = launchArguments.first(where: { $0.hasPrefix("--channel=") }).map { String($0.dropFirst("--channel=".count)) } ?? "stable"
            let channel: UpdateChannel = channelArg == "beta" ? .beta : .stable
            runSparkleFeedVerification(feedURL: feedURL, channel: channel)
            return
        }

        let store: PulseSQLiteStore
        do {
            store = try PulseSQLiteStore(databaseURL: PulseSQLiteStore.defaultDatabaseURL())
        } catch {
            let alert = NSAlert()
            alert.messageText = "Pulse 无法初始化本地数据库"
            alert.informativeText = error.localizedDescription
            alert.runModal()
            NSApp.terminate(nil)
            return
        }

        let isProfileMode = launchArguments.contains("--profile-exercise")
        let updater = PulseUpdateManager(startingUpdater: !isProfileMode)
        let state = PulseAppState(store: store, updater: updater)
        let coordinator = WindowCoordinator(appState: state)
        let bar = MenuBarController(
            appState: state,
            openDashboard: { page, provider in
                coordinator.showDashboard(page: page, providerFilter: provider)
            },
            openSettings: { coordinator.showSettings() },
            quitApp: { NSApp.terminate(nil) }
        )

        self.appState = state
        self.windows = coordinator
        self.menuBar = bar

        installMainMenu()
        bar.start()

        if isProfileMode {
            runProfileExercise(state: state, menuBar: bar, windows: coordinator)
        } else {
            state.start()
            if let url = pendingWidgetURL {
                pendingWidgetURL = nil
                application(NSApp, open: [url])
            }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        appState?.stop()
        menuBar?.stop()
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        guard let url = urls.first, url.scheme?.lowercased() == "pulse" else { return }
        guard windows != nil else { pendingWidgetURL = url; return }
        let route = (url.host ?? url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))).lowercased()
        switch route {
        case "today":
            windows?.showWidgetReport(.today, models: false)
        case "models", "models-today", "models-month":
            let period: TimeRangePreset = route == "models-today" ? .today : (route == "models-month" ? .days30 : .days7)
            windows?.showWidgetReport(period, models: true)
        case "quotas", "limits":
            windows?.showDashboard(page: .quotas)
            if let state = appState, !state.isRefreshing {
                Task { await state.refreshAll(force: true) }
            }
        case "activity", "heatmap":
            windows?.showDashboard(page: .activity, clearFilter: true)
        case "sessions", "projects":
            windows?.showDashboard(page: .sessions)
        case "costs", "subscriptions":
            windows?.showDashboard(page: .costs)
        case "insights", "diagnostics":
            windows?.showDashboard(page: .insights)
        default:
            windows?.showDashboard(page: .overview)
        }
    }

    private func installMainMenu() {
        let mainMenu = NSMenu()

        // 1. App Menu (Pulse)
        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        let aboutItem = NSMenuItem(title: "关于 Pulse", action: #selector(openAboutAction), keyEquivalent: "")
        aboutItem.target = self
        appMenu.addItem(aboutItem)
        let updateItem = NSMenuItem(title: "检查更新…", action: #selector(checkForUpdatesAction), keyEquivalent: "")
        updateItem.target = self
        appMenu.addItem(updateItem)
        appMenu.addItem(.separator())
        let settingsItem = NSMenuItem(title: "设置…", action: #selector(openSettingsAction), keyEquivalent: ",")
        settingsItem.target = self
        appMenu.addItem(settingsItem)
        let refreshItem = NSMenuItem(title: "刷新数据", action: #selector(refreshAction), keyEquivalent: "r")
        refreshItem.target = self
        appMenu.addItem(refreshItem)
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "退出 Pulse", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        mainMenu.addItem(appItem)

        // 2. Edit Menu (enables standard ⌘Z / ⌘X / ⌘C / ⌘V / ⌘A in all TextFields)
        let editItem = NSMenuItem()
        let editMenu = NSMenu(title: "编辑")
        editMenu.addItem(withTitle: "撤销", action: Selector(("undo:")), keyEquivalent: "z")
        let redoItem = NSMenuItem(title: "重做", action: Selector(("redo:")), keyEquivalent: "Z")
        redoItem.keyEquivalentModifierMask = [.command, .shift]
        editMenu.addItem(redoItem)
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "剪切", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "拷贝", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = editMenu
        mainMenu.addItem(editItem)

        // 3. View Menu (⌘1–⌘6 jump directly to Dashboard sections)
        let viewItem = NSMenuItem()
        let viewMenu = NSMenu(title: "显示")
        let pageItems: [(String, Selector, String)] = [
            ("总览", #selector(showOverviewAction), "1"),
            ("实时配额", #selector(showQuotasAction), "2"),
            ("会话与项目", #selector(showSessionsAction), "3"),
            ("时段与热力图", #selector(showActivityAction), "4"),
            ("成本与订阅", #selector(showCostsAction), "5"),
            ("洞察与诊断", #selector(showInsightsAction), "6")
        ]
        for (title, sel, key) in pageItems {
            let item = NSMenuItem(title: title, action: sel, keyEquivalent: key)
            item.target = self
            viewMenu.addItem(item)
        }
        viewMenu.addItem(.separator())
        let sidebarItem = NSMenuItem(title: "显示或隐藏侧边栏", action: #selector(toggleSidebarAction), keyEquivalent: "s")
        sidebarItem.keyEquivalentModifierMask = [.control, .command]
        sidebarItem.target = self
        viewMenu.addItem(sidebarItem)
        let refreshViewItem = NSMenuItem(title: "刷新数据", action: #selector(refreshAction), keyEquivalent: "r")
        refreshViewItem.target = self
        viewMenu.addItem(refreshViewItem)
        viewItem.submenu = viewMenu
        mainMenu.addItem(viewItem)

        // 4. Window Menu
        let windowItem = NSMenuItem()
        let windowMenu = NSMenu(title: "窗口")
        let dashItem = NSMenuItem(title: "显示主窗口", action: #selector(showDashboardAction), keyEquivalent: "0")
        dashItem.target = self
        windowMenu.addItem(dashItem)
        windowMenu.addItem(withTitle: "最小化", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowMenu.addItem(withTitle: "缩放", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        windowMenu.addItem(.separator())
        windowMenu.addItem(withTitle: "关闭窗口", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        windowItem.submenu = windowMenu
        mainMenu.addItem(windowItem)

        NSApp.mainMenu = mainMenu
        NSApp.windowsMenu = windowMenu
    }

    @objc private func openAboutAction() {
        windows?.showSettings(section: .about)
    }

    @objc private func checkForUpdatesAction() {
        appState?.updater.checkForUpdates()
    }

    @objc private func openSettingsAction() {
        windows?.showSettings()
    }

    @objc private func toggleSidebarAction() { windows?.toggleSidebar() }

    @objc private func refreshAction() {
        Task { await appState?.refreshAll(force: true) }
    }

    @objc private func showDashboardAction() {
        windows?.showDashboard()
    }

    @objc private func showOverviewAction() { windows?.showDashboard(page: .overview) }
    @objc private func showQuotasAction() { windows?.showDashboard(page: .quotas) }
    @objc private func showSessionsAction() { windows?.showDashboard(page: .sessions) }
    @objc private func showActivityAction() { windows?.showDashboard(page: .activity) }
    @objc private func showCostsAction() { windows?.showDashboard(page: .costs) }
    @objc private func showInsightsAction() { windows?.showDashboard(page: .insights) }

    private func runSparkleFeedVerification(feedURL: String, channel: UpdateChannel) {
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

    private func runProfileExercise(state: PulseAppState, menuBar: MenuBarController, windows: WindowCoordinator) {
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

            windows.showDashboard()
            try? await Task.sleep(for: .seconds(4))
            mark("DASHBOARD_OPEN")
            windows.closeDashboard()
            try? await Task.sleep(for: .seconds(3))
            mark("DASHBOARD_CLOSED")

            windows.showDashboard()
            try? await Task.sleep(for: .seconds(1))
            windows.closeDashboard()
            windows.showSettings()
            try? await Task.sleep(for: .seconds(1))
            windows.closeSettings()
            try? await Task.sleep(for: .seconds(3))
            mark("WINDOWS_CYCLED_DONE")

            // Simulate wake refresh
            await state.coordinator.resetBackoff()
            await state.refreshAll(force: true)
            try? await Task.sleep(for: .seconds(2))
            mark("WAKE_REFRESH_DONE")

            mark("DONE")
            NSApp.terminate(nil)
        }
    }
}
