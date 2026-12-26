import AppKit
import Observation
import PulseCore
import PulseMacServices
import SwiftUI

struct MenuBarMetricItem: Equatable, Sendable {
    let label: String?     // superscript micro-label ("S", "W", "Cl", etc.) when >1 metric
    let valueText: String  // "0", "47", "12.4M", "$4.20", "↻2"
    let suffix: String?    // "%" collapsed across provider metrics
    let isStale: Bool
    let isAtRisk: Bool
}

struct MenuBarProviderGroup: Equatable, Sendable {
    let provider: ProviderID
    let items: [MenuBarMetricItem]
    var accountTag: String? = nil
    var iconStyle = MenuBarIconStyle.logo
}

/// Pixel-accurate monochrome template `NSImage` compositor matching `ai-usage-menubar` (Image 1).
@MainActor
enum MenuBarStatusImageRenderer {
    private static let labelValueSpacing: CGFloat = 1
    private static let staleSpacing: CGFloat = 1.5
    private static let suffixSpacing: CGFloat = 0.5
    private static let microLabelRaise: CGFloat = 2

    private struct TextRun {
        let text: String
        let size: NSSize
        var width: CGFloat { ceil(size.width) }
    }

    private struct MetricRun {
        let label: TextRun?
        let value: TextRun
        let suffix: TextRun?
        let staleIndicator: TextRun?
        let riskImage: NSImage?
        let riskDot: Bool
        let width: CGFloat
    }

    static func render(
        groups: [MenuBarProviderGroup],
        trailingText: String? = nil,
        compact: Bool = false,
        density: MenuBarDensity
    ) -> NSImage {
        let slim = density != .standard
        let minimal = density == .minimal
        let iconSize: CGFloat = minimal ? 12 : slim ? 13 : 15
        let iconTextSpacing: CGFloat = minimal ? 1 : slim ? 2 : 3
        let separatorSpacing: CGFloat = slim ? 1 : 3
        let providerSpacing: CGFloat = minimal ? 4 : slim ? 5 : compact ? 6.5 : 10
        let pointSize = NSFont.menuBarFont(ofSize: 0).pointSize
        let font = NSFont.monospacedDigitSystemFont(ofSize: slim ? max(11, pointSize - 1) : pointSize, weight: .medium)
        let microFont = NSFont.systemFont(
            ofSize: max(8, floor(font.pointSize * 0.62)),
            weight: .semibold
        )
        let separator = textRun("·", font: microFont)

        let letterFont = NSFont.systemFont(ofSize: max(9, font.pointSize * 0.8), weight: .bold)

        let entries = groups.map { group -> (provider: ProviderID, runs: [MetricRun], sharedSuffix: TextRun?, letters: TextRun?, iconWidth: CGFloat, tag: TextRun?, width: CGFloat) in
            let allPercent = !group.items.isEmpty && group.items.allSatisfy { $0.suffix == "%" }
            let sharedSuffix: TextRun? = (!minimal && allPercent && group.items.count > 1) ? textRun("%", font: microFont) : nil
            let runs = group.items.map { item -> MetricRun in
                let label = (group.items.count > 1 ? item.label : nil).map { textRun($0, font: microFont) }
                let value = textRun(item.valueText, font: font)
                let itemSuffix: TextRun? = (sharedSuffix == nil && !(minimal && item.suffix == "%")) ? item.suffix.map { textRun($0, font: font) } : nil
                let stale = item.isStale ? textRun("⚠︎", font: microFont) : nil
                let dot = slim && item.isAtRisk && stale == nil
                let risk = (!slim && item.isAtRisk && stale == nil) ? riskHourglassImage(pointSize: max(9, font.pointSize * 0.72)) : nil
                let markerWidth: CGFloat = dot ? 4 : 0
                let w = markerWidth + (label?.width ?? 0)
                    + (label == nil ? 0 : labelValueSpacing)
                    + value.width
                    + (itemSuffix?.width ?? 0)
                    + (stale == nil ? 0 : staleSpacing + stale!.width)
                    + (risk == nil ? 0 : staleSpacing + ceil(risk!.size.width))
                return MetricRun(label: label, value: value, suffix: itemSuffix, staleIndicator: stale, riskImage: risk, riskDot: dot, width: w)
            }
            let sepW = (separator.width + separatorSpacing * 2) * CGFloat(max(runs.count - 1, 0))
            let valuesW = runs.map(\.width).reduce(0, +)
                + sepW
                + (sharedSuffix == nil ? 0 : suffixSpacing + sharedSuffix!.width)
            let tag = group.accountTag.map { textRun($0, font: microFont) }
            let letters = group.iconStyle == .letters ? textRun(group.provider.menuBarAbbreviation, font: letterFont) : nil
            let iconWidth = group.iconStyle == .logo ? iconSize : letters?.width ?? 0
            let parts = [iconWidth, tag?.width ?? 0, runs.isEmpty ? 0 : ceil(valuesW)].filter { $0 > 0 }
            let totalW = parts.reduce(0, +) + iconTextSpacing * CGFloat(max(0, parts.count - 1))
            return (group.provider, runs, sharedSuffix, letters, iconWidth, tag, totalW)
        }

        let trailingRun = trailingText.map { textRun($0, font: font) }
        var totalWidth = entries.map(\.width).reduce(0, +) + providerSpacing * CGFloat(max(entries.count - 1, 0))
        if let trailingRun {
            totalWidth += (entries.isEmpty ? 0 : providerSpacing) + trailingRun.width
        }
        let height = max(
            iconSize + 1,
            ceil(font.ascender - font.descender + font.leading),
            ceil(microFont.ascender - microFont.descender + microFont.leading + microLabelRaise)
        )

        let valueAttrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.black]
        let microAttrs: [NSAttributedString.Key: Any] = [.font: microFont, .foregroundColor: NSColor.black]

        let image = NSImage(size: NSSize(width: max(18, ceil(totalWidth) + 2), height: ceil(height)), flipped: false) { dest in
            var x = dest.minX + 1
            let midY = dest.midY

            for (gIdx, entry) in entries.enumerated() {
                if let letters = entry.letters {
                    (letters.text as NSString).draw(at: NSPoint(x: x, y: midY - letters.size.height / 2), withAttributes: [.font: letterFont, .foregroundColor: NSColor.black])
                } else if entry.iconWidth > 0 {
                    ProviderIconLoader.templateImage(for: entry.provider, size: iconSize).draw(
                        in: NSRect(x: x, y: midY - iconSize / 2, width: iconSize, height: iconSize),
                        from: .zero,
                        operation: .sourceOver,
                        fraction: 1
                    )
                }
                x += entry.iconWidth
                if let tag = entry.tag {
                    if entry.iconWidth > 0 { x += iconTextSpacing }
                    (tag.text as NSString).draw(at: NSPoint(x: x, y: midY - tag.size.height / 2), withAttributes: microAttrs)
                    x += tag.width
                }

                if !entry.runs.isEmpty, entry.iconWidth > 0 || entry.tag != nil {
                    x += iconTextSpacing
                }
                for (mIdx, run) in entry.runs.enumerated() {
                    if mIdx > 0 {
                        x += separatorSpacing
                        (separator.text as NSString).draw(
                            at: NSPoint(x: x, y: midY - separator.size.height / 2),
                            withAttributes: microAttrs
                        )
                        x += separator.width + separatorSpacing
                    }
                    if let label = run.label {
                        (label.text as NSString).draw(
                            at: NSPoint(x: x, y: midY - label.size.height / 2 + microLabelRaise),
                            withAttributes: microAttrs
                        )
                        x += label.width + labelValueSpacing
                    }
                    (run.value.text as NSString).draw(
                        at: NSPoint(x: x, y: midY - run.value.size.height / 2),
                        withAttributes: valueAttrs
                    )
                    x += run.value.width

                    if let suffix = run.suffix {
                        (suffix.text as NSString).draw(
                            at: NSPoint(x: x, y: midY - suffix.size.height / 2),
                            withAttributes: valueAttrs
                        )
                        x += suffix.width
                    }

                    if mIdx == entry.runs.count - 1, let shared = entry.sharedSuffix {
                        x += suffixSpacing
                        (shared.text as NSString).draw(
                            at: NSPoint(x: x, y: midY - shared.size.height / 2),
                            withAttributes: microAttrs
                        )
                        x += shared.width
                    }

                    if let stale = run.staleIndicator {
                        x += staleSpacing
                        (stale.text as NSString).draw(
                            at: NSPoint(x: x, y: midY - stale.size.height / 2),
                            withAttributes: microAttrs
                        )
                        x += stale.width
                    }
                    if run.riskDot {
                        NSColor.black.setFill()
                        NSBezierPath(ovalIn: NSRect(x: x + 1, y: midY + 2, width: 3, height: 3)).fill()
                        x += 4
                    }
                    if let risk = run.riskImage {
                        x += staleSpacing
                        risk.draw(
                            in: NSRect(x: x, y: midY - risk.size.height / 2, width: risk.size.width, height: risk.size.height),
                            from: .zero,
                            operation: .sourceOver,
                            fraction: 1
                        )
                        x += ceil(risk.size.width)
                    }
                }
                if gIdx < entries.count - 1 {
                    x += providerSpacing
                }
            }

            if let trailingRun {
                if !entries.isEmpty {
                    x += providerSpacing
                }
                (trailingRun.text as NSString).draw(
                    at: NSPoint(x: x, y: midY - trailingRun.size.height / 2),
                    withAttributes: valueAttrs
                )
            }
            return true
        }
        image.isTemplate = true
        return image
    }

    private static func textRun(_ text: String, font: NSFont) -> TextRun {
        TextRun(text: text, size: (text as NSString).size(withAttributes: [.font: font]))
    }

    private static func riskHourglassImage(pointSize: CGFloat) -> NSImage? {
        NSImage(systemSymbolName: "hourglass", accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: pointSize, weight: .semibold))
    }
}

@MainActor
final class MenuBarController: NSObject, NSPopoverDelegate {
    private static let panelWidth: CGFloat = 392
    private static let panelScreenMargin: CGFloat = 32
    private static let panelMinHeight: CGFloat = 220
    private static let panelMaxHeight: CGFloat = 820

    private let appState: PulseAppState
    private let openDashboard: @MainActor (DashboardPage?, ProviderID?) -> Void
    private let openSettings: @MainActor () -> Void
    private let quitApp: @MainActor () -> Void

    private var statusItem: NSStatusItem?
    private var popover: NSPopover?
    private var popoverUI: PopoverUIState?
    private var fitTask: Task<Void, Never>?
    private var isStarted = false

    init(
        appState: PulseAppState,
        openDashboard: @escaping @MainActor (DashboardPage?, ProviderID?) -> Void,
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
            button.imagePosition = .imageOnly
        }
        trackState()
    }

    func stop() {
        isStarted = false
        releasePopover()
        if let statusItem {
            NSStatusBar.system.removeStatusItem(statusItem)
            self.statusItem = nil
        }
    }

    @objc
    private func handleStatusButtonClick(_ sender: NSStatusBarButton) {
        if NSApp.currentEvent?.type == .leftMouseUp && NSApp.currentEvent?.modifierFlags.contains(.option) == true {
            menuRefresh()
            return
        }
        if let event = NSApp.currentEvent, event.type == .rightMouseUp {
            releasePopover()
            showContextMenu(from: sender)
            return
        }
        if popover?.isShown == true {
            popover?.performClose(sender)
        } else {
            showPopover()
        }
    }

    private func showContextMenu(from button: NSStatusBarButton) {
        let menu = NSMenu()
        let overviewItem = NSMenuItem(title: L("打开总览"), action: #selector(menuOpenOverview), keyEquivalent: "0")
        overviewItem.target = self
        menu.addItem(overviewItem)

        let quotasItem = NSMenuItem(title: L("实时配额"), action: #selector(menuOpenQuotas), keyEquivalent: "")
        quotasItem.target = self
        menu.addItem(quotasItem)

        let sessionsItem = NSMenuItem(title: L("会话与项目"), action: #selector(menuOpenSessions), keyEquivalent: "")
        sessionsItem.target = self
        menu.addItem(sessionsItem)

        if appState.preferences.trackedProviders.contains(.codex), !appState.codexDirectory.accounts.isEmpty {
            let select = NSMenuItem(title: L("菜单栏 Codex 账号"), action: nil, keyEquivalent: "")
            let choices = NSMenu()
            func choice(_ title: String, id: String?, checked: Bool) {
                let item = NSMenuItem(title: title, action: #selector(menuSelectCodex(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = id
                item.state = checked ? .on : .off
                choices.addItem(item)
            }
            choice(L("自动跟随"), id: nil, checked: appState.codexFollowsDesktop)
            choices.addItem(.separator())
            for account in appState.codexDirectory.accounts {
                choice(appState.codexName(account) + (account.id == appState.activeCodexID ? " · " + L("当前") : ""),
                       id: account.id, checked: appState.preferences.codexMenuPin == account.id)
            }
            select.submenu = choices
            menu.addItem(select)
        }
        menu.addItem(.separator())

        let currentMode = appState.preferences.valueMode == .remaining ? L("剩余") : L("已用")
        let toggleModeItem = NSMenuItem(title: L("切换显示口径（当前：\(currentMode)）"), action: #selector(menuToggleValueMode), keyEquivalent: "")
        toggleModeItem.target = self
        menu.addItem(toggleModeItem)

        let refreshItem = NSMenuItem(title: L("立即刷新（⌥ 点击图标）"), action: #selector(menuRefresh), keyEquivalent: "r")
        refreshItem.target = self
        menu.addItem(refreshItem)

        let updateTitle: String
        if let avail = appState.updater.availableVersion {
            updateTitle = L("发现新版本 v\(avail)…")
        } else {
            updateTitle = L("检查更新…")
        }
        let updateItem = NSMenuItem(title: updateTitle, action: #selector(menuCheckForUpdates), keyEquivalent: "")
        updateItem.target = self
        updateItem.isEnabled = appState.updater.isAvailableInCurrentBundle
        menu.addItem(updateItem)

        let settingsItem = NSMenuItem(title: L("设置…"), action: #selector(menuOpenSettings), keyEquivalent: ",")
        settingsItem.target = self
        menu.addItem(settingsItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: L("退出 Pulse"), action: #selector(menuQuit), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        statusItem?.menu = menu
        button.performClick(nil)
        statusItem?.menu = nil
    }

    @objc private func menuSelectCodex(_ sender: NSMenuItem) {
        appState.selectCodexAccount(sender.representedObject as? String)
    }
    @objc private func menuRefresh() {
        Task { await appState.refreshAll(force: true) }
    }
    @objc private func menuOpenOverview() {
        popover?.performClose(nil)
        openDashboard(.overview, nil)
    }
    @objc private func menuOpenQuotas() {
        popover?.performClose(nil)
        openDashboard(.quotas, nil)
    }
    @objc private func menuOpenSessions() {
        popover?.performClose(nil)
        openDashboard(.sessions, nil)
    }
    @objc private func menuToggleValueMode() {
        appState.preferences.valueMode = (appState.preferences.valueMode == .remaining) ? .used : .remaining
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
        guard let button = statusItem?.button, let screen = button.window?.screen ?? NSScreen.main else { return }
        guard popover == nil else { return }

        let pop = NSPopover()
        pop.behavior = .transient
        pop.animates = true
        pop.delegate = self

        let ui = PopoverUIState()
        popoverUI = ui
        let heightLimit = min(Self.panelMaxHeight, max(160, screen.visibleFrame.height - Self.panelScreenMargin))
        let view = PopoverView(
            appState: appState, ui: ui, maxHeight: heightLimit,
            openDashboard: { [weak self] page, provider in
                self?.releasePopover()
                self?.openDashboard(page, provider)
            },
            openSettings: { [weak self] in
                self?.releasePopover()
                self?.openSettings()
            },
            contentHeightChanged: { [weak self] in self?.scheduleFit(heightLimit: heightLimit) }
        )
        let host = NSHostingController(rootView: view.localized(appState))
        host.sizingOptions = []
        pop.contentViewController = host
        pop.contentSize = panelSize(heightLimit: heightLimit)
        popover = pop
        button.highlight(true)
        pop.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        NSApp.activate(ignoringOtherApps: true)
        pop.contentViewController?.view.window?.makeKeyAndOrderFront(nil)
    }

    /// Measures both collapsed tabs and takes the taller one, so switching tabs does not jump the popover height.
    private func panelSize(heightLimit: CGFloat) -> NSSize {
        let proposal = NSSize(width: Self.panelWidth, height: heightLimit)
        var height = min(heightLimit, Self.panelMinHeight)
        for today in [false, true] {
            let sample = PopoverView(
                appState: appState, ui: PopoverUIState(), maxHeight: heightLimit,
                openDashboard: { _, _ in }, openSettings: {}, measuringToday: today
            )
            let measured = NSHostingController(rootView: sample.localized(appState)).sizeThatFits(in: proposal)
            height = min(heightLimit, max(height, measured.height))
            if height >= heightLimit { break }
        }
        return NSSize(width: Self.panelWidth, height: ceil(height))
    }

    /// A refresh can add or remove lines while the panel is open. Follow it, or the panel keeps empty space below the cards.
    /// Measuring takes a few frames, so it waits until the change is on screen and covers several changes at once.
    private func scheduleFit(heightLimit: CGFloat) {
        fitTask?.cancel()
        fitTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled, let self, let popover, popover.isShown else { return }
            let size = panelSize(heightLimit: heightLimit)
            if popover.contentSize != size { popover.contentSize = size }
        }
    }

    func popoverDidShow(_ notification: Notification) {
        NSApp.activate(ignoringOtherApps: true)
        popover?.contentViewController?.view.window?.makeKey()
    }

    func popoverDidClose(_ notification: Notification) {
        popover?.contentViewController = nil
        popover = nil
        popoverUI = nil
        statusItem?.button?.highlight(false)
    }

    private func releasePopover() {
        guard let pop = popover else { return }
        popover = nil
        statusItem?.button?.highlight(false)
        pop.delegate = nil
        pop.performClose(nil)
        pop.contentViewController = nil
        popoverUI = nil
    }

    private func trackState() {
        guard isStarted else { return }
        withObservationTracking {
            guard let button = statusItem?.button else { return }
            _ = appState.preferences.language
            let presentation = MenuBarPresentation(appState: appState)
            button.title = ""
            button.imagePosition = .imageOnly
            button.image = presentation.image()
            let summary = presentation.accessibilitySummary()
            button.toolTip = summary
            button.setAccessibilityLabel(summary)
        } onChange: { [weak self] in
            Task { @MainActor in self?.trackState() }
        }
    }
}

@MainActor
struct MenuBarPresentation {
    let appState: PulseAppState

    func image() -> NSImage? {
        let prefs = appState.preferences
        if prefs.displayStyle == .iconOnly { return templatePulseSymbol() }
        let orderedVisible = prefs.providerOrder.filter {
            prefs.trackedProviders.contains($0) && prefs.menuBarVisibleProviders.contains($0)
        }
        let targetProviders: [ProviderID] = prefs.displayStyle == .singlePrimary
            ? Array(orderedVisible.prefix(1))
            : orderedVisible

        let now = Date()
        var groups: [MenuBarProviderGroup] = []
        for pid in targetProviders {
            let accounts = pid == .codex ? appState.menuBarCodexAccounts : []
            if accounts.isEmpty {
                groups.append(group(pid, state: appState.quotaStates[pid], tag: pid == .codex && prefs.showMenuBarAccount ? appState.codexStatusTag : nil, now: now))
            } else {
                for (index, account) in accounts.enumerated() {
                    // Usage is not recorded per account, so today's tokens appear once.
                    groups.append(group(pid, state: appState.codexStates[account.id], tag: accounts.count > 1 || prefs.showMenuBarAccount ? appState.codexTag(account) : nil,
                                        now: now, showsToday: index == 0))
                }
            }
        }
        groups.removeAll { $0.iconStyle == .none && $0.items.isEmpty }

        let trailing: String?
        if prefs.displayStyle == .withTodayStats {
            let tok = PulseDateHelpers.formatCompactTokens(appState.todaySummary.totalTokens, unitStyle: prefs.tokenUnitStyle)
            let est = appState.todaySummary.estimateText(currency: prefs.currency, rate: appState.exchangeRates[prefs.currency])
            trailing = switch prefs.menuBarTodayStats {
            case .tokensAndCost: "\(tok) \(est)"
            case .tokens: tok
            case .cost: est
            }
        } else {
            trailing = nil
        }

        if groups.isEmpty && trailing == nil { return templatePulseSymbol() }
        return MenuBarStatusImageRenderer.render(groups: groups, trailingText: trailing,
            compact: prefs.compactMenuBar, density: prefs.menuBarDensity)
    }

    private func group(_ pid: ProviderID, state: ProviderQuotaState?, tag: String?, now: Date, showsToday: Bool = true) -> MenuBarProviderGroup {
        let prefs = appState.preferences
        let isStale = state?.requiresConfirmation(at: now) ?? true
        let selected = prefs.menuBarMetricSelections[pid] ?? MenuBarMetricID.defaults(for: pid)
        var items: [MenuBarMetricItem] = []

        for metric in selected where showsToday || metric != .todayTokens {
            if let built = buildMetricItem(provider: pid, metric: metric, state: state, isStale: isStale, now: now) {
                items.append(built)
            }
        }
        if items.isEmpty && selected.isEmpty {
            // Only fall back to a valid quota percentage; otherwise keep the status bar clean with logo only.
            if let w = appState.primaryWindow(for: pid),
               let pct = (prefs.valueMode == .remaining ? w.remainingPercent : w.usedPercent) {
                items.append(MenuBarMetricItem(
                    label: nil,
                    valueText: "\(PulseDateHelpers.percentNumber(pct))",
                    suffix: "%",
                    isStale: isStale,
                    isAtRisk: !isStale && appState.forecast(w, now: now) != nil
                ))
            }
        }
        if items.isEmpty && !selected.isEmpty {
            items.append(MenuBarMetricItem(label: nil, valueText: "—", suffix: nil, isStale: false, isAtRisk: false))
        }
        return MenuBarProviderGroup(provider: pid, items: items, accountTag: tag, iconStyle: prefs.menuBarIconStyle)
    }

    private func buildMetricItem(
        provider: ProviderID,
        metric: MenuBarMetricID,
        state: ProviderQuotaState?,
        isStale: Bool,
        now: Date
    ) -> MenuBarMetricItem? {
        let prefs = appState.preferences
        let nonEmpty = state?.displayWindows ?? []

        switch metric {
        case .todayTokens:
            let tokens = appState.todaySummary.byProvider[provider]?.totalTokens ?? 0
            guard tokens > 0 || appState.hasValidData(for: provider) else { return nil }
            return MenuBarMetricItem(
                label: metric.compactLabel,
                valueText: PulseDateHelpers.formatCompactTokens(tokens, unitStyle: prefs.tokenUnitStyle),
                suffix: nil,
                isStale: false,
                isAtRisk: false
            )
        case .credits:
            guard let w = nonEmpty.first(where: { $0.creditsUSD != nil || $0.creditsRemaining != nil }) else { return nil }
            let text = w.creditsUSD.map { PulseDateHelpers.formatCurrency($0, currency: prefs.currency, rateFromUSD: appState.exchangeRates[prefs.currency]) }
                ?? String(format: "%.0f", w.creditsRemaining ?? 0)
            return MenuBarMetricItem(label: metric.compactLabel, valueText: text, suffix: nil, isStale: isStale, isAtRisk: false)
        case .balance:
            guard let w = nonEmpty.first(where: { $0.windowId == "balance" && $0.creditsRemaining != nil }) else { return nil }
            let cur = w.billingCurrency == "CNY" ? "¥" : "$"
            return MenuBarMetricItem(label: nil, valueText: String(format: "%@%.2f", cur, w.creditsRemaining ?? 0), suffix: nil, isStale: isStale, isAtRisk: false)
        case .extraUsage:
            guard let w = nonEmpty.first(where: { $0.billingUsed != nil }) else { return nil }
            let shown = (prefs.valueMode == .remaining && w.billingLimit != nil) ? max(0, (w.billingLimit ?? 0) - (w.billingUsed ?? 0)) : (w.billingUsed ?? 0)
            return MenuBarMetricItem(label: metric.compactLabel, valueText: String(format: "$%.2f", shown), suffix: nil, isStale: isStale, isAtRisk: false)
        case .resets:
            guard let w = state?.resetCardWindow,
                  w.sourceKind != "codex_wham_api" || prefs.codexOnlineOptIn else { return nil }
            let count = w.activeResets(at: now).availableCount
            return MenuBarMetricItem(label: nil, valueText: "↻\(count)", suffix: nil, isStale: isStale, isAtRisk: false)
        default:
            guard let w = nonEmpty.first(where: { $0.metricID == metric }),
                  let pct = (prefs.valueMode == .remaining ? w.remainingPercent : w.usedPercent) else { return nil }
            return MenuBarMetricItem(
                label: metric.compactLabel,
                valueText: "\(PulseDateHelpers.percentNumber(pct))",
                suffix: "%",
                isStale: isStale,
                isAtRisk: !isStale && appState.forecast(w, now: now) != nil
            )
        }
    }

    func accessibilitySummary() -> String {
        let now = Date()
        func timing(_ w: QuotaWindowSnapshot) -> String {
            w.resetsAt.map { " · " + L("重置 \(PulseDateHelpers.formatLocalClock($0, now: now))") } ?? ""
        }
        let modeText = appState.preferences.valueMode == .remaining ? L("剩余") : L("已用")
        var chunks: [String] = ["Pulse"]
        for pid in appState.preferences.providerOrder where appState.preferences.trackedProviders.contains(pid) && appState.preferences.menuBarVisibleProviders.contains(pid) {
            let chosen = pid == .codex ? appState.menuBarCodexAccounts : []
            let codex: [(CodexAccount, ProviderQuotaState)] = pid != .codex ? [] : chosen.isEmpty
                ? [(appState.menuCodexAccount, appState.quotaStates[pid])].compactMap { account, state in account.flatMap { a in state.map { (a, $0) } } }
                : chosen.compactMap { account in appState.codexStates[account.id].map { (account, $0) } }
            if !codex.isEmpty {
                for (account, state) in codex {
                    var details = ["Codex · " + appState.codexName(account) + (!chosen.isEmpty ? "" : appState.codexFollowsDesktop ? L("（跟随）") : L("（固定）"))]
                    for w in state.displayWindows where w.poolId == "codex" || appState.preferences.menuBarMetricSelections[pid]?.contains(w.metricID) == true {
                        guard let value = appState.preferences.valueMode == .remaining ? w.remainingPercent : w.usedPercent else { continue }
                        details.append("\(w.metricID.localizedTitle) \(modeText) \(quotaPercentage(value))" + timing(w))
                    }
                    if let count = state.resetCardWindow?.activeResets(at: Date()).availableCount {
                        details.append(L("重置卡 \(count) 张"))
                    }
                    if state.requiresConfirmation(at: Date()) { details.append(L("待确认")) }
                    if let outlook = appState.outlook(state, now: now) { details.append(outlook.text) }
                    chunks.append(details.joined(separator: " · "))
                }
            } else if pid == .antigravity, let state = appState.quotaStates[pid], !state.windows.isEmpty {
                let selected = appState.preferences.menuBarMetricSelections[pid] ?? MenuBarMetricID.defaults(for: pid)
                for w in state.displayWindows where w.poolId == appState.preferences.antigravityPinnedPoolId || selected.contains(w.metricID) {
                    guard let value = appState.preferences.valueMode == .remaining ? w.remainingPercent : w.usedPercent else { continue }
                    let stale = state.hasRefreshIssue || (w.resetsAt.map { $0 <= Date() } ?? false)
                    let amount = stale ? L("缓存待确认") : "\(modeText) \(PulseDateHelpers.percentNumber(value))%"
                    chunks.append("\(pid.displayName) · \(w.poolText) \(w.windowText) \(amount)" + timing(w))
                }
                if let outlook = appState.outlook(state, now: now) { chunks.append("\(pid.displayName) · " + outlook.text) }
            } else if let w = appState.primaryWindow(for: pid),
               let pct = (appState.preferences.valueMode == .remaining ? w.remainingPercent : w.usedPercent) {
                let stale = appState.quotaStates[pid]?.requiresConfirmation(at: now) == true
                chunks.append("\(pid.displayName) \(modeText) \(quotaPercentage(pct))" + (stale ? L("（缓存，待确认）") : "") + timing(w)
                    + (appState.quotaStates[pid].flatMap { appState.outlook($0, now: now) }.map { " · " + $0.text } ?? ""))
            } else if let tok = appState.todaySummary.byProvider[pid]?.totalTokens, tok > 0 {
                chunks.append(L("\(pid.displayName) 今日 \(PulseDateHelpers.formatCompactTokens(tok, unitStyle: appState.preferences.tokenUnitStyle))"))
            } else {
                chunks.append(L("\(pid.displayName) 暂无数据"))
            }
        }
        chunks.append(L("今日合计 \(PulseDateHelpers.formatCompactTokens(appState.todaySummary.totalTokens, unitStyle: appState.preferences.tokenUnitStyle)) Tokens"))
        return chunks.joined(separator: "\n")
    }

    private func templatePulseSymbol() -> NSImage? {
        guard let img = NSImage(systemSymbolName: appState.preferences.menuBarSymbol.rawValue, accessibilityDescription: "Pulse")?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 13.5, weight: .medium)) else {
            return nil
        }
        img.isTemplate = true
        return img
    }
}
