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
                "filesDiscovered": sync.filesDiscovered,
                "filesParsed": sync.filesParsed,
                "eventsIngested": sync.eventsIngested,
                "dbTotalEvents": try await store.eventCount(),
                "dbQuotaSnapshots": try await store.quotaSnapshotCount(),
                "today": [
                    "totalTokens": todayReport.cost.totalTokens,
                    "inputTokens": todayReport.inputTokens,
                    "cachedInputTokens": todayReport.cachedInputTokens,
                    "outputTokens": todayReport.outputTokens,
                    "reasoningTokens": todayReport.reasoningTokens,
                    "estimatedAPIEquivalentUSD": round(todayReport.cost.estimatedAPIEquivalentUSD * 100) / 100,
                    "coverageRatio": round(todayReport.cost.coverageRatio * 10000) / 10000,
                    "unpricedModels": todayReport.cost.unpricedModels,
                    "models": todayReport.models.map { ["model": $0.modelId, "tokens": $0.totalTokens, "priced": $0.isPriced, "usd": round($0.estimatedAPIEquivalentUSD * 100) / 100] }
                ],
                "days30": [
                    "totalTokens": d30Report.cost.totalTokens,
                    "inputTokens": d30Report.inputTokens,
                    "cachedInputTokens": d30Report.cachedInputTokens,
                    "outputTokens": d30Report.outputTokens,
                    "reasoningTokens": d30Report.reasoningTokens,
                    "estimatedAPIEquivalentUSD": round(d30Report.cost.estimatedAPIEquivalentUSD * 100) / 100,
                    "coverageRatio": round(d30Report.cost.coverageRatio * 10000) / 10000,
                    "unpricedModels": d30Report.cost.unpricedModels,
                    "models": d30Report.models.map { ["model": $0.modelId, "tokens": $0.totalTokens, "priced": $0.isPriced, "usd": round($0.estimatedAPIEquivalentUSD * 100) / 100] }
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

    init(arguments: [String]) {
        self.launchArguments = arguments
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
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
            openDashboard: { coordinator.showDashboard() },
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
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        appState?.stop()
        menuBar?.stop()
    }

    private func installMainMenu() {
        let mainMenu = NSMenu()
        let appItem = NSMenuItem()
        let appMenu = NSMenu()

        appMenu.addItem(withTitle: "检查更新…", action: #selector(checkForUpdatesAction), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "设置…", action: #selector(openSettingsAction), keyEquivalent: ",")
        appMenu.addItem(withTitle: "刷新数据", action: #selector(refreshAction), keyEquivalent: "r")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "关闭窗口", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "退出 Pulse", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")

        appItem.submenu = appMenu
        mainMenu.addItem(appItem)
        NSApp.mainMenu = mainMenu
    }

    @objc private func checkForUpdatesAction() {
        appState?.updater.checkForUpdates()
    }

    @objc private func openSettingsAction() {
        windows?.showSettings()
    }

    @objc private func refreshAction() {
        Task { await appState?.refreshAll(force: true) }
    }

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
