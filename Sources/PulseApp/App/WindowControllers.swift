import AppKit
import Observation
import PulseCore
import PulseMacServices
import SwiftUI

@MainActor
@Observable
final class PulseRuntime {
    static let shared = PulseRuntime()

    let appState: PulseAppState
    let dashboardUI = DashboardUIState()
    let settingsUI = SettingsUIState()

    var openDashboardScene: (() -> Void)?
    var openSettingsScene: (() -> Void)?

    /// Whether the settings window has its content. SwiftUI keeps a closed window, so the content is taken out instead.
    var isSettingsVisible = false

    private var initialized = false

    private init() {
        let store = Self.openStore()
        let isProfileMode = CommandLine.arguments.contains("--profile-exercise")
        let updater = PulseUpdateManager(startingUpdater: !isProfileMode)
        self.appState = PulseAppState(store: store, updater: updater)
        self.initialized = true
    }

    /// The database can be busy for a moment, for example while another copy of Pulse closes.
    private static func openStore() -> PulseSQLiteStore {
        while true {
            do {
                return try PulseSQLiteStore(databaseURL: PulseSQLiteStore.defaultDatabaseURL())
            } catch {
                let alert = NSAlert()
                alert.messageText = L("Pulse 无法打开本地数据库")
                alert.informativeText = error.localizedDescription + "\n\n" + L("数据库文件未被改动。")
                alert.addButton(withTitle: L("重试"))
                alert.addButton(withTitle: L("退出"))
                if alert.runModal() != .alertFirstButtonReturn { exit(1) }
            }
        }
    }

    var isReady: Bool { initialized }

    func showDashboard(page: DashboardPage? = nil, providerFilter: ProviderID? = nil, clearFilter: Bool = false) {
        if let page {
            dashboardUI.activePage = page
        }
        if clearFilter || providerFilter != nil {
            dashboardUI.sessionSearchQuery = ""
            dashboardUI.sessionCompanyFilter = nil
            dashboardUI.sessionModel = nil
            dashboardUI.sessionFlag = nil
            dashboardUI.expandedCardKey = nil
        }
        if clearFilter {
            appState.selectedProviderFilter = nil
            appState.clearDrilldown()
        } else if let providerFilter {
            appState.selectedProviderFilter = providerFilter
            appState.clearDrilldown()
        }
        appState.setDashboardVisible(true)
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)

        if let existing = dashboardWindow {
            if existing.isMiniaturized { existing.deminiaturize(nil) }
            existing.makeKeyAndOrderFront(nil)
            return
        }
        if let openDashboardScene {
            openDashboardScene()
        } else {
            _ = performMenuItem { ($0.keyEquivalent == "0" && $0.keyEquivalentModifierMask.contains(.command)) || $0.title == "Pulse" }
        }
    }

    func showWidgetReport(_ preset: TimeRangePreset, models: Bool) {
        appState.selectedRangePreset = preset
        showDashboard(page: .overview, clearFilter: true)
        dashboardUI.lowerTab = models ? .models : .daily
        dashboardUI.requestModelList = models
    }

    func showSettings(section: SettingsSection? = nil) {
        let resolvedSection = section ?? appState.settingsDestination
        appState.settingsDestination = nil
        if let resolvedSection {
            settingsUI.selectedSection = resolvedSection
        }
        if let model = appState.pricingDraft {
            settingsUI.newModel = model
            settingsUI.newInput = ""
            settingsUI.newOutput = ""
            settingsUI.newCacheRead = ""
            appState.pricingDraft = nil
        }
        isSettingsVisible = true
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)

        if let existing = settingsWindow {
            if existing.isMiniaturized { existing.deminiaturize(nil) }
            existing.makeKeyAndOrderFront(nil)
            return
        }
        if let openSettingsScene {
            openSettingsScene()
        } else if !performMenuItem(matching: { $0.keyEquivalent == "," && $0.keyEquivalentModifierMask.contains(.command) }) {
            NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil)
        }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if self.settingsWindow == nil || self.settingsWindow?.isVisible == false {
                if !self.performMenuItem(matching: { $0.keyEquivalent == "," && $0.keyEquivalentModifierMask.contains(.command) }) {
                    NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil)
                }
            }
        }
    }

    func toggleSidebar() {
        if dashboardWindow == nil { showDashboard() }
        dashboardUI.toggleSidebar()
    }

    func closeDashboard() {
        dashboardWindow?.close()
    }

    func closeSettings() {
        settingsWindow?.close()
    }

    func handleWindowDidClose() {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            let anyStandardVisible = NSApp.windows.contains { win in
                win.isVisible && win.canBecomeMain && !(win is NSPanel)
            }
            if self.settingsWindow?.isVisible != true { self.isSettingsVisible = false }
            if !anyStandardVisible {
                self.appState.setDashboardVisible(false)
                NSApp.setActivationPolicy(.accessory)
            }
            PulseMemoryReclaimer.releaseUnusedMemory()
        }
    }

    private func performMenuItem(matching predicate: (NSMenuItem) -> Bool) -> Bool {
        guard let mainMenu = NSApp.mainMenu else { return false }
        for topItem in mainMenu.items {
            guard let submenu = topItem.submenu else { continue }
            for (index, item) in submenu.items.enumerated() where predicate(item) {
                submenu.performActionForItem(at: index)
                return true
            }
        }
        return false
    }

    private var dashboardWindow: NSWindow? {
        NSApp.windows.first { win in
            guard !(win is NSPanel), win.canBecomeMain else { return false }
            let id = win.identifier?.rawValue ?? ""
            return id == "dashboard" || id.hasPrefix("dashboard-") || win.title == "Pulse"
        }
    }

    private var settingsWindow: NSWindow? {
        NSApp.windows.first { win in
            guard !(win is NSPanel) else { return false }
            let id = win.identifier?.rawValue ?? ""
            return id.contains("Settings") || id.contains("settings") || win.className.contains("Settings")
        }
    }
}
