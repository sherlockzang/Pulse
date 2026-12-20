import AppKit
import PulseCore
import PulseMacServices
import SwiftUI

@MainActor
final class WindowCoordinator: NSObject, NSWindowDelegate {
    private let appState: PulseAppState
    private var dashboardUI: DashboardUIState?
    private var settingsUI: SettingsUIState?
    private var dashboardWindow: NSWindow?
    private var settingsWindow: NSWindow?
    private var suspendTask: Task<Void, Never>?
    private var savedScrollOrigin: NSPoint?
    private var suspended = false

    init(appState: PulseAppState) {
        self.appState = appState
        super.init()
    }

    func showDashboard(page: DashboardPage? = nil, providerFilter: ProviderID? = nil, clearFilter: Bool = false) {
        if let win = dashboardWindow {
            resumeDashboard(win, refresh: false)
            if let page { dashboardUI?.activePage = page }
            if clearFilter || providerFilter != nil {
                dashboardUI?.sessionSearchQuery = ""
                dashboardUI?.sessionCompanyFilter = nil
                dashboardUI?.sessionModel = nil
                dashboardUI?.expandedCardKey = nil
            }
            if clearFilter {
                appState.selectedProviderFilter = nil
                appState.clearDrilldown()
            } else if let providerFilter {
                appState.selectedProviderFilter = providerFilter
                appState.clearDrilldown()
            }
            appState.setDashboardVisible(true)
            activateAndBringFront(win)
            return
        }
        let ui = DashboardUIState()
        if let page { ui.activePage = page }
        if clearFilter {
            appState.selectedProviderFilter = nil
            appState.clearDrilldown()
        } else if let providerFilter {
            appState.selectedProviderFilter = providerFilter
            appState.clearDrilldown()
        }
        self.dashboardUI = ui
        appState.setDashboardVisible(true)

        let host = NSHostingController(rootView: DashboardView(
            appState: appState,
            ui: ui,
            openSettings: { [weak self] in self?.showSettings() }
        ))
        let win = NSWindow(contentViewController: host)
        host.sizingOptions = []
        host.safeAreaRegions = []
        win.title = "Pulse"
        win.titleVisibility = .hidden
        win.titlebarSeparatorStyle = .none
        win.setContentSize(NSSize(width: 1180, height: 760))
        win.minSize = NSSize(width: 1020, height: 660)
        win.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        win.toolbarStyle = .unifiedCompact
        win.titlebarAppearsTransparent = true
        win.tabbingMode = .disallowed
        win.isReleasedWhenClosed = false
        win.setFrameAutosaveName("PulseDashboardWindow.v3")
        if !win.setFrameUsingName("PulseDashboardWindow.v3") {
            win.center()
        }
        win.delegate = self
        dashboardWindow = win
        activateAndBringFront(win)
    }

    func showWidgetReport(_ preset: TimeRangePreset, models: Bool) {
        appState.selectedRangePreset = preset
        showDashboard(page: .overview, clearFilter: true)
        dashboardUI?.resetPagination()
        dashboardUI?.lowerTab = models ? .models : .daily
        dashboardUI?.requestModelList = models
        if !models, let scroll = dashboardWindow?.contentView.flatMap(firstScrollView) {
            scroll.contentView.scroll(to: .zero)
            scroll.reflectScrolledClipView(scroll.contentView)
        }
    }

    private func firstScrollView(_ view: NSView) -> NSScrollView? {
        if let scroll = view as? NSScrollView { return scroll }
        for child in view.subviews {
            if let scroll = firstScrollView(child) { return scroll }
        }
        return nil
    }

    // Suspend only a fully obscured or minimized window. Filters, open page, and selection
    // live in DashboardUIState, while the menu, quota polling, and widgets stay available.
    private func scheduleSuspension(_ win: NSWindow) {
        guard !suspended, suspendTask == nil else { return }
        suspendTask = Task { [weak self, weak win] in
            do { try await Task.sleep(for: .seconds(12)) } catch { return }
            guard let self, let win, win === dashboardWindow else { return }
            suspendTask = nil
            guard win.isMiniaturized || !win.occlusionState.contains(.visible),
                  !win.inLiveResize, win.attachedSheet == nil,
                  let ui = dashboardUI, !ui.showCustomRangePopover, !ui.showClearConfirm,
                  !ui.showCostAnalysisSheet, !ui.showGroupEditor, ui.inspectingProject == nil,
                  ui.inspectingSession == nil, ui.activePage != .costs else { return }
            savedScrollOrigin = win.contentView.flatMap(firstScrollView)?.contentView.bounds.origin
            suspended = true
            appState.suspendDashboard()
            let size = win.contentView?.bounds.size ?? win.frame.size
            win.contentViewController = nil
            win.contentView = NSView(frame: NSRect(origin: .zero, size: size))
            await Task.yield()
            PulseMemoryReclaimer.releaseUnusedMemory()
        }
    }

    private func resumeDashboard(_ win: NSWindow, refresh: Bool = true) {
        suspendTask?.cancel()
        suspendTask = nil
        guard suspended, let ui = dashboardUI else { return }
        suspended = false
        let frame = win.frame
        let host = NSHostingController(rootView: DashboardView(
            appState: appState, ui: ui, openSettings: { [weak self] in self?.showSettings() }
        ))
        host.safeAreaRegions = []
        host.sizingOptions = []
        host.view.frame = win.contentView?.bounds ?? NSRect(origin: .zero, size: frame.size)
        win.contentViewController = host
        if win.frame != frame { win.setFrame(frame, display: true) }
        if refresh { appState.setDashboardVisible(true) }
        if let origin = savedScrollOrigin, origin.y > 0, refresh {
            DispatchQueue.main.async { [weak self, weak win] in
                guard let self, let win, let view = win.contentView, let scroll = firstScrollView(view) else { return }
                scroll.contentView.scroll(to: origin)
                scroll.reflectScrolledClipView(scroll.contentView)
            }
        }
        savedScrollOrigin = nil
    }

    func windowDidChangeOcclusionState(_ notification: Notification) {
        guard let win = notification.object as? NSWindow, win === dashboardWindow else { return }
        if win.occlusionState.contains(.visible) && !win.isMiniaturized {
            resumeDashboard(win)
        } else {
            scheduleSuspension(win)
        }
    }

    func windowDidMiniaturize(_ notification: Notification) {
        if let win = notification.object as? NSWindow, win === dashboardWindow { scheduleSuspension(win) }
    }

    func windowDidDeminiaturize(_ notification: Notification) {
        if let win = notification.object as? NSWindow, win === dashboardWindow { resumeDashboard(win) }
    }

    func showSettings(section: SettingsSection? = nil) {
        let section = section ?? appState.settingsDestination
        appState.settingsDestination = nil
        if let win = settingsWindow {
            if let section { settingsUI?.selectedSection = section }
            if let model = appState.pricingDraft {
                settingsUI?.newModel = model
                settingsUI?.newInput = ""
                settingsUI?.newOutput = ""
                settingsUI?.newCacheRead = ""
                appState.pricingDraft = nil
            }
            activateAndBringFront(win)
            return
        }
        let ui = SettingsUIState()
        if let section { ui.selectedSection = section }
        if let model = appState.pricingDraft { ui.newModel = model; appState.pricingDraft = nil }
        self.settingsUI = ui
        let host = NSHostingController(rootView: SettingsView(appState: appState, ui: ui))
        let win = NSWindow(contentViewController: host)
        win.title = "Pulse 设置"
        win.setContentSize(NSSize(width: 800, height: 580))
        win.minSize = NSSize(width: 740, height: 520)
        win.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        win.toolbarStyle = .unified
        win.tabbingMode = .disallowed
        win.isReleasedWhenClosed = false
        win.setFrameAutosaveName("PulseSettingsWindow.v2")
        if !win.setFrameUsingName("PulseSettingsWindow.v2") {
            win.center()
        }
        win.delegate = self
        settingsWindow = win
        activateAndBringFront(win)
    }

    func toggleSidebar() {
        if dashboardWindow == nil { showDashboard() }
        dashboardUI?.toggleSidebar()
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
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        let closing = notification.object as? NSWindow
        if closing === dashboardWindow {
            suspendTask?.cancel()
            suspendTask = nil
            suspended = false
            savedScrollOrigin = nil
            dashboardUI?.searchDebounceTask?.cancel()
            dashboardWindow?.delegate = nil
            dashboardWindow?.contentViewController = nil
            dashboardWindow?.contentView = nil
            dashboardWindow = nil
            dashboardUI = nil
            appState.setDashboardVisible(false)
        } else if closing === settingsWindow {
            settingsWindow?.contentViewController = nil
            settingsWindow?.contentView = nil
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
