import AppKit
import PulseMacServices
import SwiftUI

@MainActor
final class WindowCoordinator: NSObject, NSWindowDelegate {
    private let appState: PulseAppState
    private var dashboardUI: DashboardUIState?
    private var settingsUI: SettingsUIState?
    private var dashboardWindow: NSWindow?
    private var settingsWindow: NSWindow?

    init(appState: PulseAppState) {
        self.appState = appState
        super.init()
    }

    func showDashboard() {
        if let win = dashboardWindow {
            appState.setDashboardVisible(true)
            activateAndBringFront(win)
            return
        }
        let ui = DashboardUIState()
        self.dashboardUI = ui
        appState.setDashboardVisible(true)

        let host = NSHostingController(rootView: DashboardView(appState: appState, ui: ui))
        let win = NSWindow(contentViewController: host)
        win.title = "Pulse — 用量与配额详情"
        win.setContentSize(NSSize(width: 980, height: 660))
        win.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        win.titlebarAppearsTransparent = false
        win.isReleasedWhenClosed = false
        win.setFrameAutosaveName("PulseDashboardWindow")
        if !win.setFrameUsingName("PulseDashboardWindow") {
            win.center()
        }
        win.delegate = self
        dashboardWindow = win
        activateAndBringFront(win)
    }

    func showSettings() {
        if let win = settingsWindow {
            activateAndBringFront(win)
            return
        }
        let ui = SettingsUIState()
        self.settingsUI = ui
        let host = NSHostingController(rootView: SettingsView(appState: appState, ui: ui))
        let win = NSWindow(contentViewController: host)
        win.title = "Pulse 设置"
        win.setContentSize(NSSize(width: 660, height: 520))
        win.styleMask = [.titled, .closable, .miniaturizable]
        win.isReleasedWhenClosed = false
        win.setFrameAutosaveName("PulseSettingsWindow")
        if !win.setFrameUsingName("PulseSettingsWindow") {
            win.center()
        }
        win.delegate = self
        settingsWindow = win
        activateAndBringFront(win)
    }

    func closeDashboard() {
        dashboardWindow?.close()
    }

    func closeSettings() {
        settingsWindow?.close()
    }

    private func activateAndBringFront(_ window: NSWindow) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        let closing = notification.object as? NSWindow
        if closing === dashboardWindow {
            dashboardUI?.searchDebounceTask?.cancel()
            dashboardWindow?.contentViewController = nil
            dashboardWindow?.delegate = nil
            dashboardWindow = nil
            dashboardUI = nil
            appState.setDashboardVisible(false)
        } else if closing === settingsWindow {
            settingsWindow?.contentViewController = nil
            settingsWindow?.delegate = nil
            settingsWindow = nil
            settingsUI = nil
        }

        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            let anyVisible = (self.dashboardWindow?.isVisible == true) || (self.settingsWindow?.isVisible == true)
            if !anyVisible {
                NSApp.setActivationPolicy(.accessory)
            }
            PulseMemoryReclaimer.releaseUnusedMemory()
        }
    }
}
