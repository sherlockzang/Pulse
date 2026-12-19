import AppKit
import Observation
import PulseCore
import PulseMacServices
import SwiftUI

struct PanelToggleGate {
    private(set) var suppressesNextToggle = false

    mutating func panelDidClose() {
        suppressesNextToggle = true
    }

    mutating func consumeSuppression() -> Bool {
        guard suppressesNextToggle else { return false }
        suppressesNextToggle = false
        return true
    }

    mutating func clearSuppression() {
        suppressesNextToggle = false
    }
}

@MainActor
final class MenuBarController: NSObject, NSPopoverDelegate {
    private static let panelWidth: CGFloat = 360
    private static let panelScreenMargin: CGFloat = 32
    private static let panelMinHeight: CGFloat = 260

    private let appState: PulseAppState
    private let openDashboard: @MainActor () -> Void
    private let openSettings: @MainActor () -> Void
    private let quitApp: @MainActor () -> Void

    private var statusItem: NSStatusItem?
    private var popover: NSPopover?
    private var toggleGate = PanelToggleGate()
    private var isStarted = false

    init(
        appState: PulseAppState,
        openDashboard: @escaping @MainActor () -> Void,
        openSettings: @escaping @MainActor () -> Void,
        quitApp: @escaping @MainActor () -> Void
    ) {
        self.appState = appState
        self.openDashboard = openDashboard
        self.openSettings = openSettings
        self.quitApp = quitApp
        super.init()
    }

    func start() {
        guard !isStarted else { return }
        isStarted = true

        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem = item
        if let button = item.button {
            button.target = self
            button.action = #selector(handleStatusButtonClick(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            button.imagePosition = .imageLeading
            button.font = .monospacedDigitSystemFont(ofSize: NSFont.menuBarFont(ofSize: 0).pointSize, weight: .regular)
        }
        trackState()
    }

    func stop() {
        isStarted = false
        popover?.performClose(nil)
        releasePopover()
        if let statusItem {
            NSStatusBar.system.removeStatusItem(statusItem)
            self.statusItem = nil
        }
    }

    @objc
    private func handleStatusButtonClick(_ sender: NSStatusBarButton) {
        if let event = NSApp.currentEvent, event.type == .rightMouseUp {
            showContextMenu(from: sender)
            return
        }
        guard !toggleGate.consumeSuppression() else { return }
        if popover?.isShown == true {
            popover?.performClose(sender)
        } else {
            showPopover()
        }
    }

    private func showContextMenu(from button: NSStatusBarButton) {
        let menu = NSMenu()
        let refreshItem = NSMenuItem(title: "立即刷新", action: #selector(menuRefresh), keyEquivalent: "r")
        refreshItem.target = self
        menu.addItem(refreshItem)

        let dashItem = NSMenuItem(title: "打开详情窗口…", action: #selector(menuOpenDashboard), keyEquivalent: "")
        dashItem.target = self
        menu.addItem(dashItem)

        let updateTitle: String
        if let avail = appState.updater.availableVersion {
            updateTitle = "发现新版本 v\(avail)…"
        } else {
            updateTitle = "检查更新…"
        }
        let updateItem = NSMenuItem(title: updateTitle, action: #selector(menuCheckForUpdates), keyEquivalent: "")
        updateItem.target = self
        updateItem.isEnabled = appState.updater.isAvailableInCurrentBundle
        menu.addItem(updateItem)

        let settingsItem = NSMenuItem(title: "设置…", action: #selector(menuOpenSettings), keyEquivalent: ",")
        settingsItem.target = self
        menu.addItem(settingsItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: "退出 Pulse", action: #selector(menuQuit), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        statusItem?.menu = menu
        button.performClick(nil)
        statusItem?.menu = nil
    }

    @objc private func menuRefresh() {
        Task { await appState.refreshAll(force: true) }
    }
    @objc private func menuOpenDashboard() {
        popover?.performClose(nil)
        openDashboard()
    }
    @objc private func menuCheckForUpdates() {
        popover?.performClose(nil)
        appState.updater.checkForUpdates()
    }
    @objc private func menuOpenSettings() {
        popover?.performClose(nil)
        openSettings()
    }
    @objc private func menuQuit() {
        quitApp()
    }

    func showPopover() {
        guard let button = statusItem?.button else { return }
        let pop = NSPopover()
        pop.behavior = .transient
        pop.animates = true
        pop.delegate = self
        popover = pop

        let root = PopoverView(
            appState: appState,
            maxHeight: panelMaxHeight,
            openDashboard: { [weak self] in
                self?.popover?.performClose(nil)
                self?.openDashboard()
            },
            openSettings: { [weak self] in
                self?.popover?.performClose(nil)
                self?.openSettings()
            }
        )
        let host = NSHostingController(rootView: root)
        host.sizingOptions = [.preferredContentSize]
        let fit = host.sizeThatFits(in: NSSize(width: Self.panelWidth, height: .greatestFiniteMagnitude))
        let contentSize = NSSize(width: Self.panelWidth, height: min(panelMaxHeight, max(Self.panelMinHeight, ceil(fit.height))))
        host.preferredContentSize = contentSize
        pop.contentViewController = host
        pop.contentSize = contentSize

        // Activate before presenting so macOS 26/27 Liquid Glass resolves active material appearance.
        NSApp.activate(ignoringOtherApps: true)
        pop.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        pop.contentViewController?.view.window?.makeKey()
    }

    func popoverDidClose(_ notification: Notification) {
        guard let closed = notification.object as? NSPopover, closed === popover else { return }
        toggleGate.panelDidClose()
        releasePopover()
        DispatchQueue.main.async { [weak self] in
            self?.toggleGate.clearSuppression()
        }
    }

    private func releasePopover() {
        popover?.delegate = nil
        popover?.contentViewController = nil
        popover = nil
        DispatchQueue.main.async {
            PulseMemoryReclaimer.releaseUnusedMemory()
        }
    }

    private var panelMaxHeight: CGFloat {
        let buttonWindow = statusItem?.button?.window
        guard let screen = buttonWindow?.screen ?? NSScreen.main else { return 560 }
        let top = min(buttonWindow?.frame.minY ?? .greatestFiniteMagnitude, screen.visibleFrame.maxY)
        return max(Self.panelMinHeight, top - screen.visibleFrame.minY - Self.panelScreenMargin)
    }

    private func trackState() {
        guard isStarted else { return }
        withObservationTracking {
            let _ = appState.preferences.displayStyle
            let _ = appState.preferences.valueMode
            let _ = appState.preferences.compactMenuBar
            let _ = appState.preferences.menuBarVisibleProviders
            let _ = appState.preferences.trackedProviders
            let _ = appState.preferences.antigravityPinnedPoolId
            let _ = appState.preferences.pinnedMetricByProvider
            let _ = appState.preferences.currency
            let _ = appState.quotaStates
            let _ = appState.todaySummary
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.trackState()
            }
        }
        renderStatusItem()
    }

    private func renderStatusItem() {
        guard let button = statusItem?.button else { return }
        let prefs = appState.preferences

        if prefs.displayStyle == .iconOnly {
            button.title = ""
            button.image = templateSymbolImage("waveform.path.ecg")
            button.toolTip = accessibilitySummary()
            button.setAccessibilityLabel(accessibilitySummary())
            return
        }

        let visibleProviders: [ProviderID]
        switch prefs.displayStyle {
        case .singlePrimary:
            visibleProviders = Array(prefs.menuBarVisibleProviders.filter { prefs.trackedProviders.contains($0) }.prefix(1))
        case .dualCompact, .withTodayStats:
            visibleProviders = prefs.menuBarVisibleProviders.filter { prefs.trackedProviders.contains($0) }
        case .iconOnly:
            visibleProviders = []
        }

        let sep = prefs.compactMenuBar ? " " : "  "
        var parts: [String] = []
        for pid in visibleProviders {
            let state = appState.quotaStates[pid]
            let window = appState.primaryWindow(for: pid)
            let isStale = state?.health.status == .stale
            let pctStr: String
            if let pct = (prefs.valueMode == .remaining ? window?.remainingPercent : window?.usedPercent) {
                pctStr = "\(Int(pct.rounded()))%"
            } else {
                pctStr = "—"
            }
            let suffix = isStale ? "⚠︎" : ""
            parts.append("\(pid.menuBarAbbreviation) \(pctStr)\(suffix)")
        }

        if prefs.displayStyle == .withTodayStats {
            let tokens = PulseDateHelpers.formatCompactTokens(appState.todaySummary.totalTokens)
            let est = PulseDateHelpers.formatCurrency(appState.todaySummary.estimatedAPIEquivalentUSD, currency: prefs.currency)
            parts.append("\(tokens) \(est)")
        }

        let finalTitle = parts.isEmpty ? "—" : parts.joined(separator: sep)
        button.image = parts.isEmpty ? templateSymbolImage("waveform.path.ecg") : nil
        button.title = " " + finalTitle
        button.font = .monospacedDigitSystemFont(ofSize: NSFont.menuBarFont(ofSize: 0).pointSize, weight: .medium)
        button.toolTip = accessibilitySummary()
        button.setAccessibilityLabel(accessibilitySummary())
    }

    private func accessibilitySummary() -> String {
        let modeText = appState.preferences.valueMode == .remaining ? "剩余" : "已用"
        var chunks: [String] = ["Pulse"]
        for pid in appState.preferences.menuBarVisibleProviders {
            let w = appState.primaryWindow(for: pid)
            if let pct = (appState.preferences.valueMode == .remaining ? w?.remainingPercent : w?.usedPercent) {
                chunks.append("\(pid.displayName) \(modeText) \(Int(pct.rounded()))%")
            } else {
                chunks.append("\(pid.displayName) 暂无数据")
            }
        }
        chunks.append("今日 \(PulseDateHelpers.formatCompactTokens(appState.todaySummary.totalTokens)) Tokens")
        return chunks.joined(separator: "，")
    }

    private func templateSymbolImage(_ symbolName: String) -> NSImage? {
        guard let img = NSImage(systemSymbolName: symbolName, accessibilityDescription: "Pulse")?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 13.5, weight: .medium)) else {
            return nil
        }
        img.isTemplate = true
        return img
    }
}
