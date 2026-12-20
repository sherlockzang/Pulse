import AppKit
import Charts
import PulseCore
import PulseMacServices
import SwiftUI
import UniformTypeIdentifiers

enum DashboardPage: String, CaseIterable, Identifiable {
    case overview = "总览"
    case quotas = "实时配额"
    case sessions = "会话与项目"
    case activity = "时段与热力图"
    case costs = "成本与订阅"
    case insights = "洞察与诊断"

    var id: String { rawValue }

    var symbolName: String {
        switch self {
        case .overview: "square.grid.2x2"
        case .quotas: "gauge.with.dots.needle.67percent"
        case .sessions: "bubble.left.and.text.bubble.right"
        case .activity: "calendar"
        case .costs: "dollarsign.circle"
        case .insights: "waveform.path.ecg"
        }
    }

    var shortTitle: String { rawValue }
}

enum HeroGroupMode: String, CaseIterable, Identifiable {
    case byTool = "按工具"
    case byCompany = "按公司"

    var id: String { rawValue }
}

enum AnalysisGroupMode: String, CaseIterable, Identifiable {
    case company = "按公司"
    case tool = "按工具"
    case model = "按模型"

    var id: String { rawValue }
}

enum LowerDetailTab: String, CaseIterable, Identifiable {
    case daily = "每日细目"
    case models = "模型明细"
    case projects = "项目用量"
    case comparison = "对比分析"

    var id: String { rawValue }
}

enum InsightsSubTab: String, CaseIterable, Identifiable {
    case insights = "深度洞察"
    case storage = "本地存储"
    case diagnostics = "数据与诊断"

    var id: String { rawValue }
}

enum SessionSortMode: String, CaseIterable, Identifiable {
    case recent = "最近活跃"
    case tokens = "最多 Token"
    case cost = "最高成本"

    var id: String { rawValue }
}

enum DailySortColumn: String, CaseIterable {
    case date
    case total
    case input
    case output
    case cache
    case reasoning
    case events
}

@MainActor
@Observable
final class DashboardUIState {
    var activePage: DashboardPage = .overview
    var sidebarHidden = UserDefaults.standard.bool(forKey: "dashboard.sidebarHidden") {
        didSet { UserDefaults.standard.set(sidebarHidden, forKey: "dashboard.sidebarHidden") }
    }
    var showResetDetails = false
    var codexExpandedResets: Set<String> = []
    var requestModelList = false
    var dailyPage = 0
    var modelPage = 0
    var projectPage = 0
    var effortPage = 0
    var habitPage = 0
    func resetPagination() {
        dailyPage = 0
        modelPage = 0
        projectPage = 0
        effortPage = 0
        habitPage = 0
    }
    func toggleSidebar() { sidebarHidden.toggle() }
    var heroGroupMode: HeroGroupMode = .byTool
    var expandedCardKey: String? = nil
    var expandedOverviewModelKeys: Set<String> = []
    var showAllDrawerModels = false
    var showCostAnalysisSheet = false
    var costSheetGroupMode: HeroGroupMode = .byCompany
    var expandedCostModelKeys: Set<String> = []

    var lowerTab: LowerDetailTab = .daily
    var dailySortColumn: DailySortColumn = .date
    var dailySortAscending = false

    var insightsSubTab: InsightsSubTab = .insights

    var analysisGroupMode: AnalysisGroupMode = .company
    var analysisShowCache = true
    var analysisSortColumn: String = "tokens"
    var analysisSortAsc = false

    func openSessions() {
        sessionSearchQuery = ""
        sessionModel = nil
        sessionCompanyFilter = nil
        selectedSessionId = nil
        activePage = .sessions
    }
    var sessionModel: String?
    var projectLimit = 0
    var projectSort = "Token"
    let trendDetail = TrendDetailState()
    let dayDetail = DayDetailState()
    var showTrend = false
    var showDay = false
    var sessionSearchQuery: String = ""
    var sessionSortMode: SessionSortMode = .recent
    var sessionCompanyFilter: ModelCompany? = nil
    var selectedSessionId: String? = nil
    var inspectingSession: SessionSummary? = nil

    var hoveredRowID: String? = nil
    var trendHover: Int?
    var hourHover: Int?
    var hoveredHourlyLabel: String? = nil
    var hoveredCircadianHour: String? = nil
    var hoveredWeekdayLabel: String? = nil

    var showCustomRangePopover = false
    var draftStart = Date()
    var draftEnd = Date()
    var showInactiveDiagnostics = false
    var showGroupEditor = false
    var editingGroup: ProjectGroup?
    var groupEditorState = GroupEditorState(existing: nil)
    var inspectingProject: ProjectSummary?
    var subscriptionRows: [ProviderID: SubscriptionRowState] = [:]
    var showClearConfirm = false
    var statusBanner: String?
    var searchDebounceTask: Task<Void, Never>?

    var selectedHeatmapDay: DailyHeatmapCell?
    var inspectDate: Date = Date()
    var hourlyEventsReport: AnalyticsReport?
    var storageBanner: String?

    func subscriptionRow(for provider: ProviderID, existing: SubscriptionConfig?) -> SubscriptionRowState {
        if let cached = subscriptionRows[provider] {
            return cached
        }
        let created = SubscriptionRowState(existing: existing)
        subscriptionRows[provider] = created
        return created
    }
}

/// Both columns use the same proposal before the background is painted.
/// Measure the taller of the two cards at its actual column width.
private struct EqualCardPair: Layout {
    private let gap: CGFloat = 14
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = max(0, proposal.width ?? 860)
        let column = max(0, (width - gap) / 2)
        let height = subviews.map { $0.sizeThatFits(.init(width: column, height: nil)).height }.max() ?? 0
        return CGSize(width: width, height: height.rounded(.up))
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let column = max(0, (bounds.width - gap) / 2)
        for (index, view) in subviews.enumerated() {
            view.place(at: CGPoint(x: bounds.minX + CGFloat(index) * (column + gap), y: bounds.minY),
                       anchor: .topLeading, proposal: .init(width: column, height: bounds.height))
        }
    }
}

struct DashboardView: View {
    @Bindable var appState: PulseAppState
    @Bindable var ui: DashboardUIState
    var openSettings: () -> Void = {}
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(spacing: 0) {
            if !ui.sidebarHidden {
                sidebarContent
                    .frame(width: 202)
                    .background(colorScheme == .dark ? Color.white.opacity(0.032) : Color.black.opacity(0.026))
                Divider().opacity(0.6)
            }
            VStack(spacing: 0) {
                dashboardControls
                PulseHairline()
                pageContent
                    .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }
        .scrollEdgeEffectHidden()
        .frame(minWidth: 1020, minHeight: 660)
        .background(PulseTheme.canvasBackground(for: colorScheme))
        .ignoresSafeArea(.container, edges: .top)
        .onChange(of: appState.selectedRangePreset) { _, _ in
            ui.resetPagination()
            appState.rangeHeatmap = true
        }
        .onChange(of: appState.activeReport.endDate) { _, _ in
            if appState.rangeHeatmap && appState.dayRange(ui.inspectDate) == nil {
                ui.inspectDate = appState.heatmapAnchor
            }
        }
        .onChange(of: appState.customStartDate) { _, _ in ui.resetPagination(); appState.rangeHeatmap = true }
        .onChange(of: appState.customEndDate) { _, _ in ui.resetPagination(); appState.rangeHeatmap = true }
        .onChange(of: appState.selectedProviderFilter) { _, _ in ui.resetPagination() }
        .onChange(of: appState.projectSearchQuery) { _, _ in ui.resetPagination() }
        .onChange(of: appState.selectedCompany) { _, company in
            if company != nil { ui.sessionCompanyFilter = nil }
            else if ui.expandedCardKey?.hasPrefix("company:") == true { ui.expandedCardKey = nil }
            ui.resetPagination()
        }
        .onChange(of: appState.selectedProject?.id) { _, _ in ui.resetPagination() }
        .sheet(isPresented: $ui.showTrend) {
            TrendInspector(appState: appState, ui: ui, state: ui.trendDetail)
                .onDisappear { ui.trendDetail.series = nil }
        }
        .sheet(isPresented: $ui.showDay) {
            DayInspector(appState: appState, ui: ui, state: ui.dayDetail)
                .onDisappear { ui.dayDetail.report = nil; ui.dayDetail.loading = true }
        }
        .onChange(of: appState.visibleDays) { _, cells in
            if let selected = ui.selectedHeatmapDay {
                ui.selectedHeatmapDay = cells.first { $0.day == selected.day }
            }
        }
        .onChange(of: ui.activePage) { _, _ in
            ui.hoveredRowID = nil
        }
        .task(id: ui.activePage) {
            do { try await Task.sleep(for: .milliseconds(600)) } catch { return }
            PulseMemoryReclaimer.releaseUnusedMemory()
        }
        .sheet(isPresented: $ui.showCostAnalysisSheet) {
            CostAnalysisSheet(appState: appState, ui: ui)
        }
        .sheet(item: $ui.inspectingSession) { sess in
            SessionDetailSheet(
                session: sess,
                currency: appState.preferences.currency,
                exchangeRate: appState.exchangeRates[appState.preferences.currency],
                unitStyle: appState.preferences.tokenUnitStyle
            )
        }
        .sheet(isPresented: $ui.showGroupEditor) {
            ProjectGroupEditorSheet(
                existing: ui.editingGroup,
                availablePaths: discoveredProjectPaths,
                editor: ui.groupEditorState
            ) { group in
                Task { await appState.saveProjectGroup(group) }
            }
        }
        .sheet(item: $ui.inspectingProject) { proj in
            ProjectDetailSheet(
                project: proj,
                inspectSessions: {
                    ui.inspectingProject = nil
                    ui.openSessions()
                    appState.selectedProject = proj.choice
                    Task { await appState.reloadReports(refreshData: false) }
                },
                periodTotalTokens: appState.activeReport.cost.totalTokens,
                currency: appState.preferences.currency,
                exchangeRate: appState.exchangeRates[appState.preferences.currency],
                unitStyle: appState.preferences.tokenUnitStyle
            )
        }
        .confirmationDialog("确认清除全部 Pulse 历史统计与缓存？", isPresented: $ui.showClearConfirm, titleVisibility: .visible) {
            Button("清除 Pulse 数据", role: .destructive) {
                Task {
                    await appState.clearAllPulseData()
                    ui.statusBanner = "已清除 Pulse 本地统计数据（原应用与原始日志未受影响）。"
                }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("此操作仅清除 Pulse 的 SQLite 记录与游标，不会修改或删除 Codex、Antigravity、DSH 或原有三款应用的任何文件。")
        }
    }

    @ViewBuilder private var drilldownBanner: some View {
        let parts = [appState.selectedCompany?.displayName ?? "", appState.selectedProject?.displayName ?? "", appState.projectSearchQuery, appState.selectedBucketId ?? ""].filter { !$0.isEmpty }
        if !parts.isEmpty {
            HStack {
                Label(parts.joined(separator: " · "), systemImage: "line.3.horizontal.decrease.circle").lineLimit(1)
                Spacer()
                Button("清除筛选") {
                    appState.clearDrilldown()
                    Task { await appState.reloadReports(refreshData: false) }
                }.buttonStyle(.link)
            }.font(.callout)
        }
    }

    private var pageContent: some View {
            Group {
                if ui.activePage == .sessions {
                    // Independent Master-Detail split viewport (no outer ScrollView!)
                    VStack(spacing: 12) {
                        if let banner = ui.statusBanner {
                            statusBannerView(banner)
                        }
                        if let selected = appState.selectedProviderFilter {
                            activeFilterBanner(selected)
                        }
                        drilldownBanner
                        sessionsSplitViewport
                    }
                    .padding(18)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                } else {
                    ScrollViewReader { proxy in
                        ScrollView(.vertical) {
                            LazyVStack(spacing: 16) {
                                if let banner = ui.statusBanner {
                                    statusBannerView(banner)
                                }
                                if ui.activePage != .quotas, let selected = appState.selectedProviderFilter {
                                    activeFilterBanner(selected)
                                }
                                if ui.activePage != .quotas { drilldownBanner }
                                switch ui.activePage {
                                case .overview:
                                    overviewPage
                                case .quotas:
                                    quotasPage
                                case .sessions:
                                    EmptyView()
                                case .activity:
                                    activityPage
                                case .costs:
                                    costsPage
                                case .insights:
                                    insightsPage
                                }
                            }
                            .padding(20)
                            .frame(maxWidth: .infinity, alignment: .topLeading)
                        }.scrollEdgeEffectHidden().id(ui.activePage)
                        .task(id: ui.requestModelList) {
                            guard ui.requestModelList, ui.activePage == .overview else { return }
                            await Task.yield()
                            guard !Task.isCancelled else { return }
                            proxy.scrollTo("pulse-models", anchor: .top)
                            ui.requestModelList = false
                        }
                    }
                }
            }
    }

    private var sidebarSwitch: some View {
        let title = ui.sidebarHidden ? "显示侧边栏" : "隐藏侧边栏"
        return Button {
            ui.toggleSidebar()
        } label: {
            Image(systemName: "sidebar.left").font(.system(size: 15, weight: .medium))
                .frame(width: 30, height: 30).contentShape(Rectangle())
        }
        .buttonStyle(.plain).foregroundStyle(.secondary)
        .accessibilityLabel(title).help(title + "（⌃⌘S）")
    }

    private var dashboardControls: some View {
        HStack(spacing: 10) {
            if ui.sidebarHidden {
                sidebarSwitch
                Menu {
                    ForEach(DashboardPage.allCases) { page in
                        Button { ui.activePage = page } label: {
                            Label(page.rawValue, systemImage: page.symbolName)
                        }
                    }
                } label: {
                    Text(ui.activePage.shortTitle).font(.body.weight(.semibold))
                }
                .menuStyle(.borderlessButton).fixedSize()
                .help("切换页面（⌘1 至 ⌘6）")
                Divider().frame(height: 17)
            }
            if ui.activePage == .quotas {
                Label("额度与重置时间", systemImage: "gauge.with.dots.needle.50percent")
                    .font(.body.weight(.semibold))
                Picker("显示", selection: Binding(get: { appState.preferences.valueMode }, set: { appState.preferences.valueMode = $0 })) {
                    Text("剩余").tag(UsageValueMode.remaining)
                    Text("已用").tag(UsageValueMode.used)
                }.labelsHidden().pickerStyle(.segmented).frame(width: 115)
            } else {
                toolbarDateControls
            }
            Spacer(minLength: 0)
            HStack(spacing: 6) {
                Button {
                    appState.preferences.currency = appState.preferences.currency == .USD ? .CNY : .USD
                } label: {
                    Text(appState.preferences.currency == .USD ? "$ USD" : "¥ CNY")
                        .font(.callout.weight(.semibold).monospacedDigit())
                        .frame(minWidth: 46, minHeight: 25)
                }.help("切换人民币和美元")
                Button {
                    Task { await appState.refreshAll(force: true) }
                } label: {
                    ZStack {
                        Image(systemName: "arrow.clockwise").opacity(appState.isRefreshing ? 0 : 1)
                        if appState.isRefreshing { ProgressView().controlSize(.mini) }
                    }.frame(width: 22, height: 25)
                }
                .keyboardShortcut("r", modifiers: .command)
                .disabled(appState.isRefreshing)
                .help("立即刷新 (⌘R)").accessibilityLabel("刷新")
                if ui.activePage != .quotas {
                    Menu {
                        Button("导出 JSON…") { exportFile(.json) }
                        Button("导出 CSV…") { exportFile(.csv) }
                    } label: {
                        Image(systemName: "square.and.arrow.up").frame(width: 22, height: 25)
                    }
                    .menuIndicator(.hidden).fixedSize()
                    .help("导出当前范围的使用记录").accessibilityLabel("导出")
                }
                Button(action: openSettings) {
                    Image(systemName: "gearshape").frame(width: 22, height: 25)
                }
                .keyboardShortcut(",", modifiers: .command)
                .help("打开设置 (⌘,)").accessibilityLabel("设置")
            }
            .buttonStyle(.bordered)
            .buttonBorderShape(.capsule)
            .controlSize(.regular)
            .fixedSize()
        }
        .padding(.horizontal, 20)
        .frame(height: 52)
        .padding(.top, 22)
    }

    private func statusBannerView(_ banner: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(PulseTheme.emerald)
            Text(banner).font(.caption)
            Spacer()
            Button {
                ui.statusBanner = nil
            } label: {
                Image(systemName: "xmark").font(.caption2)
            }
            .buttonStyle(.borderless)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .bentoCard(padding: 0, cornerRadius: 10)
    }

    private func activeFilterBanner(_ selected: ProviderID) -> some View {
        HStack(spacing: 8) {
            ProviderIconView(provider: selected, size: 13, colored: true)
            Text("当前仅显示 \(selected.displayName) 的用量数据")
                .font(.caption.weight(.medium))
            Spacer()
            Button {
                appState.selectedProviderFilter = nil
                appState.selectedBucketId = nil
                if ui.expandedCardKey?.hasPrefix("tool:") == true {
                    ui.expandedCardKey = nil
                }
                Task { await appState.reloadReports(refreshData: false) }
            } label: {
                HStack(spacing: 3) {
                    Text("清除筛选")
                    Image(systemName: "xmark.circle.fill")
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(Color.accentColor)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(Color.accentColor.opacity(0.1), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.accentColor.opacity(0.28), lineWidth: 0.75)
        )
    }

    // MARK: - Unified Liquid Glass Toolbar Date Controls

    private var toolbarDateControls: some View {
        HStack(spacing: 6) {
            rangeControlBar

            if canStepPeriod {
                HStack(spacing: 0) {
                    Button {
                        stepPeriod(direction: -1)
                    } label: {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 10.5, weight: .semibold))
                            .frame(width: 25, height: 26)
                            .contentShape(Rectangle())
                    }
                    .help("上一周期")

                    Button {
                        stepPeriod(direction: 1)
                    } label: {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 10.5, weight: .semibold))
                            .frame(width: 25, height: 26)
                            .contentShape(Rectangle())
                    }
                    .disabled(isPeriodAtLatest)
                    .help("下一周期")
                }
                .buttonStyle(.borderless)
            }
        }
        .padding(.horizontal, 5)
        .padding(.vertical, 3)
        .background(PulseTheme.insetSurface(for: colorScheme), in: Capsule())
        .lineLimit(1)
    }

    // MARK: - Sidebar Navigation

    private var sidebarContent: some View {
        let risk = activeQuotaRiskCount
        let primary = appState.primaryWindow(for: .codex)?.remainingPercent.map { PulseDateHelpers.percentNumber($0) + "%" }
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                if let icon = NSApp.applicationIconImage {
                    Image(nsImage: icon).resizable().frame(width: 23, height: 23)
                }
                Text("Pulse").font(.system(size: 17, weight: .semibold, design: .rounded))
                Spacer(minLength: 4)
                sidebarSwitch
            }
            .padding(.leading, 16).padding(.trailing, 11)
            .frame(height: 52).padding(.top, 22)
            PulseHairline()
            VStack(alignment: .leading, spacing: 3) {
                Text("监测").padding(.leading, 11).padding(.top, 16).padding(.bottom, 4)
                    .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                sidebarRow(.overview)
                sidebarRow(.quotas, badge: risk > 0 ? "\(risk)" : primary, warning: risk > 0)
                sidebarRow(.sessions)
                Text("分析").padding(.leading, 11).padding(.top, 17).padding(.bottom, 4)
                    .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                sidebarRow(.activity)
                sidebarRow(.costs)
                sidebarRow(.insights)
            }
            .padding(.horizontal, 10)
            Spacer(minLength: 10)
            if [.antigravity, .codex].contains(where: { appState.preferences.trackedProviders.contains($0) && appState.primaryWindow(for: $0) != nil }) {
                Button { ui.activePage = .quotas } label: {
                    VStack(alignment: .leading, spacing: 9) {
                        HStack {
                            Text("剩余额度").font(.caption.weight(.semibold))
                            Spacer()
                            Text("5 小时").frame(width: 40)
                            Text("本周").frame(width: 37)
                        }
                        .font(.caption2).foregroundStyle(.secondary)
                        ForEach([ProviderID.codex, .antigravity]) { pid in
                            if appState.preferences.trackedProviders.contains(pid), let st = appState.quotaStates[pid], !st.windows.isEmpty {
                                let pool = pid == .codex ? "codex" : appState.preferences.antigravityPinnedPoolId
                                HStack {
                                    ProviderIconView(provider: pid, size: 14, colored: true)
                                    Text(pid == .codex ? (appState.codexStatusTag.map { "Codex · " + $0 } ?? "Codex") : (pool == "3p" ? "Claude / GPT" : pool == "argon" ? "Argon" : "AG · Gemini")).font(.caption.weight(.medium)).lineLimit(1).minimumScaleFactor(0.75).help(pid.displayName)
                                    Spacer(minLength: 0)
                                    quotaNumber(st, pool, "session").frame(width: 40)
                                    quotaNumber(st, pool, "weekly").frame(width: 37)
                                }
                            }
                        }
                    }
                    .padding(10).background(PulseTheme.insetSurface(for: colorScheme), in: RoundedRectangle(cornerRadius: 11))
                }.buttonStyle(.plain).padding(10).help("查看各模型组的额度与重置时间")
            }
            PulseHairline()
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Circle().fill(appState.isRefreshing ? PulseTheme.warmAmber : PulseTheme.emerald).frame(width: 6, height: 6)
                    if appState.isRefreshing { Text("正在同步…") }
                    else if let updated = appState.lastUpdatedAt { Text("更新于 " + PulseDateHelpers.formatLocalClock(updated)) }
                    else { Text("等待刷新") }
                    Spacer()
                    Text("v\(appState.updater.currentVersion)").monospacedDigit()
                }
                Text("\(appState.lifetimeStats.activeDays) 个活跃日 · \(appState.providersWithData.count) 个工具")
            }.font(.caption2).foregroundStyle(.secondary)
             .lineLimit(1).padding(.horizontal, 16).padding(.vertical, 13)
        }
    }

    @ViewBuilder private func quotaNumber(_ state: ProviderQuotaState, _ pool: String, _ kind: String) -> some View {
        if let w = state.windows.first(where: { $0.poolId == pool && $0.windowId == kind }), let pct = w.remainingPercent {
            let stale = state.hasRefreshIssue || (w.resetsAt.map { $0 <= Date() } ?? false)
            Text(stale ? "待刷新" : quotaPercentage(pct))
                .font(.caption.monospacedDigit().weight(.semibold))
                .foregroundStyle(stale ? Color.secondary : UsagePalette.valueTint(usedPercent: 100 - pct))
                .help("重置 " + PulseDateHelpers.formatLocalClock(w.resetsAt))
        } else { Text("—").foregroundStyle(.secondary) }
    }

    private func sidebarRow(_ page: DashboardPage, badge: String? = nil, warning: Bool = false) -> some View {
        let selected = page == ui.activePage
        return Button {
            ui.activePage = page
        } label: {
            HStack(spacing: 9) {
                Image(systemName: page.symbolName).font(.system(size: 15, weight: .medium)).frame(width: 19)
                    .foregroundStyle(selected ? Color.white : Color.accentColor)
                Text(page.rawValue).font(.system(size: 13, weight: selected ? .semibold : .medium))
                Spacer(minLength: 3)
                if let badge {
                    Text(badge).font(.caption2.weight(.bold).monospacedDigit())
                        .foregroundStyle(warning || selected ? Color.white : Color.secondary)
                        .padding(.horizontal, 5).padding(.vertical, 1)
                        .background(warning ? Color.orange : Color.clear, in: Capsule())
                }
            }
            .foregroundStyle(selected ? Color.white : Color.primary)
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, minHeight: 34)
            .background(selected ? Color.accentColor : Color.clear, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .help(page.rawValue + "  ⌘" + String((DashboardPage.allCases.firstIndex(of: page) ?? 0) + 1))
    }

    private var activeQuotaRiskCount: Int {
        let now = Date()
        var count = 0
        for pid in appState.providersWithData {
            guard let state = appState.quotaStates[pid], !state.hasRefreshIssue else { continue }
            for w in state.displayWindows {
                if let rem = w.remainingPercent, (w.resetsAt ?? .distantFuture) > now, rem <= 20 || appState.forecast(w, now: now) != nil {
                    count += 1
                }
            }
        }
        return count
    }

    private var canStepPeriod: Bool {
        appState.selectedRangePreset != .all && appState.selectedRangePreset != .hours24
    }

    private var isPeriodAtLatest: Bool {
        appState.selectedRangePreset != .custom || appState.customEndDate >= PulseDateHelpers.dateRange(for: .today).end
    }

    private func stepPeriod(direction: Int) {
        let cal = Calendar.current
        let current = appState.reportRange
        let limit = PulseDateHelpers.dateRange(for: .today).end
        let fullDays = cal.startOfDay(for: current.start) == current.start && cal.startOfDay(for: current.end) == current.end
        let days = cal.dateComponents([.day], from: current.start, to: current.end).day ?? 1
        func shift(_ d: Date, _ n: Int) -> Date {
            if fullDays, let moved = cal.date(byAdding: .day, value: n * days, to: d) { return moved }
            return d.addingTimeInterval(Double(n) * current.end.timeIntervalSince(current.start))
        }
        let end = min(limit, shift(current.end, direction))
        appState.selectInterval(DateInterval(start: shift(end, -1), end: end))
    }

    // MARK: - Page 1: 总览 (Pixel-Aligned Apple-Grade Bento Canvas)

    private var overviewPage: some View {
        LazyVStack(spacing: 16) {
            EqualCardPair {
                heroSummaryCard
                lifetimeOverviewCard
            }
            distributionCardsSection
            EqualCardPair {
                overviewTrendCard
                compactHeatmapCard
            }
            lowerDetailCard.id("pulse-models")
        }
    }

    private var heroSummaryCard: some View {
        let baseReport = appState.unfilteredRangeReport.models.isEmpty ? appState.activeReport : appState.unfilteredRangeReport
        let toolShares = baseReport.providerShares
        let companyShares = baseReport.companyShares()
        let unit = appState.preferences.tokenUnitStyle
        let cur = appState.preferences.currency
        let rate = appState.exchangeRates[cur]
        let cost = appState.activeReport.cost
        let report = appState.activeReport

        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(appState.selectedProviderFilter.map { "Token 总量 · \($0.displayName)" } ?? "Token 总量")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .tracking(0.8)
                Spacer()
                Text(appState.selectedBucketId ?? formattedRangeSubtitle)
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            HStack(alignment: .firstTextBaseline, spacing: 14) {
                Text(report.eventCount == 0 ? "暂无记录" : PulseDateHelpers.formatCompactTokens(cost.totalTokens, unitStyle: unit))
                    .font(.system(size: report.eventCount == 0 ? 25 : unit == .full ? 31 : 46, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .contentTransition(.numericText())
                    .lineLimit(1)
                    .minimumScaleFactor(0.54)
                    .help(report.eventCount == 0 ? "当前范围没有可用的本地记录" : "\(cost.totalTokens.formatted()) Token")

                Button {
                    ui.costSheetGroupMode = ui.heroGroupMode
                    ui.showCostAnalysisSheet = true
                } label: {
                    HStack(spacing: 4) {
                        Text(cost.estimateLabel(currency: cur, rate: rate))
                            .font(.system(size: 19, weight: .semibold, design: .rounded).monospacedDigit())
                            .lineLimit(1).minimumScaleFactor(0.65)
                        Image(systemName: "info.circle")
                            .font(.subheadline)
                            .opacity(0.78)
                    }
                    .foregroundStyle(PulseTheme.costGreen)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("按模型单价估算，实际扣费以账单为准。≥ 表示仅统计已定价的用量。点击查看明细。")
                .accessibilityHint("查看 API 费用估算和模型单价")
            }

            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    cacheSummary
                    callSummary
                }.fixedSize()
                VStack(alignment: .leading, spacing: 6) {
                    cacheSummary
                    callSummary
                }
            }
            Spacer(minLength: 2)
            PulseHairline()
            HStack(spacing: 12) {
                usageMetric("输入", report.inputTokens)
                usageMetric("其中缓存命中", report.cachedInputTokens)
                usageMetric("输出", report.outputTokens)
                VStack(alignment: .leading, spacing: 4) {
                    Text("定价覆盖率").font(.caption).foregroundStyle(.secondary)
                    Text(cost.totalTokens == 0 ? "—" : String(format: "%.1f%%", cost.coverageRatio * 100))
                        .font(.system(size: 16, weight: .semibold, design: .rounded).monospacedDigit())
                        .foregroundStyle(cost.hasUnpricedUsage ? AnyShapeStyle(PulseTheme.warmAmber) : AnyShapeStyle(.primary))
                }
                .help("已定价 Token 的占比。未定价部分不计入金额。")
            }
            Spacer(minLength: 2)

            // Multi-segment distribution bar
            if ui.heroGroupMode == .byTool && !toolShares.isEmpty {
                GeometryReader { geo in
                    HStack(spacing: 0) {
                        ForEach(toolShares) { item in
                            Rectangle()
                                .fill(PulseTheme.providerColor(item.provider))
                                .frame(width: geo.size.width * CGFloat(item.share))
                                .opacity(appState.selectedProviderFilter == nil || appState.selectedProviderFilter == item.provider ? 1.0 : 0.25)
                        }
                    }
                }
                .frame(height: 6.5)
                .clipShape(Capsule())
            } else if ui.heroGroupMode == .byCompany && !companyShares.isEmpty {
                GeometryReader { geo in
                    HStack(spacing: 0) {
                        ForEach(companyShares) { item in
                            Rectangle()
                                .fill(PulseTheme.companyColor(item.company))
                                .frame(width: geo.size.width * CGFloat(item.share))
                                .opacity(ui.expandedCardKey == nil || ui.expandedCardKey == "all" || ui.expandedCardKey == "company:\(item.company.rawValue)" ? 1.0 : 0.28)
                        }
                    }
                }
                .frame(height: 6.5)
                .clipShape(Capsule())
            }

            if !toolShares.isEmpty || !companyShares.isEmpty {
                HStack(spacing: 9) {
                    if ui.heroGroupMode == .byTool {
                        ForEach(toolShares.prefix(5)) { item in
                            HStack(spacing: 4.5) {
                                Circle().fill(PulseTheme.providerColor(item.provider)).frame(width: 6.5, height: 6.5)
                                Text(item.provider.displayName)
                                Text(String(format: "%.0f%%", item.share * 100)).monospacedDigit().foregroundStyle(.secondary)
                            }
                            .font(.caption2)
                        }
                    } else {
                        ForEach(companyShares.prefix(5)) { item in
                            HStack(spacing: 4.5) {
                                Circle().fill(PulseTheme.companyColor(item.company)).frame(width: 6.5, height: 6.5)
                                Text(item.company.displayName)
                                Text(String(format: "%.0f%%", item.share * 100)).monospacedDigit().foregroundStyle(.secondary)
                            }
                            .font(.caption2)
                        }
                    }
                    Spacer()
                }
                .lineLimit(1).minimumScaleFactor(0.8)
                .foregroundStyle(.secondary)
            }
        }
        .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .bentoCard(padding: 17)
    }

    @ViewBuilder private var cacheSummary: some View {
                let cost = appState.activeReport.cost
                let cur = appState.preferences.currency
                let rate = appState.exchangeRates[cur]
                if cost.cacheSavingsUSD > 0 {
                    HStack(spacing: 5) {
                        Image(systemName: "bolt.fill")
                            .font(.system(size: 9.5, weight: .semibold))
                        Text("缓存估省 \(PulseDateHelpers.formatCurrency(cost.cacheSavingsUSD, currency: cur, rateFromUSD: rate))")
                            .monospacedDigit()
                        Text("·")
                            .foregroundStyle(PulseTheme.cacheTeal.opacity(0.55))
                        Text(String(format: "命中率 %.1f%%", appState.activeReport.cacheHitRate * 100))
                            .monospacedDigit()
                    }
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(PulseTheme.cacheTeal)
                    .lineLimit(1)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(PulseTheme.cacheTeal.opacity(0.13), in: Capsule())
                }

    }

    private var callSummary: some View {
                Text(appState.activeReport.eventCount == 0 ? "请调整日期或筛选条件" : "\(appState.activeReport.eventCount) 次调用 · \(appState.activeReport.models.count) 个模型")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

    private func usageMetric(_ title: String, _ tokens: Int64) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(appState.activeReport.eventCount == 0 ? "—" : PulseDateHelpers.formatCompactTokens(tokens, unitStyle: appState.preferences.tokenUnitStyle))
                .font(.system(size: 16, weight: .semibold, design: .rounded).monospacedDigit())
                .lineLimit(1).minimumScaleFactor(0.6)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .help(appState.activeReport.eventCount == 0 ? "暂无记录" : "\(title) · \(tokens.formatted()) Token")
    }

    private var lifetimeOverviewCard: some View {
        let stats = appState.lifetimeStats
        let unit = appState.preferences.tokenUnitStyle
        return VStack(alignment: .leading, spacing: 12) {
            // Borderless 2×2 typographic stat grid separated by ultra-thin hairlines
            VStack(spacing: 0) {
                HStack(spacing: 0) {
                    borderlessStat(value: PulseDateHelpers.formatCompactTokens(stats.tokens7d, unitStyle: unit), label: "近 7 天")
                    Divider().opacity(0.4).frame(height: 40)
                    borderlessStat(value: PulseDateHelpers.formatCompactTokens(stats.tokens30d, unitStyle: unit), label: "近 30 天")
                }
                PulseHairline()
                HStack(spacing: 0) {
                    borderlessStat(value: PulseDateHelpers.formatCompactTokens(stats.avgDailyTokens, unitStyle: unit), label: "历史活跃日均")
                    Divider().opacity(0.4).frame(height: 40)
                    borderlessStat(value: "\(stats.activeDays) 天", label: "累计活跃")
                }
            }

            PulseHairline()

            if !stats.topModels.isEmpty {
                HStack {
                    Text("历史模型占比").font(.caption.weight(.semibold))
                    Spacer()
                    Text("全部工具 · 不随筛选变化").font(.caption2).foregroundStyle(.secondary)
                }
                VStack(spacing: 7) {
                    ForEach(Array(stats.topModels.enumerated()), id: \.element.id) { idx, item in
                        VStack(spacing: 3) {
                            HStack(spacing: 6) {
                                Text("\(idx + 1)")
                                    .font(.system(size: 9.5, weight: .bold).monospacedDigit())
                                    .foregroundStyle(.secondary)
                                    .frame(width: 16, height: 16)
                                    .background(PulseTheme.insetSurface(for: colorScheme), in: Circle())
                                Text(item.modelId)
                                    .font(.caption2.monospaced())
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Spacer(minLength: 4)
                                Text(String(format: "%.1f%%", item.share * 100))
                                    .font(.caption2.weight(.semibold).monospacedDigit())
                            }
                            GeometryReader { geo in
                                Capsule().fill(PulseTheme.insetSurface(for: colorScheme))
                                    .overlay(alignment: .leading) {
                                        Capsule().fill(PulseTheme.barGradient(PulseTheme.chartPalette[idx % PulseTheme.chartPalette.count]))
                                            .frame(width: geo.size.width * CGFloat(min(1, max(0, item.share))))
                                    }
                            }
                            .frame(height: 3)
                        }
                    }
                }
            }

            Spacer(minLength: 0)

            HStack {
                Text("始于 \(stats.firstUsedDay ?? "—")")
                    .monospacedDigit()
                Spacer()
                Text("共 \(formatCompactCount(stats.totalSessions > 0 ? stats.totalSessions : stats.totalEvents)) \(stats.totalSessions > 0 ? "会话" : "调用")")
                    .monospacedDigit()
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
        }
        .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .bentoCard(padding: 16)
    }

    private func borderlessStat(value: String, label: String) -> some View {
        VStack(spacing: 2) {
            Text(value)
                .font(.system(size: 18, weight: .bold, design: .rounded).monospacedDigit())
                .lineLimit(1)
                .minimumScaleFactor(0.75)
            Text(label)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
    }

    private func modelEstimate(_ models: [ModelSummary], amount: Double) -> String {
        guard models.contains(where: { $0.isPriced }) else { return "未定价" }
        let currency = appState.preferences.currency
        return (models.contains(where: { !$0.isPriced }) ? "≥" : "") +
            PulseDateHelpers.formatCurrency(amount, currency: currency, rateFromUSD: appState.exchangeRates[currency])
    }

    private var distributionCardsSection: some View {
        let baseReport = appState.unfilteredRangeReport.models.isEmpty ? appState.activeReport : appState.unfilteredRangeReport
        let toolShares = baseReport.providerShares
        let companyShares = baseReport.companyShares()
        let cur = appState.preferences.currency
        let rate = appState.exchangeRates[cur]

        let cardCount = 1 + (ui.heroGroupMode == .byTool ? toolShares.count : companyShares.count)
        let columns = cardCount < 5 ? cardCount : (cardCount == 5 || cardCount == 6 || cardCount == 9 ? 3 : 4)
        return VStack(alignment: .leading, spacing: 10) {
            // Section header sits directly on the calm canvas (zero box-in-box!)
            HStack(spacing: 10) {
                Text("用量分布")
                    .font(.subheadline.weight(.semibold))
                Text("同一时段与项目 · 点击工具或公司组合筛选")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("重置筛选") {
                    ui.expandedCardKey = nil
                    ui.projectLimit = 0
                    ui.projectSort = "Token"
                    ui.sessionModel = nil
                    ui.sessionSearchQuery = ""
                    ui.sessionCompanyFilter = nil
                    appState.clearDrilldown()
                    appState.rangeHeatmap = true
                    appState.selectedProviderFilter = nil
                    appState.selectedRangePreset = .days30
                    Task { await appState.reloadReports(refreshData: false) }
                }.buttonStyle(.link).font(.caption)
                Picker("分组维度", selection: $ui.heroGroupMode) {
                    ForEach(HeroGroupMode.allCases) { m in
                        Text(m.rawValue).tag(m)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 136)
                .onChange(of: ui.heroGroupMode) { _, _ in
                    ui.expandedCardKey = nil
                    ui.showAllDrawerModels = false
                }
            }
            .padding(.horizontal, 2)

            LazyVGrid(
                columns: Array(repeating: GridItem(.flexible(minimum: 0), spacing: 12), count: columns),
                spacing: 12
            ) {
                let allExpanded = ui.expandedCardKey == "all"
                let allSelected = appState.selectedProviderFilter == nil && appState.selectedCompany == nil
                shareCard(
                    cardID: "all",
                    isSelected: allSelected || allExpanded,
                    tint: PulseTheme.sapphire,
                    title: "全部",
                    percent: baseReport.cost.totalTokens > 0 ? 100.0 : 0,
                    subtitle: "\(baseReport.models.count) 个模型",
                    trailingBadge: nil,
                    trailingCaption: baseReport.cost.estimateLabel(currency: cur, rate: rate, includeAPI: false),
                    provider: nil,
                    company: nil,
                    isExpanded: allExpanded
                ) {
                    ui.showAllDrawerModels = false
                    ui.expandedCardKey = allExpanded ? nil : "all"
                    if appState.selectedProviderFilter != nil || appState.selectedCompany != nil {
                        appState.selectedCompany = nil
                        appState.selectedProviderFilter = nil
                        appState.selectedBucketId = nil
                        Task { await appState.reloadReports(refreshData: false) }
                    }
                }

                if ui.heroGroupMode == .byTool {
                    ForEach(toolShares) { item in
                        let modelCount = baseReport.models.filter { $0.provider == item.provider }.count
                        let key = "tool:\(item.provider.rawValue)"
                        let isExp = ui.expandedCardKey == key
                        shareCard(
                            cardID: key,
                            isSelected: isExp || appState.selectedProviderFilter == item.provider,
                            tint: PulseTheme.providerColor(item.provider),
                            title: item.provider.displayName,
                            percent: item.share * 100.0,
                            subtitle: "\(modelCount) 个模型",
                            trailingBadge: primaryQuotaBadge(for: item.provider),
                            trailingCaption: modelEstimate(baseReport.models.filter { $0.provider == item.provider }, amount: item.estimatedUSD),
                            provider: item.provider,
                            company: nil,
                            isExpanded: isExp
                        ) {
                            ui.showAllDrawerModels = false
                            if isExp {
                                ui.expandedCardKey = nil
                                appState.selectedProviderFilter = nil
                            } else {
                                ui.expandedCardKey = key
                                appState.selectedProviderFilter = item.provider
                            }
                            appState.selectedBucketId = nil
                            Task { await appState.reloadReports(refreshData: false) }
                        }
                    }
                } else {
                    ForEach(companyShares) { item in
                        let key = "company:\(item.company.rawValue)"
                        let isExp = ui.expandedCardKey == key
                        shareCard(
                            cardID: key,
                            isSelected: isExp || appState.selectedCompany == item.company,
                            tint: PulseTheme.companyColor(item.company),
                            title: item.company.displayName,
                            percent: item.share * 100.0,
                            subtitle: "\(item.models.count) 个模型",
                            trailingBadge: item.hasUnpricedModels ? ("含未定价", PulseTheme.warmAmber) : nil,
                            trailingCaption: modelEstimate(item.models, amount: item.estimatedUSD),
                            provider: nil,
                            company: item.company,
                            isExpanded: isExp
                        ) {
                            ui.showAllDrawerModels = false
                            ui.expandedCardKey = isExp ? nil : key
                            appState.selectedCompany = isExp ? nil : item.company
                            Task { await appState.reloadReports(refreshData: false) }
                        }
                    }
                }
            }

            if let expandedKey = ui.expandedCardKey {
                InlineModelBreakdownDrawer(
                    appState: appState,
                    ui: ui,
                    cardKey: expandedKey,
                    tintColor: drawerTint(for: expandedKey)
                )
                .bentoCard(padding: 16)
            }
        }
    }

    private func drawerTint(for key: String) -> Color {
        if key.hasPrefix("company:"), let c = ModelCompany(rawValue: String(key.dropFirst("company:".count))) {
            return PulseTheme.companyColor(c)
        }
        if key.hasPrefix("tool:"), let p = ProviderID(rawValue: String(key.dropFirst("tool:".count))) {
            return PulseTheme.providerColor(p)
        }
        return PulseTheme.sapphire
    }

    private func shareCard(
        cardID: String,
        isSelected: Bool,
        tint: Color,
        title: String,
        percent: Double,
        subtitle: String,
        trailingBadge: (text: String, color: Color)?,
        trailingCaption: String,
        provider: ProviderID?,
        company: ModelCompany?,
        isExpanded: Bool,
        action: @escaping () -> Void
    ) -> some View {
        let hoverKey = "card:\(cardID)"
        let isHovered = ui.hoveredRowID == hoverKey
        return Button(action: action) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    if let company {
                        CompanyIconView(company: company, size: 15)
                    } else if let provider {
                        ProviderIconView(provider: provider, size: 15, colored: true)
                    } else {
                        Image(systemName: "square.stack.3d.up.fill")
                            .font(.system(size: 13))
                            .foregroundStyle(.secondary)
                            .frame(width: 15, height: 15)
                    }
                    Text(title)
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                    Spacer(minLength: 2)
                    if let badge = trailingBadge {
                        Text(badge.text)
                            .font(.system(size: 10, weight: .semibold).monospacedDigit())
                            .foregroundStyle(badge.color)
                            .padding(.horizontal, 5.5)
                            .padding(.vertical, 1.5)
                            .background(badge.color.opacity(0.14), in: Capsule())
                    }
                    Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                        .font(.system(size: 8.5, weight: .bold))
                        .foregroundStyle(.secondary)
                }

                Text(String(format: "%.2f%%", percent))
                    .font(.system(size: 22, weight: .bold, design: .rounded).monospacedDigit())

                HStack {
                    Text(subtitle)
                        .font(.caption2)
                        .fixedSize()
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(trailingCaption)
                        .font(.caption2.monospacedDigit())
                        .lineLimit(1).minimumScaleFactor(0.75)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .background(
                PulseTheme.cardSurface(for: colorScheme),
                in: RoundedRectangle(cornerRadius: 14, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(
                        isSelected
                            ? LinearGradient(colors: [tint.opacity(0.75), tint.opacity(0.35)], startPoint: .top, endPoint: .bottom)
                            : (isHovered ? LinearGradient(colors: [Color.primary.opacity(0.26), Color.primary.opacity(0.12)], startPoint: .top, endPoint: .bottom) : PulseTheme.cardRimGradient(for: colorScheme)),
                        lineWidth: isSelected ? 1.4 : 0.75
                    )
            )
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            if hovering { ui.hoveredRowID = hoverKey }
            else if ui.hoveredRowID == hoverKey { ui.hoveredRowID = nil }
        }
        .help("点击展开模型明细、Token 拆分与单价")
    }

    private func primaryQuotaBadge(for provider: ProviderID) -> (text: String, color: Color)? {
        guard let w = appState.primaryWindow(for: provider),
              let rem = w.remainingPercent else { return nil }
        let color = UsagePalette.valueTint(usedPercent: 100 - rem)
        if appState.quotaStates[provider]?.requiresConfirmation(at: Date()) == true { return ("待刷新", .secondary) }
        return ("余 \(PulseDateHelpers.percentNumber(rem))%", color)
    }

    private var zoomButton: some View {
        Button { ui.showTrend = true } label: {
            Label("放大分析", systemImage: "arrow.up.left.and.arrow.down.right")
        }.controlSize(.small)
    }

    private var overviewTrendCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("使用趋势").font(.subheadline.weight(.semibold))
                Spacer()
                zoomButton
                Button("完整时段  →") { ui.activePage = .activity }.buttonStyle(.link).font(.caption)
            }
            UsageTrend(appState: appState, ui: ui, report: appState.activeReport, compact: true)
        }
        .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .bentoCard()
    }

    private var compactHeatmapCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("15 周热力图").font(.subheadline.weight(.semibold))
                Spacer()
                HeatmapScope(appState: appState)
            }
            PulseCalendarGrid(cells: appState.visibleDays, selectedDay: $ui.selectedHeatmapDay,
                              unitStyle: appState.preferences.tokenUnitStyle, weeks: 15, anchor: appState.heatmapAnchor) { date in
                ui.inspectDate = date
                ui.showDay = true
            }
            Spacer(minLength: 0)
            HStack(spacing: 6) {
                if let day = ui.selectedHeatmapDay {
                    Text(day.day).monospacedDigit()
                    Text(day.eventCount == 0 ? "无记录" : PulseDateHelpers.formatCompactTokens(day.totalTokens, unitStyle: appState.preferences.tokenUnitStyle))
                        .foregroundStyle(.secondary).monospacedDigit()
                    Spacer()
                    Button("按小时查看  →") { ui.inspectDate = day.date; ui.activePage = .activity }.buttonStyle(.link)
                } else {
                    Text("选择日期查看当天用量").foregroundStyle(.secondary)
                    Spacer()
                    Button("全年热力图  →") { ui.activePage = .activity }.buttonStyle(.link)
                }
            }.font(.caption).lineLimit(1)
        }
        .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .bentoCard()
    }

    private var lowerDetailCard: some View {
        LazyVStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                HStack(spacing: 3) {
                    ForEach(LowerDetailTab.allCases) { tab in
                        let active = ui.lowerTab == tab
                        Button {
                            ui.lowerTab = tab
                        } label: {
                            Text(tab.rawValue)
                                .font(.caption.weight(active ? .semibold : .medium))
                                .foregroundStyle(active ? Color.primary : Color.secondary)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 5)
                                .background(active ? Color.primary.opacity(0.12) : Color.clear, in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(3)
                .background(PulseTheme.insetSurface(for: colorScheme), in: Capsule())

                Spacer()

                if ui.lowerTab == .daily {
                    Text("点击任意行查看时段详情")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }

            switch ui.lowerTab {
            case .daily:
                dailyBreakdownSection
            case .models:
                modelsBreakdownSection
            case .projects:
                projectsBreakdownSection
            case .comparison:
                UsageComparisonTable(appState: appState, ui: ui)
            }
        }
        .bentoCard()
    }

    private var dailyBreakdownSection: some View {
        let rows = sortedDailyBuckets
        let maxTok = max(Int64(1), rows.map(\.totalTokens).max() ?? 1)
        let unit = appState.preferences.tokenUnitStyle

        return LazyVStack(spacing: 0) {
            if rows.isEmpty {
                Text("当前时间范围暂无有效用量明细。")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 100)
            } else {
                HStack(spacing: 8) {
                    sortHeader("日期", col: .date, width: 120, alignment: .leading)
                    sortHeader("总计", col: .total, width: 112, alignment: .trailing)
                    sortHeader("输入", col: .input, width: 72, alignment: .trailing)
                    sortHeader("输出", col: .output, width: 68, alignment: .trailing)
                    sortHeader("缓存", col: .cache, width: 76, alignment: .trailing)
                    sortHeader("推理", col: .reasoning, width: 68, alignment: .trailing)
                    Spacer(minLength: 4)
                    sortHeader("调用数", col: .events, width: 62, alignment: .trailing)
                }
                .padding(.vertical, 6)
                .padding(.horizontal, 8)
                PulseHairline(horizontalInset: 8)

                detailPager(rows.count, page: $ui.dailyPage)
                ForEach(detailSlice(rows, page: ui.dailyPage)) { b in
                    let hoverKey = "day:\(b.id)"
                    let isHovered = ui.hoveredRowID == hoverKey
                    let frac = min(1.0, max(0.02, Double(b.totalTokens) / Double(maxTok)))
                    Button {
                        ui.inspectDate = b.startDate
                        appState.rangeHeatmap = true
                        ui.showDay = true
                    } label: {
                        HStack(spacing: 8) {
                            Text(String(b.id.prefix(16))).help(intervalLabel(max(b.startDate, appState.activeReport.startDate), min(appState.activeReport.endDate, (b.isHourly ? TrendScale.hour : .day).interval(for: b.startDate).end)))
                                .font(.caption.monospaced())
                                .frame(width: 120, alignment: .leading)
                            VStack(alignment: .trailing, spacing: 2.5) {
                                Text(PulseDateHelpers.formatCompactTokens(b.totalTokens, unitStyle: unit))
                                    .font(.caption.weight(.semibold).monospacedDigit())
                                Capsule().fill(PulseTheme.insetSurface(for: colorScheme))
                                    .frame(width: 72, height: 2.5)
                                    .overlay(alignment: .leading) {
                                        Capsule().fill(PulseTheme.sapphire.opacity(0.75))
                                            .frame(width: max(3, 72 * CGFloat(frac)))
                                    }
                            }
                            .frame(width: 112, alignment: .trailing)
                            Text(PulseDateHelpers.formatCompactTokens(b.freshInputTokens, unitStyle: unit))
                                .font(.caption).monospacedDigit().foregroundStyle(.secondary)
                                .frame(width: 72, alignment: .trailing)
                            Text(PulseDateHelpers.formatCompactTokens(b.outputTokens, unitStyle: unit))
                                .font(.caption).monospacedDigit().foregroundStyle(.secondary)
                                .frame(width: 68, alignment: .trailing)
                            Text(PulseDateHelpers.formatCompactTokens(b.cachedInputTokens, unitStyle: unit))
                                .font(.caption).monospacedDigit().foregroundStyle(.secondary)
                                .frame(width: 76, alignment: .trailing)
                            Text(PulseDateHelpers.formatCompactTokens(b.reasoningTokens, unitStyle: unit))
                                .font(.caption).monospacedDigit().foregroundStyle(.secondary)
                                .frame(width: 68, alignment: .trailing)
                            Spacer(minLength: 4)
                            Text("\(b.eventCount)")
                                .font(.caption).monospacedDigit().foregroundStyle(.secondary)
                                .frame(width: 62, alignment: .trailing)
                        }
                        .padding(.vertical, 8)
                        .padding(.horizontal, 8)
                        .background(isHovered ? PulseTheme.hoverFill(for: colorScheme) : Color.clear, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .onHover { hovering in
                        if hovering { ui.hoveredRowID = hoverKey }
                        else if ui.hoveredRowID == hoverKey { ui.hoveredRowID = nil }
                    }
                    PulseHairline(horizontalInset: 8)
                }
            }
        }
    }

    private var modelsBreakdownSection: some View {
        let models = appState.activeReport.models.sorted { $0.totalTokens > $1.totalTokens }
        let maxTok = max(Int64(1), models.first?.totalTokens ?? 1)
        let unit = appState.preferences.tokenUnitStyle
        let cur = appState.preferences.currency
        let rate = appState.exchangeRates[cur]
        let grand = max(Int64(1), appState.activeReport.cost.totalTokens)

        return LazyVStack(spacing: 0) {
            if models.isEmpty {
                Text("当前时间范围暂无模型用量记录。")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 100)
            } else {
                HStack(spacing: 8) {
                    Text("模型 / 平台").frame(maxWidth: .infinity, alignment: .leading)
                    Text("占比").frame(width: 58, alignment: .trailing)
                    Text("总 Token").frame(width: 96, alignment: .trailing)
                    Text("命中率").frame(width: 64, alignment: .trailing)
                    Text("API").frame(width: 84, alignment: .trailing).help("按模型单价估算的 API 费用")
                    Text("调用").frame(width: 56, alignment: .trailing)
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.vertical, 6)
                .padding(.horizontal, 8)
                PulseHairline(horizontalInset: 8)

                detailPager(models.count, page: $ui.modelPage)
                ForEach(detailSlice(models, page: ui.modelPage)) { m in
                    let rowKey = "mdl:\(m.id)"
                    let expanded = ui.expandedOverviewModelKeys.contains(rowKey)
                    let isHovered = ui.hoveredRowID == rowKey
                    let fresh = max(0, m.inputTokens - m.cachedInputTokens - m.cacheWriteTokens)
                    let hit = m.inputTokens > 0 ? Double(m.cachedInputTokens) / Double(m.inputTokens) * 100 : 0
                    let rule = appState.pricingEngine.resolveRule(for: m.modelId, provider: m.provider, at: Date())
                    let frac = min(1.0, max(0.02, Double(m.totalTokens) / Double(maxTok)))

                    VStack(alignment: .leading, spacing: 4) {
                        Button {
                            if expanded { ui.expandedOverviewModelKeys.remove(rowKey) }
                            else { ui.expandedOverviewModelKeys.insert(rowKey) }
                        } label: {
                            HStack(spacing: 8) {
                                HStack(spacing: 6) {
                                    Image(systemName: expanded ? "chevron.down" : "chevron.right")
                                        .font(.system(size: 8.5, weight: .bold))
                                        .foregroundStyle(.tertiary)
                                        .frame(width: 10)
                                    ProviderIconView(provider: m.provider, size: 13, colored: true)
                                    Text(m.modelId)
                                        .font(.caption.monospaced().weight(.medium))
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)

                                Text(String(format: "%.1f%%", Double(m.totalTokens) / Double(grand) * 100))
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                                    .frame(width: 58, alignment: .trailing)
                                VStack(alignment: .trailing, spacing: 2.5) {
                                    Text(PulseDateHelpers.formatCompactTokens(m.totalTokens, unitStyle: unit))
                                        .font(.caption.weight(.semibold).monospacedDigit())
                                    Capsule().fill(PulseTheme.insetSurface(for: colorScheme))
                                        .frame(width: 68, height: 2.5)
                                        .overlay(alignment: .leading) {
                                            Capsule().fill(PulseTheme.providerColor(m.provider).opacity(0.8))
                                                .frame(width: max(3, 68 * CGFloat(frac)))
                                        }
                                }
                                .frame(width: 96, alignment: .trailing)
                                Text(String(format: "%.1f%%", hit))
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                                    .frame(width: 64, alignment: .trailing)
                                if m.isPriced {
                                    Text(PulseDateHelpers.formatCurrency(m.estimatedAPIEquivalentUSD, currency: cur, rateFromUSD: rate))
                                        .font(.caption.monospacedDigit())
                                        .frame(width: 84, alignment: .trailing)
                                } else {
                                    Button("未定价 · 设置") {
                                        appState.settingsDestination = .pricing
                                        appState.pricingDraft = m.modelId
                                        openSettings()
                                    }
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(PulseTheme.warmAmber)
                                    .buttonStyle(.plain)
                                    .frame(width: 84, alignment: .trailing)
                                }
                                Text("\(m.eventCount)")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                                    .frame(width: 56, alignment: .trailing)
                            }
                            .padding(.vertical, 8)
                            .padding(.horizontal, 8)
                            .background(isHovered ? PulseTheme.hoverFill(for: colorScheme) : Color.clear, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .onHover { hovering in
                            if hovering { ui.hoveredRowID = rowKey }
                            else if ui.hoveredRowID == rowKey { ui.hoveredRowID = nil }
                        }

                        if expanded {
                            VStack(alignment: .leading, spacing: 4) {
                                HStack(spacing: 14) {
                                    Text("新输入 \(PulseDateHelpers.formatCompactTokens(fresh, unitStyle: unit))")
                                    Text("缓存读 \(PulseDateHelpers.formatCompactTokens(m.cachedInputTokens, unitStyle: unit))")
                                    Text("缓存写 \(PulseDateHelpers.formatCompactTokens(m.cacheWriteTokens, unitStyle: unit))")
                                    Text("输出 \(PulseDateHelpers.formatCompactTokens(m.outputTokens, unitStyle: unit))")
                                    Text("推理 \(PulseDateHelpers.formatCompactTokens(m.reasoningTokens, unitStyle: unit))")
                                }
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                                if let r = rule {
                                    Text(String(format: "每百万 Token · 输入 $%.3f · 缓存读 $%.4f · 输出 $%.3f（%@）· 省 %@", r.inputPerMTok, r.cacheReadPerMTok, r.outputPerMTok, r.source, PulseDateHelpers.formatCurrency(m.cacheSavingsUSD, currency: cur, rateFromUSD: rate)))
                                        .font(.system(size: 10))
                                        .foregroundStyle(.tertiary)
                                }
                            }
                            .padding(.leading, 26)
                            .padding(.trailing, 10)
                            .padding(.vertical, 7)
                            .background(PulseTheme.insetSurface(for: colorScheme), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        }
                    }
                    PulseHairline(horizontalInset: 8)
                }
            }
        }
    }

    private func sortHeader(_ title: String, col: DailySortColumn, width: CGFloat, alignment: Alignment) -> some View {
        let active = ui.dailySortColumn == col
        return Button {
            if active {
                ui.dailySortAscending.toggle()
            } else {
                ui.dailySortColumn = col
                ui.dailySortAscending = false
            }
        } label: {
            HStack(spacing: 2) {
                if alignment == .trailing { Spacer(minLength: 0) }
                Text(title)
                if active {
                    Image(systemName: ui.dailySortAscending ? "chevron.up" : "chevron.down")
                        .font(.system(size: 8, weight: .bold))
                }
                if alignment == .leading { Spacer(minLength: 0) }
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(active ? Color.primary : Color.secondary)
            .frame(width: width, alignment: alignment)
        }
        .buttonStyle(.plain)
    }

    private var sortedDailyBuckets: [TimeBucketSummary] {
        let nonEmpty = appState.activeReport.buckets.filter { $0.totalTokens > 0 }
        return nonEmpty.sorted { a, b in
            let asc = ui.dailySortAscending
            switch ui.dailySortColumn {
            case .date: return asc ? a.startDate < b.startDate : a.startDate > b.startDate
            case .total: return asc ? a.totalTokens < b.totalTokens : a.totalTokens > b.totalTokens
            case .input: return asc ? a.freshInputTokens < b.freshInputTokens : a.freshInputTokens > b.freshInputTokens
            case .output: return asc ? a.outputTokens < b.outputTokens : a.outputTokens > b.outputTokens
            case .cache: return asc ? a.cachedInputTokens < b.cachedInputTokens : a.cachedInputTokens > b.cachedInputTokens
            case .reasoning: return asc ? a.reasoningTokens < b.reasoningTokens : a.reasoningTokens > b.reasoningTokens
            case .events: return asc ? a.eventCount < b.eventCount : a.eventCount > b.eventCount
            }
        }
    }

    private var projectsBreakdownSection: some View {
        let ranked = appState.activeReport.projects.sorted { a, b in
            switch ui.projectSort {
            case "API 估价": return a.estimatedAPIEquivalentUSD > b.estimatedAPIEquivalentUSD
            case "会话数": return a.sessionCount > b.sessionCount
            case "活跃天数": return a.activeDays > b.activeDays
            case "名称": return a.displayName.localizedStandardCompare(b.displayName) == .orderedAscending
            default: return a.totalTokens > b.totalTokens
            }
        }
        let projects = ui.projectLimit == 0 ? ranked : Array(ranked.prefix(ui.projectLimit))
        let unit = appState.preferences.tokenUnitStyle
        let cur = appState.preferences.currency
        let rate = appState.exchangeRates[cur]

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                TextField("搜索项目名称或路径…", text: $appState.projectSearchQuery)
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 260)
                    .onChange(of: appState.projectSearchQuery) { _, _ in
                        ui.searchDebounceTask?.cancel()
                        ui.searchDebounceTask = Task {
                            try? await Task.sleep(for: .milliseconds(250))
                            guard !Task.isCancelled else { return }
                            await appState.reloadReports(refreshData: false)
                        }
                    }

                Spacer()

                Picker("显示", selection: $ui.projectLimit) {
                    Text("全部 \(ranked.count) 项").tag(0)
                    ForEach([3, 5, 10, 20], id: \.self) { n in Text("前 \(n) 名").tag(n) }
                }.labelsHidden().frame(width: 105).onChange(of: ui.projectLimit) { ui.projectPage = 0 }
                Picker("排序", selection: $ui.projectSort) {
                    ForEach(["Token", "API 估价", "会话数", "活跃天数", "名称"], id: \.self) { Text($0) }
                }.frame(width: 152).onChange(of: ui.projectSort) { ui.projectPage = 0 }
                Button {
                    ui.editingGroup = nil
                    ui.groupEditorState = GroupEditorState(existing: nil)
                    ui.showGroupEditor = true
                } label: {
                    Label("新建项目组", systemImage: "folder.badge.plus")
                }
                .controlSize(.small)
            }

            if appState.activeReport.projects.isEmpty {
                Text("当前筛选范围暂无项目记录。")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 80)
            } else {
                HStack(spacing: 8) {
                    Text("项目").frame(maxWidth: .infinity, alignment: .leading)
                    Text("总计").frame(width: 82, alignment: .trailing)
                    Text("API").frame(width: 82, alignment: .trailing).help("按模型单价估算的 API 费用")
                    Text(ui.projectSort == "活跃天数" ? "活跃天数" : "缓存命中").frame(width: 72, alignment: .trailing)
                    Text("会话").frame(width: 56, alignment: .trailing)
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 8)
                PulseHairline(horizontalInset: 8)

                detailPager(projects.count, page: $ui.projectPage)
                ForEach(detailSlice(projects, page: ui.projectPage)) { p in
                    let hoverKey = "proj:\(p.id)"
                    let isHovered = ui.hoveredRowID == hoverKey
                    let matchingGroup = appState.projectGroups.first { "group:\($0.id)" == p.id }

                    HStack(spacing: 4) {
                        Button {
                            ui.inspectingProject = p
                        } label: {
                            HStack(spacing: 8) {
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 6) {
                                        Text(p.displayName)
                                            .font(.caption.weight(.medium))
                                            .lineLimit(1)
                                        if matchingGroup != nil {
                                            Text("项目组")
                                                .font(.system(size: 9, weight: .semibold))
                                                .foregroundStyle(Color.accentColor)
                                                .padding(.horizontal, 5)
                                                .padding(.vertical, 1)
                                                .background(Color.accentColor.opacity(0.12), in: Capsule())
                                        }
                                    }
                                    if let first = p.paths.first {
                                        Text(first)
                                            .font(.caption2.monospaced())
                                            .foregroundStyle(.tertiary)
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                Text(PulseDateHelpers.formatCompactTokens(p.totalTokens, unitStyle: unit))
                                    .font(.caption.weight(.semibold))
                                    .monospacedDigit()
                                    .frame(width: 82, alignment: .trailing)
                                Text(p.costLabel(currency: cur, rate: rate))
                                    .font(.caption)
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                                    .frame(width: 82, alignment: .trailing)
                                let denom = p.freshInputTokens + p.cachedInputTokens + p.cacheWriteTokens
                                let hitRate = denom > 0 ? Double(p.cachedInputTokens) / Double(denom) : 0
                                Text(ui.projectSort == "活跃天数" ? "\(p.activeDays) 天" : (denom > 0 ? String(format: "%.0f%%", hitRate * 100) : "—"))
                                    .font(.caption)
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                                    .frame(width: 72, alignment: .trailing)
                            }
                            .padding(.vertical, 8)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        Button("\(p.sessionCount) ↗") {
                            ui.openSessions()
                            appState.selectedProject = p.choice
                            Task { await appState.reloadReports(refreshData: false) }
                        }
                        .font(.caption.monospacedDigit()).buttonStyle(.link)
                        .frame(width: 60, alignment: .trailing)
                        .help("查看该项目在当前时段的会话")
                    }
                    .padding(.horizontal, 8)
                    .background(isHovered ? PulseTheme.hoverFill(for: colorScheme) : Color.clear, in: RoundedRectangle(cornerRadius: 7))
                    .onHover { hovering in
                        if hovering { ui.hoveredRowID = hoverKey }
                        else if ui.hoveredRowID == hoverKey { ui.hoveredRowID = nil }
                    }
                    .contextMenu {
                        Button("筛选项目会话") {
                            ui.openSessions()
                            appState.selectedProject = p.choice
                            Task { await appState.reloadReports(refreshData: false) }
                        }
                        Button("查看项目详情") { ui.inspectingProject = p }
                        if let first = p.paths.first {
                            Button("在访达中显示") {
                                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: first)])
                            }
                            Button("拷贝路径") {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(first, forType: .string)
                                ui.statusBanner = "已拷贝项目路径"
                            }
                        }
                        if let g = matchingGroup {
                            Divider()
                            Button("编辑项目组…") {
                                ui.editingGroup = g
                                ui.groupEditorState = GroupEditorState(existing: g)
                                ui.showGroupEditor = true
                            }
                            Button("删除项目组", role: .destructive) {
                                Task { await appState.deleteProjectGroup(id: g.id) }
                            }
                        }
                    }
                    PulseHairline(horizontalInset: 8)
                }
            }
        }
    }

    // MARK: - 实时配额

    private var quotasPage: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 12) {
                    Text("上游服务状态").font(.headline)
                    if appState.serviceStatuses.isEmpty {
                        Text("尚未检测").font(.caption).foregroundStyle(.secondary)
                    } else {
                        ForEach(appState.serviceStatuses) { st in
                            Button {
                                if let url = URL(string: st.statusPageURL) {
                                    NSWorkspace.shared.open(url)
                                }
                            } label: {
                                HStack(spacing: 5) {
                                    Circle().fill(serviceColor(st.status)).frame(width: 8, height: 8)
                                    Text(st.displayName).font(.caption)
                                }
                                .padding(.horizontal, 9)
                                .padding(.vertical, 3.5)
                                .background(PulseTheme.insetSurface(for: colorScheme), in: Capsule())
                            }
                            .buttonStyle(.plain)
                            .help(st.incidentTitle ?? st.statusPageURL)
                        }
                    }
                    Spacer()
                    Button("检测状态") {
                        Task { await appState.refreshServiceStatuses(force: true) }
                    }
                    .controlSize(.small)
                }
                Text("各组额度独立计算。竖线表示按时间均匀消耗时的参考位置。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .bentoCard()

            if appState.trackedUsageProviders.isEmpty {
                ContentUnavailableView(
                    "还没有追踪工具",
                    systemImage: "gauge.with.dots.needle.50percent",
                    description: Text("在设置的菜单栏页面选择要追踪的工具。")
                )
                .frame(maxWidth: .infinity, minHeight: 180)
                .bentoCard()
            }

            ForEach(appState.trackedQuotaProviders) { pid in
                if pid == .codex && !appState.codexDirectory.accounts.isEmpty {
                    codexAccountsCard
                } else if let state = appState.quotaStates[pid] {
                    providerQuotaCard(state)
                }
            }

            // Pay-as-you-go tools have usage, not subscription windows.
            if appState.preferences.trackedProviders.contains(.deepseek) {
                meteredUsageCard(.deepseek)
            }
        }
    }

    private var codexAccountsCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                ProviderIconView(provider: .codex, size: 19, colored: true)
                Text("Codex").font(.headline)
                Text("\(appState.codexDirectory.accounts.count) 个账号")
                    .font(.caption.weight(.medium)).foregroundStyle(.secondary)
                Spacer(minLength: 4)
                CodexAccountPicker(appState: appState)
                refreshQuotaButton(.codex)
            }
            ForEach(appState.codexDirectory.accounts) { account in
                if let state = appState.codexStates[account.id] {
                    Divider()
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .top, spacing: 14) {
                            codexAccountIdentity(account, state: state).frame(width: 186, alignment: .leading)
                            codexAccountQuota(account, state: state)
                        }
                        .frame(minWidth: 714)
                        VStack(alignment: .leading, spacing: 8) {
                            codexAccountIdentity(account, state: state)
                            codexAccountQuota(account, state: state)
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .bentoCard()
    }

    private func codexAccountIdentity(_ account: CodexAccount, state: ProviderQuotaState) -> some View {
        let selected = appState.menuCodexID == account.id
        let pinned = appState.preferences.codexMenuPin == account.id
        return VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                CodexAvatar(account: account, title: appState.codexName(account))
                CodexAccountName(appState: appState, account: account)
                Spacer(minLength: 1)
                CodexNoteButton(appState: appState, account: account)
            }
            Text(account.address).font(.caption).foregroundStyle(.secondary)
                .lineLimit(1).truncationMode(.middle).help(account.address).textSelection(.enabled)
            HStack(spacing: 5) {
                if let plan = state.windows.compactMap(\.planName).first {
                    Text(plan).fontWeight(.medium)
                }
                if let date = state.windows.first?.capturedAt {
                    Text(date, style: .relative).monospacedDigit().help(date.formatted())
                }
            }.font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            Button {
                appState.selectCodexAccount(pinned ? nil : account.id)
            } label: {
                Label(pinned ? "恢复自动跟随" : selected ? "固定当前账号" : "固定到菜单栏", systemImage: pinned ? "pin.slash" : "pin")
            }
            .buttonStyle(.link).font(.caption)
        }
        .padding(.leading, 10)
        .overlay(alignment: .leading) {
            Capsule().fill(account.tint.opacity(selected ? 0.94 : 0.35)).frame(width: 3)
        }
    }

    private func codexAccountQuota(_ account: CodexAccount, state: ProviderQuotaState) -> some View {
        let windows = state.displayWindows
        let expanded = ui.codexExpandedResets.contains(account.id)
        return VStack(alignment: .leading, spacing: 7) {
            if state.requiresConfirmation(at: Date()) || windows.isEmpty {
                Label(state.health.errorMessage ?? "上次同步 · 等待更新", systemImage: "clock")
                    .font(.caption).foregroundStyle(PulseTheme.warmAmber)
            }
            ForEach(Array(windows.quotaRows.enumerated()), id: \.offset) { _, row in
                if row.count == 2 {
                    EqualCardPair {
                        quotaWindowTile(row[0])
                        quotaWindowTile(row[1])
                    }
                } else if let only = row.first {
                    quotaWindowTile(only)
                }
            }
            ResetCardsRow(state: state, online: appState.preferences.codexOnlineOptIn, expanded: expanded, toggle: {
                if expanded { ui.codexExpandedResets.remove(account.id) }
                else { ui.codexExpandedResets.insert(account.id) }
            })
            .padding(.horizontal, 6)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func providerQuotaCard(_ state: ProviderQuotaState) -> some View {
        let pid = state.provider
        let windows = state.displayWindows
        let pending = state.requiresConfirmation(at: Date()) && !windows.isEmpty
        return VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 8) {
                ProviderIconView(provider: pid, size: 19, colored: true)
                Text(pid.displayName).font(.headline)
                if let plan = state.windows.compactMap(\.planName).first {
                    Text(plan).font(.caption2.weight(.medium))
                        .padding(.horizontal, 7).padding(.vertical, 2)
                        .background(PulseTheme.insetSurface(for: colorScheme), in: Capsule())
                }
                Text(state.health.sourceLabel).font(.caption).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle).help(state.health.sourceLabel)
                Spacer(minLength: 6)
                Label(pending ? "待确认" : (windows.isEmpty && state.health.status == .normal ? "本地用量" : state.health.status.localizedLabel),
                      systemImage: pending ? "clock" : state.health.status.symbolName)
                    .font(.caption)
                    .foregroundStyle(state.health.status == .normal && !pending ? Color.secondary : PulseTheme.warmAmber)
                if let date = state.windows.map(\.capturedAt).max() ?? state.health.lastSuccessAt {
                    Text(date, style: .relative).font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary).help(date.formatted())
                }
                refreshQuotaButton(pid)
            }
            if pending || state.hasRefreshIssue {
                Text(state.health.errorMessage ?? (windows.isEmpty ? "等待连接" : "历史快照 · 等待刷新确认"))
                    .font(.caption).foregroundStyle(PulseTheme.warmAmber).textSelection(.enabled)
            }
            if windows.isEmpty {
                HStack(spacing: 12) {
                    if appState.hasValidData(for: pid) {
                        localUsageStats(pid)
                        usageLink(pid)
                    } else {
                        Text("暂无配额或用量记录").font(.caption).foregroundStyle(.secondary)
                        Spacer()
                    }
                    Button("设置数据源") { appState.settingsDestination = .sources; openSettings() }
                        .controlSize(.small)
                }
            } else if pid == .customCredits {
                GatewayRows(windows: windows, compact: false)
            } else {
                ForEach(Array(windows.quotaRows.enumerated()), id: \.offset) { _, row in
                    if row.count == 2 {
                        EqualCardPair {
                            quotaWindowTile(row[0])
                            quotaWindowTile(row[1])
                        }
                    } else if let only = row.first {
                        quotaWindowTile(only)
                    }
                }
                if pid == .codex || state.resetCardWindow != nil {
                    HStack(spacing: 12) {
                        ResetCardsRow(state: state, online: appState.preferences.codexOnlineOptIn,
                                      expanded: ui.showResetDetails, toggle: { ui.showResetDetails.toggle() })
                        if pid == .codex && state.resetCardWindow == nil {
                            Button("查询设置") { appState.settingsDestination = .sources; openSettings() }
                                .font(.caption).buttonStyle(.link)
                                .help(state.health.diagnosticsDetail ?? "在数据源中管理 Codex 只读查询")
                        }
                    }.padding(.horizontal, 6)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .bentoCard()
    }

    private func refreshQuotaButton(_ pid: ProviderID) -> some View {
        let busy = appState.refreshingProviders.contains(pid)
        return Button(busy ? "刷新中…" : "刷新") { Task { await appState.refreshProvider(pid) } }
            .controlSize(.small)
            .disabled(appState.isRefreshing || busy)
            .accessibilityLabel("刷新 \(pid.displayName)")
    }

    private func localUsageStats(_ pid: ProviderID) -> some View {
        let today = appState.todaySummary.byProvider[pid]
        let recent = appState.recent30dByProvider[pid]
        let unit = appState.preferences.tokenUnitStyle
        let currency = appState.preferences.currency
        let price = today?.estimateText(currency: currency, rate: appState.exchangeRates[currency]) ?? "—"
        return HStack(spacing: 10) {
            borderlessStat(value: today.map { PulseDateHelpers.formatCompactTokens($0.totalTokens, unitStyle: unit) } ?? "—", label: "今日 Token")
            Divider().opacity(0.4).frame(height: 30)
            borderlessStat(value: price, label: "今日 API")
            Divider().opacity(0.4).frame(height: 30)
            borderlessStat(value: recent.map { PulseDateHelpers.formatCompactTokens($0.tokens, unitStyle: unit) } ?? "—", label: recent.map { "近 30 天 · \($0.sessions) 个会话" } ?? "近 30 天无记录")
        }
    }

    private func usageLink(_ pid: ProviderID) -> some View {
        Button("查看用量 →") {
            appState.clearDrilldown()
            appState.selectedProviderFilter = pid
            ui.activePage = .overview
            Task { await appState.reloadReports(refreshData: false) }
        }.buttonStyle(.link).font(.caption)
    }

    private func meteredUsageCard(_ pid: ProviderID) -> some View {
        HStack(spacing: 18) {
            HStack(spacing: 8) {
                ProviderIconView(provider: pid, size: 19, colored: true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(pid.displayName).font(.headline)
                    Text("按量计费 · 本地用量").font(.caption).foregroundStyle(.secondary)
                }
            }.help(appState.quotaStates[pid]?.health.sourceLabel ?? pid.displayName)
            localUsageStats(pid)
            usageLink(pid)
            refreshQuotaButton(pid)
        }.bentoCard()
    }

    private func quotaWindowTile(_ w: QuotaWindowSnapshot) -> some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            quotaContent(w, now: context.date)
        }
    }

    private func quotaContent(_ w: QuotaWindowSnapshot, now: Date) -> some View {
        let remainingMode = appState.preferences.valueMode == .remaining
        let period = w.windowMinutes == 300 ? "5 小时" : (w.windowMinutes == 10_080 ? "周额度" : w.windowLabel)
        let title = w.poolId == "codex" && w.provider == .codex ? period : "\(w.displayPoolName) · \(period)"
        return VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(title).font(.callout.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.85).help(title)
                if let rem = w.remainingPercent {
                    let badge = PulseTheme.quotaStatusBadge(remainingPercent: rem, isAtRisk: appState.forecast(w, now: now) != nil)
                    Text(badge.text)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(badge.color)
                        .padding(.horizontal, 6).padding(.vertical, 1.5)
                        .background(badge.color.opacity(0.14), in: Capsule())
                }
                Spacer(minLength: 2)
                if let rem = w.remainingPercent {
                    let value = remainingMode ? rem : 100 - rem
                    HStack(alignment: .firstTextBaseline, spacing: 3) {
                        Text(quotaPercentage(value))
                            .font(.system(size: 23, weight: .bold, design: .rounded).monospacedDigit())
                            .foregroundStyle(UsagePalette.valueTint(usedPercent: 100 - rem))
                        Text(remainingMode ? "剩余" : "已用")
                            .font(.caption2).foregroundStyle(.secondary)
                    }.fixedSize()
                } else if let credit = w.creditsRemaining {
                    Text(String(format: "%.2f", credit))
                        .font(.system(size: 22, weight: .bold, design: .rounded).monospacedDigit())
                }
            }
            if let used = w.usedPercent {
                QuotaProgressTrack(
                    fraction: (remainingMode ? 100 - used : used) / 100,
                    target: w.expectedUsedFraction(at: now).map { remainingMode ? 1 - $0 : $0 },
                    tint: UsagePalette.progressTint(usedPercent: used)
                ).help("竖标表示按当前周期均匀消耗的参考进度")
            }
            HStack(spacing: 6) {
                if let reset = w.resetsAt {
                    if reset > now {
                        let cd = CompactCountdown.text(until: reset, from: now).map { "\($0) 后 · " } ?? ""
                        Label(cd + PulseDateHelpers.formatLocalClock(reset) + " 重置", systemImage: "clock")
                            .help(reset.formatted())
                    } else {
                        Label("已到重置时间，待确认", systemImage: "clock.arrow.circlepath")
                    }
                } else if w.usedPercent != nil {
                    Label("暂无重置时间", systemImage: "clock")
                }
                Spacer(minLength: 0)
                if let exhaust = appState.forecast(w, now: now), let reset = w.resetsAt, exhaust < reset {
                    Label("估算 \(CompactCountdown.text(until: exhaust, from: now) ?? "很快") 用完", systemImage: "hourglass")
                        .foregroundStyle(PulseTheme.warmAmber)
                } else if w.usedPercent == nil {
                    Text(PulseTheme.localizedQuotaSource(w.sourceKind))
                }
            }
            .lineLimit(1).minimumScaleFactor(0.85)
            .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            if let used = w.usedPercent, used > 0, used < 100, w.resetsAt != nil {
                if let pace = appState.pace(w, now: now) {
                    Text("近 \(Int(pace.span / 60)) 分钟 · \(pace.samples) 个样本 · \(pace.pointsPerHour.formatted(.number.precision(.fractionLength(1)))) 百分点/小时")
                        .font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                        .help("同一账号、额度池与周期，按首末采样之差估算。仅显示早于重置的预计用尽时间。")
                } else {
                    Text("暂无估算 · 需联网、近期有效样本和持续消耗")
                        .font(.caption2).foregroundStyle(.secondary)
                }
            }
        }
        .padding(.vertical, 11).padding(.horizontal, 13)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(PulseTheme.insetSurface(for: colorScheme), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .help(PulseTheme.localizedQuotaSource(w.sourceKind))
    }

    // MARK: - Page 3: 会话与项目 (TRUE Independent Split-Pane Master-Detail)

    private var sessionsSplitViewport: some View {
        let unit = appState.preferences.tokenUnitStyle
        let cur = appState.preferences.currency
        let rate = appState.exchangeRates[cur]
        let filtered = filteredSessions
        let selectedCompany = appState.selectedCompany ?? ui.sessionCompanyFilter
        var companies = appState.unfilteredRangeReport.companyShares().map(\.company)
        if let selectedCompany, !companies.contains(selectedCompany) { companies.insert(selectedCompany, at: 0) }
        let activeSession = filtered.first(where: { $0.id == ui.selectedSessionId }) ?? filtered.first

        return VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    TextField("搜索会话、项目、路径或模型…", text: $ui.sessionSearchQuery)
                        .textFieldStyle(.roundedBorder)
                        .frame(maxWidth: 320)

                    Spacer()

                    Picker("排序", selection: $ui.sessionSortMode) {
                        ForEach(SessionSortMode.allCases) { m in
                            Text(m.rawValue).tag(m)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 240)
                }

                SessionFilters(appState: appState, ui: ui, count: filtered.count)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        providerFilterChip(title: "全部工具", active: appState.selectedProviderFilter == nil, provider: nil) {
                            appState.selectedProviderFilter = nil
                            Task { await appState.reloadReports(refreshData: false) }
                        }
                        ForEach(appState.providersWithData) { pid in
                            providerFilterChip(title: pid.displayName, active: appState.selectedProviderFilter == pid, provider: pid) {
                                appState.selectedProviderFilter = (appState.selectedProviderFilter == pid) ? nil : pid
                                Task { await appState.reloadReports(refreshData: false) }
                            }
                        }

                        if !companies.isEmpty {
                            Divider().frame(height: 16).padding(.horizontal, 4)
                            filterChip(title: "全部公司", active: selectedCompany == nil, company: nil) {
                                ui.sessionCompanyFilter = nil
                                if appState.selectedCompany != nil {
                                    appState.selectedCompany = nil
                                    Task { await appState.reloadReports(refreshData: false) }
                                }
                            }
                            ForEach(companies) { c in
                                filterChip(title: c.displayName, active: selectedCompany == c, company: c) {
                                    ui.sessionCompanyFilter = selectedCompany == c ? nil : c
                                    if appState.selectedCompany != nil {
                                        appState.selectedCompany = nil
                                        Task { await appState.reloadReports(refreshData: false) }
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .bentoCard(padding: 12)

            if filtered.isEmpty {
                ContentUnavailableView(
                    "暂无匹配的会话",
                    systemImage: "magnifyingglass",
                    description: Text("请尝试调整搜索词、时间范围或工具/公司筛选条件。")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .bentoCard()
            } else {
                HStack(alignment: .top, spacing: 14) {
                    // Left: Independently scrollable session list
                    VStack(alignment: .leading, spacing: 0) {
                        HStack {
                            Text("会话列表（\(filtered.count)）")
                                .font(.subheadline.weight(.semibold))
                            Spacer()
                            Text("单击在右侧检视")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                        }
                        .padding(.horizontal, 12)
                        .padding(.top, 12)
                        .padding(.bottom, 8)
                        PulseHairline()

                        ScrollView(.vertical) {
                            LazyVStack(spacing: 0) {
                                ForEach(filtered) { s in
                                    let selected = activeSession?.id == s.id
                                    let hoverKey = "sess:\(s.id)"
                                    let isHovered = ui.hoveredRowID == hoverKey
                                    Button {
                                        ui.selectedSessionId = s.id
                                    } label: {
                                        HStack(spacing: 9) {
                                            ProviderIconView(provider: s.provider, size: 15, colored: true)
                                            VStack(alignment: .leading, spacing: 2.5) {
                                                HStack(spacing: 5) {
                                                    Text(s.projectDisplayName)
                                                        .font(.caption.weight(selected ? .semibold : .medium))
                                                        .lineLimit(1)
                                                    Spacer(minLength: 4)
                                                    Text(PulseDateHelpers.formatCompactTokens(s.totalTokens, unitStyle: unit))
                                                        .font(.caption.weight(.semibold).monospacedDigit())
                                                }
                                                HStack(spacing: 5) {
                                                    Text(s.primaryModel)
                                                        .font(.system(size: 10).monospaced())
                                                        .foregroundStyle(.secondary)
                                                        .lineLimit(1)
                                                        .truncationMode(.middle)
                                                    Spacer(minLength: 4)
                                                    Text(s.costLabel(currency: cur, rate: rate))
                                                        .font(.system(size: 10).monospacedDigit())
                                                        .foregroundStyle(.secondary)
                                                    Text("·")
                                                        .foregroundStyle(.quaternary)
                                                    Text(PulseDateHelpers.formatLocalClock(s.lastActive))
                                                        .font(.system(size: 10).monospacedDigit())
                                                        .foregroundStyle(.tertiary)
                                                }
                                            }
                                        }
                                        .padding(.vertical, 8.5)
                                        .padding(.horizontal, 10)
                                        .background(
                                            selected ? Color.accentColor.opacity(0.14) : (isHovered ? PulseTheme.hoverFill(for: colorScheme) : Color.clear),
                                            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        )
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 1)
                                    .onHover { hovering in
                                        if hovering { ui.hoveredRowID = hoverKey }
                                        else if ui.hoveredRowID == hoverKey { ui.hoveredRowID = nil }
                                    }
                                    .contextMenu {
                                        Button("在独立弹窗打开") { ui.inspectingSession = s }
                                        if let path = s.projectPath, !path.isEmpty {
                                            Button("在访达中显示") {
                                                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
                                            }
                                            Button("拷贝项目路径") {
                                                NSPasteboard.general.clearContents()
                                                NSPasteboard.general.setString(path, forType: .string)
                                                ui.statusBanner = "已拷贝项目路径"
                                            }
                                        }
                                        Button("拷贝会话 ID") {
                                            NSPasteboard.general.clearContents()
                                            NSPasteboard.general.setString(s.sessionId, forType: .string)
                                            ui.statusBanner = "已拷贝会话 ID"
                                        }
                                    }
                                    PulseHairline(horizontalInset: 12)
                                }
                            }
                            .padding(.vertical, 4)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .bentoCard(padding: 0)

                    // Right: Independently scrollable Inspector Panel (stays anchored!)
                    if let sess = activeSession {
                        ScrollView(.vertical) {
                            SessionInspectorPanel(
                                session: sess,
                                currency: cur,
                                exchangeRate: rate,
                                unitStyle: unit
                            ) { msg in
                                ui.statusBanner = msg
                            }
                        }
                        .frame(width: 380)
                        .frame(maxHeight: .infinity, alignment: .topLeading)
                    }
                }
            }
        }
    }

    private var filteredSessions: [SessionSummary] {
        let base = appState.activeReport.sessions.filter {
            $0.matches(model: ui.sessionModel, company: appState.selectedCompany ?? ui.sessionCompanyFilter, query: ui.sessionSearchQuery)
        }
        return base.sorted { a, b in
            switch ui.sessionSortMode {
            case .recent: a.lastActive > b.lastActive
            case .tokens: a.totalTokens > b.totalTokens
            case .cost: a.estimatedAPIEquivalentUSD > b.estimatedAPIEquivalentUSD
            }
        }
    }

    // MARK: - Page 4: 时段与热力图

    private var activityPage: some View {
        LazyVStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("按模型查看趋势").font(.headline)
                    zoomButton
                    Spacer()
                    Text(formattedRangeSubtitle).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
                UsageTrend(appState: appState, ui: ui, report: appState.activeReport)
            }.bentoCard()
            HeatmapAndCircadianView(appState: appState, ui: ui, embedsScrollView: false)
        }
    }

    private var costsPage: some View {
        let cur = appState.preferences.currency
        let rate = appState.exchangeRates[cur]
        let cost = appState.activeReport.cost

        return VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                costKPICard("API 估算", cost.estimateLabel(currency: cur, rate: rate, includeAPI: false), "按模型单价计算", "function", PulseTheme.costGreen)
                costKPICard("缓存已节省", PulseDateHelpers.formatCurrency(cost.cacheSavingsUSD, currency: cur, rateFromUSD: rate), String(format: "命中率 %.1f%%", appState.activeReport.cacheHitRate * 100), "bolt.circle", PulseTheme.cacheTeal)
                costKPICard("固定订阅月费", PulseDateHelpers.formatCurrency(cost.fixedSubscriptionMonthlyUSD, currency: cur, rateFromUSD: rate), "已启用订阅合计 / 月", "calendar", PulseTheme.sapphire)
                costKPICard("API 账单", cost.actualAPIBillUSD > 0 ? PulseDateHelpers.formatCurrency(cost.actualAPIBillUSD, currency: cur, rateFromUSD: rate) : "—", "实际扣费", "doc.text", .primary)
            }

            CostAnalysisContent(appState: appState, ui: ui, showHeaderSummary: false)
                .bentoCard()

            if !appState.activeReport.subscriptionROIs.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    Text("当前账期 · 已定价用量与月费对比")
                        .font(.headline)
                    ForEach(appState.activeReport.subscriptionROIs) { roi in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                ProviderIconView(provider: roi.provider, size: 15, colored: true)
                                Text("\(roi.provider.displayName) · \(roi.planName)").font(.subheadline.weight(.semibold))
                                Spacer()
                                Text(String(format: "%.1f× 月费", roi.roiMultiplier))
                                    .font(.headline.monospacedDigit())
                                    .foregroundStyle(roi.roiMultiplier >= 1.0 ? PulseTheme.emerald : PulseTheme.warmAmber)
                                Text(roi.savedUSD >= 0
                                    ? "高出 \(PulseDateHelpers.formatCurrency(roi.savedUSD, currency: cur, rateFromUSD: rate))"
                                    : "低于月费 \(PulseDateHelpers.formatCurrency(-roi.savedUSD, currency: cur, rateFromUSD: rate))")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                            ProgressView(value: roi.cycleProgress).tint(PulseTheme.cacheTeal)
                            HStack {
                                Text("本期 API \(PulseDateHelpers.formatCurrency(roi.cycleAPIEquivalentUSD, currency: cur, rateFromUSD: rate)) / 月费 \(PulseDateHelpers.formatCurrency(roi.monthlyFeeUSD, currency: cur, rateFromUSD: rate))")
                                Spacer()
                                Text("距续费还有 \(roi.daysRemaining) 天")
                            }
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 4)
                        PulseHairline()
                    }
                }
                .bentoCard()
            }

            let costProviders = appState.preferences.providerOrder.filter { pid in
                pid != .doubao && (appState.hasValidData(for: pid) || appState.subscriptions.contains { $0.provider == pid })
            }
            if !costProviders.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("固定订阅").help("月费与 API 估算分开统计")
                            .font(.headline)
                        Spacer()
                        Button("打开价格设置…", action: openSettings)
                            .controlSize(.small)
                    }
                    ForEach(costProviders) { pid in
                        SubscriptionRow(
                            provider: pid,
                            row: ui.subscriptionRow(for: pid, existing: appState.subscriptions.first { $0.provider == pid })
                        ) { updated in
                            Task {
                                let saved = await appState.saveSubscription(updated)
                                ui.statusBanner = saved ? "已保存 \(pid.displayName) 订阅配置" : "保存失败，请检查数据库状态"
                            }
                        }
                    }
                }
                .bentoCard()
            }
        }
    }

    private func costKPICard(_ title: String, _ value: String, _ sub: String, _ symbol: String, _ tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(title, systemImage: symbol)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.system(size: 22, weight: .bold, design: .rounded).monospacedDigit())
                .foregroundStyle(tint)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Text(sub)
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .bentoCard(padding: 15)
    }

    // MARK: - Page 6: 洞察与诊断

    private var insightsPage: some View {
        LazyVStack(alignment: .leading, spacing: 14) {
            HStack {
                Picker("子视图", selection: $ui.insightsSubTab) {
                    ForEach(InsightsSubTab.allCases) { tab in
                        Text(tab.rawValue).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 300)
                Spacer()
            }

            switch ui.insightsSubTab {
            case .insights:
                insightsContent
            case .storage:
                LocalStorageView(appState: appState, ui: ui, embedsScrollView: false)
            case .diagnostics:
                diagnosticsContent
            }
        }
    }

    private var insightsContent: some View {
        let unit = appState.preferences.tokenUnitStyle
        let cur = appState.preferences.currency
        let rate = appState.exchangeRates[cur]
        let companies = appState.activeReport.companyShares()

        return LazyVStack(alignment: .leading, spacing: 14) {
            if !companies.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    Text("按模型公司汇总（跨工具合并）")
                        .font(.headline)
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 200), spacing: 10)], spacing: 10) {
                        ForEach(companies) { g in
                            VStack(alignment: .leading, spacing: 6) {
                                HStack(spacing: 6) {
                                    CompanyIconView(company: g.company, size: 16)
                                    Text(g.company.displayName).font(.subheadline.weight(.semibold))
                                    Spacer()
                                    Text(String(format: "%.1f%%", g.share * 100))
                                        .font(.caption.monospacedDigit().weight(.bold))
                                        .foregroundStyle(PulseTheme.companyColor(g.company))
                                }
                                Text(PulseDateHelpers.formatCompactTokens(g.totalTokens, unitStyle: unit))
                                    .font(.title3.weight(.bold).monospacedDigit())
                                HStack {
                                    Text("命中 \(String(format: "%.1f%%", g.cacheHitRate * 100))")
                                    Spacer()
                                    Text(PulseDateHelpers.formatCurrency(g.estimatedUSD, currency: cur, rateFromUSD: rate))
                                }
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                            }
                            .padding(12)
                            .background(PulseTheme.insetSurface(for: colorScheme), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        }
                    }
                }
                .bentoCard()
            }

            VStack(alignment: .leading, spacing: 10) {
                Text("跨维度对比分析表")
                    .font(.headline)
                UsageComparisonTable(appState: appState, ui: ui)
            }
            .bentoCard()

            InsightsDashboardView(appState: appState, ui: ui, embedsScrollView: false)
        }
    }

    private var diagnosticsContent: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 12) {
                    Text("SQLite 与数据维护").font(.headline)
                    Spacer()
                    Button("同步 OpenRouter 定价") {
                        Task {
                            await appState.syncOpenRouterPricing()
                            ui.statusBanner = "已更新 OpenRouter 参考模型定价"
                        }
                    }
                    Button("同步实时汇率") {
                        Task {
                            await appState.syncExchangeRates()
                            ui.statusBanner = "已更新实时汇率"
                        }
                    }
                    Button("清除 Pulse 统计…", role: .destructive) {
                        ui.showClearConfirm = true
                    }
                }
                .controlSize(.small)

                HStack(spacing: 20) {
                    Label("事件数：\(appState.dbEventCount)", systemImage: "cylinder.split.1x2")
                    Label("文件游标：\(appState.dbCursorCount)", systemImage: "doc.text.magnifyingglass")
                    Label("定价覆盖：\(String(format: "%.1f%%", appState.activeReport.cost.coverageRatio * 100))", systemImage: "tag")
                }
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
            }
            .bentoCard()

            VStack(alignment: .leading, spacing: 8) {
                Text("平台数据源健康状态").font(.headline)
                let activeProviders = appState.preferences.providerOrder.filter { pid in
                    pid != .doubao && (appState.hasValidData(for: pid) || (appState.quotaStates[pid]?.health.status ?? .disconnected) != .disconnected)
                }
                let inactiveProviders = appState.preferences.providerOrder.filter { pid in
                    pid != .doubao && !activeProviders.contains(pid)
                }
                LazyVStack(spacing: 0) {
                    ForEach(activeProviders) { pid in
                        if let state = appState.quotaStates[pid] {
                            diagnosticRow(pid: pid, state: state)
                        }
                    }
                    if !inactiveProviders.isEmpty {
                        DisclosureGroup("未检测到数据的其他平台（\(inactiveProviders.count)）", isExpanded: $ui.showInactiveDiagnostics) {
                            LazyVStack(spacing: 0) {
                                ForEach(inactiveProviders) { pid in
                                    if let state = appState.quotaStates[pid] {
                                        diagnosticRow(pid: pid, state: state)
                                    }
                                }
                            }
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.top, 6)
                    }
                }
            }
            .bentoCard()

            VStack(alignment: .leading, spacing: 8) {
                Text("联网目标服务与用途清单（透明声明）").font(.headline)
                ForEach(NetworkDisclosures.all) { item in
                    HStack(alignment: .top, spacing: 10) {
                        Text(item.provider.displayName)
                            .font(.caption.weight(.semibold))
                            .frame(width: 100, alignment: .leading)
                        Text(item.endpoint)
                            .font(.caption.monospaced())
                            .frame(width: 290, alignment: .leading)
                        Text(item.purpose)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text(item.nature)
                            .font(.caption2)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(PulseTheme.insetSurface(for: colorScheme), in: Capsule())
                    }
                    .padding(.vertical, 4)
                    PulseHairline()
                }
            }
            .bentoCard()
        }
    }

    @ViewBuilder
    private func diagnosticRow(pid: ProviderID, state: ProviderQuotaState) -> some View {
        HStack {
            HStack(spacing: 5) {
                ProviderIconView(provider: pid, size: 13, colored: true)
                Text(pid.displayName).font(.caption.weight(.medium))
            }
            .frame(width: 130, alignment: .leading)
            Label(state.health.status.localizedLabel, systemImage: state.health.status.symbolName)
                .font(.caption2)
                .frame(width: 84, alignment: .leading)
            Text(state.health.sourceLabel)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .frame(width: 160, alignment: .leading)
            Text(state.health.errorMessage ?? state.health.diagnosticsDetail ?? "运行正常")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(2)
            Spacer()
        }
        .padding(.vertical, 6)
        PulseHairline()
    }

    // MARK: - Shared Controls & Helpers

    private var rangeControlBar: some View {
        HStack(spacing: 2) {
            rangeButton(title: "今天", preset: .today)
            rangeButton(title: "7 天", preset: .days7)
            rangeButton(title: "30 天", preset: .days30)
            rangeButton(title: "90 天", preset: .days90)
            rangeButton(title: "全部", preset: .all)
            Divider().frame(height: 16).padding(.horizontal, 3)

            Button {
                ui.prepareRange(appState)
                ui.showCustomRangePopover.toggle()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "calendar")
                        .font(.system(size: 10))
                    Text(shortDateRangePillTitle)
                        .monospacedDigit()
                }
                .font(.callout.weight(appState.selectedRangePreset == .custom ? .semibold : .medium))
                .foregroundStyle(appState.selectedRangePreset == .custom ? Color.primary : Color.secondary)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(
                    appState.selectedRangePreset == .custom ? Color(nsColor: .controlColor) : Color.clear,
                    in: Capsule()
                )
            }
            .buttonStyle(.plain)
            .popover(isPresented: $ui.showCustomRangePopover, arrowEdge: .bottom) {
                customRangePopoverContent
            }
            .help("点击打开自定义日期与快捷区间")
        }
        .padding(2)
    }

    private func rangeButton(title: String, preset: TimeRangePreset) -> some View {
        let active = appState.selectedRangePreset == preset
        return Button {
            guard appState.selectedRangePreset != preset || appState.selectedBucketId != nil else { return }
            appState.selectedRangePreset = preset
            appState.selectedBucketId = nil
            Task { await appState.reloadReports(refreshData: false) }
        } label: {
            Text(title)
                .font(.callout.weight(active ? .semibold : .medium))
                .foregroundStyle(active ? Color.primary : Color.secondary)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(active ? Color(nsColor: .controlColor) : Color.clear, in: Capsule())
        }
        .buttonStyle(.plain)
    }

    private var customRangePopoverContent: some View {
        let now = Date()
        return VStack(alignment: .leading, spacing: 12) {
            RangeEditor(appState: appState, ui: ui) { ui.showCustomRangePopover = false }
            PulseHairline()

            VStack(alignment: .leading, spacing: 6) {
                Text("快捷区间")
                    .font(.caption2)
                    .foregroundStyle(.secondary)

                LazyVGrid(columns: [GridItem(.adaptive(minimum: 64), spacing: 6)], spacing: 6) {
                    quickRangeChip("24h") {
                        appState.selectedRangePreset = .hours24
                        appState.selectedBucketId = nil
                        ui.showCustomRangePopover = false
                        Task { await appState.reloadReports(refreshData: false) }
                    }
                    quickRangeChip("本周") {
                        let cal = Calendar.current
                        let today = cal.startOfDay(for: now)
                        let offset = (cal.component(.weekday, from: today) + 5) % 7
                        applyCustomRange(start: cal.date(byAdding: .day, value: -offset, to: today) ?? today, end: today)
                    }
                    quickRangeChip("本月") {
                        let cal = Calendar.current
                        let today = cal.startOfDay(for: now)
                        let start = cal.date(from: cal.dateComponents([.year, .month], from: today)) ?? today
                        applyCustomRange(start: start, end: today)
                    }
                    quickRangeChip("上月") {
                        let cal = Calendar.current
                        let today = cal.startOfDay(for: now)
                        let thisStart = cal.date(from: cal.dateComponents([.year, .month], from: today)) ?? today
                        let prevStart = cal.date(byAdding: .month, value: -1, to: thisStart) ?? today
                        let prevEnd = cal.date(byAdding: .day, value: -1, to: thisStart) ?? today
                        applyCustomRange(start: prevStart, end: prevEnd)
                    }
                    quickRangeChip("近 14 天") {
                        let cal = Calendar.current
                        let today = cal.startOfDay(for: now)
                        applyCustomRange(start: cal.date(byAdding: .day, value: -13, to: today) ?? today, end: today)
                    }
                    quickRangeChip("近 90 天") {
                        appState.selectedRangePreset = .days90
                        appState.selectedBucketId = nil
                        ui.showCustomRangePopover = false
                        Task { await appState.reloadReports(refreshData: false) }
                    }
                    quickRangeChip("今年") {
                        let cal = Calendar.current
                        let today = cal.startOfDay(for: now)
                        let start = cal.date(from: DateComponents(year: cal.component(.year, from: today), month: 1, day: 1)) ?? today
                        applyCustomRange(start: start, end: today)
                    }
                }
            }
        }
        .padding(14)
        .frame(width: 390)
    }

    private func quickRangeChip(_ title: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .buttonStyle(.bordered)
            .controlSize(.small)
    }

    private func providerFilterChip(title: String, active: Bool, provider: ProviderID?, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let provider {
                    ProviderIconView(provider: provider, size: 12, colored: true)
                }
                Text(title).font(.caption.weight(active ? .semibold : .regular))
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(active ? Color.accentColor.opacity(0.18) : PulseTheme.insetSurface(for: colorScheme), in: Capsule())
            .foregroundStyle(active ? Color.accentColor : Color.primary)
        }
        .buttonStyle(.plain)
    }

    private func filterChip(title: String, active: Bool, company: ModelCompany?, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let company {
                    CompanyIconView(company: company, size: 12)
                }
                Text(title).font(.caption.weight(active ? .semibold : .regular))
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(active ? Color.accentColor.opacity(0.18) : PulseTheme.insetSurface(for: colorScheme), in: Capsule())
            .foregroundStyle(active ? Color.accentColor : Color.primary)
        }
        .buttonStyle(.plain)
    }

    private var localUTCOffsetString: String {
        let secs = TimeZone.current.secondsFromGMT()
        let sign = secs >= 0 ? "+" : "-"
        let absSecs = abs(secs)
        return String(format: "UTC%@%02d:%02d", sign, absSecs / 3600, (absSecs % 3600) / 60)
    }

    private var shortDateRangePillTitle: String {
        if appState.selectedRangePreset == .custom { return "自定义时段" }
        if appState.selectedRangePreset == .all { return "全部记录" }
        if appState.selectedRangePreset == .hours24 { return "过去 24 小时" }
        let range = PulseDateHelpers.dateRange(
            for: appState.selectedRangePreset,
            customStart: appState.customStartDate,
            customEnd: appState.customEndDate, exclusiveEnd: true
        )
        let df = DateFormatter()
        df.dateFormat = Calendar.current.isDate(range.start, equalTo: range.end.addingTimeInterval(-1), toGranularity: .year) ? "M月d日" : "yy/M/d"
        let endInclusive = Calendar.current.date(byAdding: .day, value: -1, to: range.end) ?? range.end
        if Calendar.current.isDate(range.start, inSameDayAs: max(range.start, endInclusive)) {
            return df.string(from: range.start)
        }
        return "\(df.string(from: range.start)) — \(df.string(from: max(range.start, endInclusive)))"
    }

    private var formattedRangeSubtitle: String {
        if appState.selectedRangePreset == .custom { return intervalLabel(appState.reportRange.start, appState.reportRange.end) }
        if appState.selectedRangePreset == .all { return appState.lifetimeStats.firstUsedDay.map { "自 \($0) 起" } ?? "全部记录" }
        if appState.selectedRangePreset == .hours24 { return "过去 24 小时" }
        let range = PulseDateHelpers.dateRange(
            for: appState.selectedRangePreset,
            customStart: appState.customStartDate,
            customEnd: appState.customEndDate, exclusiveEnd: true
        )
        let df = DateFormatter()
        df.dateFormat = "yyyy-MM-dd"
        let endInclusive = Calendar.current.date(byAdding: .day, value: -1, to: range.end) ?? range.end
        if Calendar.current.isDate(range.start, inSameDayAs: endInclusive) { return df.string(from: range.start) }
        return "\(df.string(from: range.start)) — \(df.string(from: max(range.start, endInclusive)))"
    }

    private func applyCustomRange(start: Date, end: Date) {
        appState.customStartDate = start
        appState.customEndDate = Calendar.current.dateInterval(of: .day, for: end)?.end ?? end
        appState.selectedRangePreset = .custom
        appState.selectedBucketId = nil
        ui.showCustomRangePopover = false
        Task { await appState.reloadReports(refreshData: false) }
    }

    private func formatCompactCount(_ n: Int) -> String {
        if n >= 1_000_000 { return String(format: "%.1fM", Double(n) / 1_000_000.0) }
        if n >= 1_000 { return String(format: "%.1fK", Double(n) / 1_000.0) }
        return "\(n)"
    }

    private var discoveredProjectPaths: [String] {
        var paths = Set<String>()
        for p in appState.activeReport.projects where !p.isUnclassified { paths.formUnion(p.paths) }
        for g in appState.projectGroups { paths.formUnion(g.paths) }
        return paths.sorted()
    }

    private func serviceColor(_ status: UpstreamServiceHealth) -> Color {
        switch status {
        case .operational: PulseTheme.emerald
        case .degraded: PulseTheme.warmAmber
        case .outage: PulseTheme.coralRose
        case .maintenance: PulseTheme.sapphire
        case .unknown: PulseTheme.coolSlate
        }
    }

    private func exportFile(_ format: ExportFormat) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "pulse-export-\(PulseDateHelpers.localDayString(from: Date())).\(format.rawValue)"
        panel.allowedContentTypes = format == .json ? [.json] : [.commaSeparatedText]
        if panel.runModal() == .OK, let url = panel.url {
            Task {
                do {
                    let sessionIDs = ui.activePage == .sessions ? Set(filteredSessions.map(\.id)) : nil
                    try await appState.exportData(format: format, to: url, sessionIDs: sessionIDs)
                    ui.statusBanner = "已导出至 \(url.lastPathComponent)"
                } catch {
                    ui.statusBanner = "导出失败 · \(error.localizedDescription)"
                }
            }
        }
    }
}

// MARK: - Supporting Sheets & Rows

private struct ProjectDetailSheet: View {
    let project: ProjectSummary
    var inspectSessions: () -> Void
    let periodTotalTokens: Int64
    let currency: CurrencyCode
    let exchangeRate: Double?
    let unitStyle: TokenUnitStyle
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(project.displayName).font(.headline)
                    if let first = project.paths.first {
                        Text(first).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    }
                }
                Spacer()
                Button("查看项目会话", action: inspectSessions).buttonStyle(.borderedProminent)
                Button("完成") { dismiss() }.keyboardShortcut(.cancelAction)
            }

            HStack(spacing: 10) {
                stat("总 Token", PulseDateHelpers.formatCompactTokens(project.totalTokens, unitStyle: unitStyle))
                stat("周期占比", String(format: "%.1f%%", periodTotalTokens > 0 ? (Double(project.totalTokens) / Double(periodTotalTokens) * 100) : 0))
                stat("会话 / 活跃天", "\(project.sessionCount) / \(project.activeDays)")
                stat("API", project.costLabel(currency: currency, rate: exchangeRate))
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Token 构成分布").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                let total = max(1, project.freshInputTokens + project.cachedInputTokens + project.cacheWriteTokens + project.outputTokens + project.reasoningTokens)
                GeometryReader { geo in
                    HStack(spacing: 1.5) {
                        barSegment(geo.size.width, project.freshInputTokens, total, PulseTheme.sapphire)
                        barSegment(geo.size.width, project.cachedInputTokens, total, PulseTheme.oceanTeal)
                        barSegment(geo.size.width, project.cacheWriteTokens, total, PulseTheme.softViolet)
                        barSegment(geo.size.width, project.outputTokens, total, PulseTheme.warmAmber)
                        barSegment(geo.size.width, project.reasoningTokens, total, PulseTheme.coralRose)
                    }
                }
                .frame(height: 11)
                .clipShape(Capsule())

                HStack(spacing: 14) {
                    legend("新输入", project.freshInputTokens, PulseTheme.sapphire)
                    legend("缓存读", project.cachedInputTokens, PulseTheme.oceanTeal)
                    legend("缓存写", project.cacheWriteTokens, PulseTheme.softViolet)
                    legend("输出", project.outputTokens, PulseTheme.warmAmber)
                    legend("推理", project.reasoningTokens, PulseTheme.coralRose)
                }
                .font(.caption2)
            }
        }
        .padding(20)
        .frame(width: 560)
    }

    private func stat(_ t: String, _ v: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(t).font(.caption2).foregroundStyle(.secondary)
            Text(v).font(.headline.monospacedDigit())
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(PulseTheme.insetSurface(for: colorScheme), in: RoundedRectangle(cornerRadius: 10))
    }

    private func barSegment(_ w: CGFloat, _ val: Int64, _ total: Int64, _ color: Color) -> some View {
        let frac = CGFloat(val) / CGFloat(total)
        return val > 0 ? AnyView(Rectangle().fill(color).frame(width: max(2, w * frac))) : AnyView(EmptyView())
    }

    private func legend(_ label: String, _ val: Int64, _ color: Color) -> some View {
        HStack(spacing: 4) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text("\(label) \(PulseDateHelpers.formatCompactTokens(val, unitStyle: unitStyle))").monospacedDigit()
        }
    }
}

@MainActor
@Observable
final class SubscriptionRowState {
    var enabled: Bool
    var planName: String
    var billingDay: Int
    var amountText: String
    var currency: CurrencyCode
    init(existing: SubscriptionConfig?) {
        self.enabled = existing?.enabled ?? false
        self.planName = existing?.planName ?? "Plus"
        self.billingDay = existing?.billingDay ?? 1
        self.amountText = existing.map { String(format: "%.2f", $0.monthlyAmount) } ?? "20"
        self.currency = existing?.currency ?? .USD
    }
}

private struct SubscriptionRow: View {
    let provider: ProviderID
    @Bindable var row: SubscriptionRowState
    let onSave: (SubscriptionConfig) -> Void

    var body: some View {
        HStack(spacing: 10) {
            Toggle(isOn: $row.enabled) {
                HStack(spacing: 6) {
                    ProviderIconView(provider: provider, size: 14, colored: true)
                    Text(provider.displayName)
                }
            }
            .frame(width: 150, alignment: .leading)
            TextField("方案名称", text: $row.planName)
                .textFieldStyle(.roundedBorder)
                .frame(width: 120)
            TextField("月费", text: $row.amountText)
                .textFieldStyle(.roundedBorder)
                .frame(width: 80)
            Picker("", selection: $row.currency) {
                ForEach(CurrencyCode.allCases) { c in Text(c.rawValue).tag(c) }
            }
            .frame(width: 80)
            Spacer()
            Stepper("每月 \(row.billingDay) 日", value: $row.billingDay, in: 1...31)
                .fixedSize().help("当月没有该日期时使用月末最后一天")
            Button("保存") {
                guard let amount = Double(row.amountText), amount.isFinite, amount >= 0 else { return }
                onSave(SubscriptionConfig(
                    provider: provider,
                    planName: row.planName,
                    monthlyAmount: amount,
                    currency: row.currency,
                    billingDay: row.billingDay,
                    enabled: row.enabled
                ))
            }
            .disabled(!(Double(row.amountText).map { $0.isFinite && $0 >= 0 } ?? false))
        }
    }
}

@MainActor
@Observable
final class GroupEditorState {
    var name: String
    var selectedPaths: Set<String>
    var filter: String = ""
    init(existing: ProjectGroup?) {
        self.name = existing?.displayName ?? ""
        self.selectedPaths = Set(existing?.paths ?? [])
    }
}

private struct ProjectGroupEditorSheet: View {
    let existing: ProjectGroup?
    let availablePaths: [String]
    @Bindable var editor: GroupEditorState
    let onSave: (ProjectGroup) -> Void

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(existing == nil ? "新建项目归并" : "编辑项目归并")
                .font(.headline)

            TextField("逻辑项目名称（如 APEX44）", text: $editor.name)
                .textFieldStyle(.roundedBorder)

            TextField("筛选目录路径…", text: $editor.filter)
                .textFieldStyle(.roundedBorder)

            List(filteredPaths, id: \.self) { path in
                Toggle(isOn: Binding(
                    get: { editor.selectedPaths.contains(path) },
                    set: { checked in
                        if checked { editor.selectedPaths.insert(path) } else { editor.selectedPaths.remove(path) }
                    }
                )) {
                    Text(path)
                        .font(.caption.monospaced())
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            .frame(height: 240)

            HStack {
                Text("已选 \(editor.selectedPaths.count) 个目录")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("取消") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("保存") {
                    let group = ProjectGroup(
                        id: existing?.id ?? UUID().uuidString,
                        displayName: editor.name.trimmingCharacters(in: .whitespacesAndNewlines),
                        paths: editor.selectedPaths.sorted(),
                        createdAt: existing?.createdAt ?? Date()
                    )
                    onSave(group)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(editor.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || editor.selectedPaths.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 520)
    }

    private var filteredPaths: [String] {
        let q = editor.filter.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return availablePaths }
        return availablePaths.filter { $0.lowercased().contains(q) }
    }
}

@MainActor extension View {
    private var detailPageSize: Int { 10 }

    func detailSlice<T>(_ rows: [T], page: Int) -> ArraySlice<T> {
        let active = min(max(page, 0), max(0, rows.count - 1) / detailPageSize)
        return rows.dropFirst(active * detailPageSize).prefix(detailPageSize)
    }

    @ViewBuilder func detailPager(_ count: Int, page: Binding<Int>) -> some View {
        if count > detailPageSize {
            let last = (count - 1) / detailPageSize
            let current = min(last, max(0, page.wrappedValue))
            HStack(spacing: 12) {
                Text("第 \(current * detailPageSize + 1)–\(min(count, (current + 1) * detailPageSize)) 条，共 \(count) 条")
                    .foregroundStyle(.secondary)
                Spacer()
                Button { page.wrappedValue = 0 } label: { Image(systemName: "chevron.left.2") }
                    .disabled(current == 0).help("第一页")
                Button { page.wrappedValue = current - 1 } label: { Image(systemName: "chevron.left") }
                    .disabled(current == 0).help("上一页")
                Text("\(current + 1) / \(last + 1)").monospacedDigit()
                Button { page.wrappedValue = current + 1 } label: { Image(systemName: "chevron.right") }
                    .disabled(current == last).help("下一页")
                Button { page.wrappedValue = last } label: { Image(systemName: "chevron.right.2") }
                    .disabled(current == last).help("最后一页")
            }
            .font(.caption)
            .buttonStyle(.borderless)
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
        }
    }
}
