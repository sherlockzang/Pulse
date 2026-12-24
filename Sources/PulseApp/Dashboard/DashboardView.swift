import AppKit
import PulseCore
import PulseMacServices
import SwiftUI

enum DashboardPage: String, CaseIterable, Identifiable {
    case overview = "总览"
    case quotas = "实时配额"
    case sessions = "会话与项目"
    case activity = "时段与热力图"
    case costs = "成本与订阅"
    case insights = "洞察与诊断"
    case recap = "使用回顾"

    var id: String { rawValue }

    var symbolName: String {
        switch self {
        case .overview: "square.grid.2x2"
        case .quotas: "gauge.with.dots.needle.67percent"
        case .sessions: "bubble.left.and.text.bubble.right"
        case .activity: "calendar"
        case .costs: "dollarsign.circle"
        case .insights: "waveform.path.ecg"
        case .recap: "clock.arrow.trianglehead.counterclockwise.rotate.90"
        }
    }

    var title: String { Localization.text(rawValue) }
}

enum HeroGroupMode: String, CaseIterable, Identifiable {
    case byTool = "按工具"
    case byCompany = "按公司"

    var id: String { rawValue }
    var title: String { Localization.text(rawValue) }
}

enum AnalysisGroupMode: String, CaseIterable, Identifiable {
    case company = "按公司"
    case tool = "按工具"
    case model = "按模型"

    var id: String { rawValue }
    var title: String { Localization.text(rawValue) }
}

enum LowerDetailTab: String, CaseIterable, Identifiable {
    case daily = "每日细目"
    case models = "模型明细"
    case projects = "项目用量"
    case comparison = "对比分析"

    var id: String { rawValue }
    var title: String { Localization.text(rawValue) }
}

enum InsightsSubTab: String, CaseIterable, Identifiable {
    case insights = "深度洞察"
    case storage = "本地存储"
    case diagnostics = "数据与诊断"

    var id: String { rawValue }
    var title: String { Localization.text(rawValue) }
}

@MainActor
@Observable
final class DashboardUIState {
    var activePage: DashboardPage = .overview
    var sidebarHidden = UserDefaults.standard.bool(forKey: "dashboard.sidebarHidden") {
        didSet { UserDefaults.standard.set(sidebarHidden, forKey: "dashboard.sidebarHidden") }
    }
    /// Only these pages have something to inspect. Each remembers whether its inspector is open.
    static let inspectorPages: Set<DashboardPage> = [.overview, .sessions]
    private var openInspectors: Set<DashboardPage> = [.sessions]
    var showInspector: Bool {
        get { openInspectors.contains(activePage) && Self.inspectorPages.contains(activePage) }
        set { if newValue { openInspectors.insert(activePage) } else { openInspectors.remove(activePage) } }
    }
    var showResetDetails = false
    var codexExpandedResets: Set<String> = []
    var requestModelList = false

    func resetPagination() {
        selectedDailyId = nil
        selectedModelId = nil
        selectedProjectId = nil
    }

    func toggleSidebar() { sidebarHidden.toggle() }

    var heroGroupMode: HeroGroupMode = .byTool
    var expandedCardKey: String? = nil
    var expandedOverviewModelKeys: Set<String> = []
    func modelExpansion(_ key: String) -> Binding<Bool> {
        Binding(get: { self.expandedOverviewModelKeys.contains(key) }, set: { show in
            if show { self.expandedOverviewModelKeys.insert(key) }
            else { self.expandedOverviewModelKeys.remove(key) }
        })
    }
    var showAllDrawerModels = false
    var showCostAnalysisSheet = false
    var costSheetGroupMode: HeroGroupMode = .byCompany
    var expandedCostModelKeys: Set<String> = []

    var lowerTab: LowerDetailTab = .daily
    var selectedDailyId: String? = nil
    var dailySortOrder: [KeyPathComparator<DailyTableRow>] = [KeyPathComparator(\.startDate, order: .reverse)]
    var selectedModelId: String? = nil
    var modelSortOrder: [KeyPathComparator<ModelTableRow>] = [KeyPathComparator(\.totalTokens, order: .reverse)]
    var selectedProjectId: String? = nil
    var projectSortOrder: [KeyPathComparator<ProjectTableRow>] = [KeyPathComparator(\.totalTokens, order: .reverse)]
    var selectedComparisonId: String? = nil
    var comparisonSortOrder: [KeyPathComparator<ComparisonRow>] = [KeyPathComparator(\.tokens, order: .reverse)]
    var selectedEffortId: String? = nil
    var effortSortOrder: [KeyPathComparator<EffortTableRow>] = [KeyPathComparator(\.totalTokens, order: .reverse)]
    var selectedStorageId: String? = nil
    var storageSortOrder: [KeyPathComparator<StorageTableRow>] = [KeyPathComparator(\.bytes, order: .reverse)]

    var insightsSubTab: InsightsSubTab = .insights
    let recap = RecapState()
    let simulation = SimulationState()
    var requestSimulator = false
    var showsCustomizer = false
    /// Shows the tables on the overview although the user hid them, because something led there.
    var showsHiddenDetails = false

    var analysisGroupMode: AnalysisGroupMode = .company
    var analysisShowCache = true

    func openSessions() {
        sessionSearchQuery = ""
        sessionModel = nil
        sessionCompanyFilter = nil
        sessionFlag = nil
        selectedSessionId = nil
        activePage = .sessions
        showInspector = true
    }

    var sessionModel: String?
    var projectLimit = 0
    let trendDetail = TrendDetailState()
    let dayDetail = DayDetailState()
    var showTrend = false
    var showDay = false
    var sessionSearchQuery: String = ""
    var sessionFlag: SessionFlag?
    var sessionColumns = TableColumnCustomization<SessionTableRow>()
    var sessionCompanyFilter: ModelCompany? = nil
    var selectedSessionId: String? = nil
    var sessionSortOrder: [KeyPathComparator<SessionTableRow>] = [KeyPathComparator(\.lastActive, order: .reverse)]
    var inspectingSession: SessionSummary? = nil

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
    var statusBanner: StatusNote?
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
struct EqualCardPair: Layout {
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
    static let minimumSize = CGSize(width: 1120, height: 660)

    var body: some View {
        NavigationSplitView(columnVisibility: Binding(
            get: { ui.sidebarHidden ? .detailOnly : .all },
            set: { ui.sidebarHidden = $0 == .detailOnly }
        )) {
            sidebarContent
                .navigationSplitViewColumnWidth(min: 190, ideal: 214, max: 280)
        } detail: {
            pageContent
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .navigationTitle(ui.activePage.title)
                .toolbar { dashboardToolbar }
                .inspector(isPresented: $ui.showInspector) {
                    inspectorContent
                        .inspectorColumnWidth(min: 280, ideal: 320, max: 400)
                }
        }
        .frame(minWidth: Self.minimumSize.width, minHeight: Self.minimumSize.height)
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
                scan: appState.sessionScan,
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
        .confirmationDialog(L("确认清除全部 Pulse 历史统计与缓存？"), isPresented: $ui.showClearConfirm, titleVisibility: .visible) {
            Button(L("清除 Pulse 数据"), role: .destructive) {
                Task {
                    if await appState.clearAllPulseData() { ui.statusBanner = StatusNote(L("已清除 Pulse 的本地数据。")) }
                }
            }
            Button(L("取消"), role: .cancel) {}
        } message: {
            Text(L("将删除 Pulse 保存的用量与额度历史、自定义价格、项目分组和订阅，无法撤销。各工具自己的日志不受影响，仍在本机的日志会在下次同步时重新读取。"))
        }
    }

    // MARK: - Native Toolbar

    @ToolbarContentBuilder
    var dashboardToolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .principal) {
            if ui.activePage == .recap {
                EmptyView()
            } else if ui.activePage == .quotas {
                Picker(L("显示口径"), selection: Binding(
                    get: { appState.preferences.valueMode },
                    set: { appState.preferences.valueMode = $0 }
                )) {
                    Text(L("剩余")).tag(UsageValueMode.remaining)
                    Text(L("已用")).tag(UsageValueMode.used)
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .fixedSize()
            } else {
                rangePresetPicker
                customRangeToolbarButton
            }
        }

        ToolbarSpacer(.flexible)

        ToolbarItemGroup(placement: .primaryAction) {
            if ui.activePage == .overview {
                Button(L("自定义总览"), systemImage: "slider.horizontal.3") { ui.showsCustomizer.toggle() }
                    .help(L("选择总览显示哪些模块，以及它们的顺序和宽度"))
                    .popover(isPresented: $ui.showsCustomizer, arrowEdge: .bottom) { OverviewCustomizer(preferences: appState.preferences) }
            }

            Button(appState.preferences.currency.rawValue) { appState.preferences.toggleCurrency() }
                .help(L("在美元和 \(appState.preferences.localCurrency.rawValue) 之间切换 (⇧⌘C)"))

            Button(L("刷新"), systemImage: "arrow.clockwise") {
                Task { await appState.refreshAll(force: true) }
            }
            .keyboardShortcut("r", modifiers: .command)
            .disabled(appState.isRefreshing)
            .help(L("刷新数据 (⌘R)"))

            if ui.activePage != .quotas, ui.activePage != .recap {
                Menu(L("导出"), systemImage: "square.and.arrow.up") {
                    Button(L("导出 JSON…")) { exportFile(.json) }
                    Button(L("导出 CSV…")) { exportFile(.csv) }
                }
                .help(L("导出当前范围数据"))
            }

            Button(L("设置"), systemImage: "gearshape", action: openSettings)
                .keyboardShortcut(",", modifiers: .command)
                .help(L("打开设置 (⌘,)"))

            Button(L("检查器"), systemImage: "sidebar.right") {
                ui.showInspector.toggle()
            }
            .keyboardShortcut("i", modifiers: [.option, .command])
            .disabled(!DashboardUIState.inspectorPages.contains(ui.activePage))
            .help(L("显示或隐藏检查器 (⌥⌘I)"))
        }
    }

    // MARK: - Native Inspector

    @ViewBuilder
    var inspectorContent: some View {
        let cur = appState.preferences.currency
        let rate = appState.exchangeRates[cur]
        let unit = appState.preferences.tokenUnitStyle

        switch ui.activePage {
        case .sessions:
            if let sess = filteredSessions.first(where: { $0.id == ui.selectedSessionId }) {
                ScrollView(.vertical) {
                    SessionInspectorPanel(
                        session: sess,
                        scan: appState.sessionScan,
                        currency: cur,
                        exchangeRate: rate,
                        unitStyle: unit
                    ) { msg in
                        ui.statusBanner = StatusNote(msg)
                    }
                    .padding()
                }
            } else {
                ContentUnavailableView(L("选择一个会话"), systemImage: "sidebar.right", description: Text(L("在列表中选中任意会话以查看 Token 构成、模型分布与性能指标。")))
            }

        case .overview:
            if ui.lowerTab == .models,
               let id = ui.selectedModelId,
               let model = appState.activeReport.models.first(where: { $0.id == id }) {
                let rule = appState.pricingEngine.resolveRule(for: model.modelId, provider: model.provider, at: Date())
                ModelInspectorPanel(
                    model: model,
                    rule: rule,
                    periodTotalTokens: appState.activeReport.cost.totalTokens,
                    currency: cur,
                    exchangeRate: rate,
                    unitStyle: unit,
                    onConfigurePricing: {
                        appState.settingsDestination = .pricing
                        appState.pricingDraft = model.modelId
                        openSettings()
                    },
                    onFilterSessions: {
                        ui.openSessions()
                        ui.sessionModel = model.modelId
                    },
                    onCopyNotice: { ui.statusBanner = StatusNote($0) }
                )
            } else if ui.lowerTab == .projects,
                      let id = ui.selectedProjectId,
                      let proj = appState.activeReport.projects.first(where: { $0.id == id }) {
                let isGroup = appState.projectGroups.contains { "group:\($0.id)" == proj.id }
                ProjectInspectorPanel(
                    project: proj,
                    isGroup: isGroup,
                    periodTotalTokens: appState.activeReport.cost.totalTokens,
                    currency: cur,
                    exchangeRate: rate,
                    unitStyle: unit,
                    onFilterSessions: {
                        ui.openSessions()
                        appState.selectedProject = proj.choice
                        Task { await appState.reloadReports(refreshData: false) }
                    },
                    onOpenDetail: { ui.inspectingProject = proj },
                    onCopyNotice: { ui.statusBanner = StatusNote($0) }
                )
            } else {
                ContentUnavailableView(
                    L("详情检查器"),
                    systemImage: "sidebar.right",
                    description: Text(L("在「模型明细」「项目用量」或「会话与项目」表格中选择一行以查看详细拆分与单价。"))
                )
            }

        default:
            if let sess = appState.activeReport.sessions.first(where: { $0.id == ui.selectedSessionId }) {
                ScrollView(.vertical) {
                    SessionInspectorPanel(
                        session: sess,
                        scan: appState.sessionScan,
                        currency: cur,
                        exchangeRate: rate,
                        unitStyle: unit
                    ) { msg in
                        ui.statusBanner = StatusNote(msg)
                    }
                    .padding()
                }
            } else {
                ContentUnavailableView(
                    L("详情检查器"),
                    systemImage: "sidebar.right",
                    description: Text(L("切换到「会话与项目」或选择模型/项目行以检视详情。"))
                )
            }
        }
    }

    // MARK: - Banners & Content Container

    var pageContent: some View {
        Group {
            if ui.activePage == .sessions {
                sessionsPage
            } else {
                ScrollViewReader { proxy in
                    ScrollView(.vertical) {
                        LazyVStack(spacing: 16) {
                            DashboardNotices(appState: appState, ui: ui)
                            if ui.activePage != .quotas, ui.activePage != .recap { ActiveFilters(appState: appState, ui: ui) }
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
                            case .recap:
                                recapPage
                            }
                        }
                        .padding()
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                    }
                    .id(ui.activePage)
                    .task(id: ui.requestSimulator) {
                        guard ui.requestSimulator, ui.activePage == .costs else { return }
                        ui.requestSimulator = false
                        await Task.yield()
                        proxy.scrollTo("pulse-simulator", anchor: .top)
                    }
                    .task(id: ui.requestModelList) {
                        guard ui.requestModelList, ui.activePage == .overview else { return }
                        ui.showsHiddenDetails = !appState.preferences.dashboardLayout[.details].isVisible
                        await Task.yield()
                        guard !Task.isCancelled else { return }
                        proxy.scrollTo("pulse-models", anchor: .top)
                        ui.requestModelList = false
                    }
                }
            }
        }
    }

    // MARK: - Sidebar Navigation

    var sidebarContent: some View {
        let risk = activeQuotaRiskCount
        let primary = appState.primaryWindow(for: .codex)?.remainingPercent.map { PulseDateHelpers.percentNumber($0) + "%" }
        let quotas = quotaCardRows
        return List(selection: Binding<DashboardPage?>(
            get: { ui.activePage },
            set: { if let page = $0 { ui.activePage = page } }
        )) {
            Section(L("监测")) {
                sidebarRow(.overview)
                sidebarRow(.quotas, badge: risk > 0 ? "\(risk)" : primary)
                sidebarRow(.sessions)
            }
            Section(L("分析")) {
                sidebarRow(.activity)
                sidebarRow(.costs)
                sidebarRow(.insights)
                sidebarRow(.recap)
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 8) {
                if !quotas.isEmpty {
                    Button { ui.activePage = .quotas } label: {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text(L("剩余额度")).font(.caption.weight(.semibold))
                                Spacer()
                                Text(L("5 小时")).frame(width: 40)
                                Text(L("周额度")).lineLimit(1).fixedSize().frame(width: 37)
                            }
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            ForEach(quotas, id: \.state.provider) { state, summary in
                                HStack {
                                    ProviderIconView(provider: state.provider, size: 14, colored: true)
                                    Text(quotaCardName(state.provider))
                                        .font(.caption.weight(.medium))
                                        .lineLimit(1)
                                        .minimumScaleFactor(0.75)
                                        .help(state.provider.displayName)
                                    Spacer(minLength: 0)
                                    quotaNumber(state, summary.session).frame(width: 40)
                                    quotaNumber(state, summary.weekly).frame(width: 37)
                                }
                            }
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .buttonStyle(.plain)
                    .glassEffect(.regular.interactive(), in: ConcentricRectangle(corners: .concentric(minimum: .fixed(12)), isUniform: true))
                    .padding(.horizontal, 10)
                    .help(L("查看各模型组的额度与重置时间"))
                }

                Divider()
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        if appState.isRefreshing { ProgressView().controlSize(.mini) }
                        if appState.isRefreshing { Text(L("正在同步…")) }
                        else if let updated = appState.lastUpdatedAt { Text(L("更新于 \(PulseDateHelpers.formatLocalClock(updated))")) }
                        else { Text(L("等待刷新")) }
                        Spacer()
                        Text("v\(appState.updater.currentVersion)").monospacedDigit()
                    }
                    Text(L("\(appState.lifetimeStats.activeDays) 个活跃日 · \(appState.providersWithData.count) 个工具"))
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .padding(.horizontal)
                .padding(.bottom, 10)
            }
            .padding(.top, 6)
        }
    }

    /// Every tracked tool with a 5-hour or weekly percentage, in the order set in Settings.
    private var quotaCardRows: [(state: ProviderQuotaState, summary: QuotaSummary)] {
        appState.trackedQuotaProviders.compactMap { id in
            guard let state = appState.quotaStates[id],
                  let summary = state.summaryWindows(antigravityPool: appState.preferences.antigravityPinnedPoolId) else { return nil }
            return (state, summary)
        }
    }

    private func quotaCardName(_ provider: ProviderID) -> String {
        switch provider {
        case .codex: appState.codexStatusTag.map { "Codex · " + $0 } ?? "Codex"
        case .antigravity:
            switch appState.preferences.antigravityPinnedPoolId {
            case "3p": "Claude / GPT"
            case "argon": "Argon"
            default: "AG · Gemini"
            }
        default: provider.displayName
        }
    }

    @ViewBuilder func quotaNumber(_ state: ProviderQuotaState, _ window: QuotaWindowSnapshot?) -> some View {
        if let w = window, let pct = w.remainingPercent {
            let ended = w.resetsAt.map { $0 <= Date() } ?? false
            Text(ended ? L("待刷新") : quotaPercentage(pct))
                .font(.caption.monospacedDigit().weight(.semibold))
                .foregroundStyle(ended || state.hasRefreshIssue ? Color.secondary : UsagePalette.valueTint(usedPercent: 100 - pct))
                .help((state.hasRefreshIssue || ended ? L("\(PulseDateHelpers.age(of: w.capturedAt))的记录，等待刷新 · ") : "")
                      + L("重置 \(PulseDateHelpers.formatLocalClock(w.resetsAt))"))
        } else {
            Text("—").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
        }
    }

    func sidebarRow(_ page: DashboardPage, badge: String? = nil) -> some View {
        let idx = (DashboardPage.allCases.firstIndex(of: page) ?? 0) + 1
        return Group {
            if let badge {
                Label(page.title, systemImage: page.symbolName)
                    .badge(badge)
            } else {
                Label(page.title, systemImage: page.symbolName)
            }
        }
        .tag(page)
        .help("\(page.title)  ⌘\(idx)")
    }

    var activeQuotaRiskCount: Int {
        let now = Date()
        var count = 0
        for pid in appState.providersWithData {
            guard let state = appState.quotaStates[pid], !state.hasRefreshIssue else { continue }
            for w in appState.visibleQuotaWindows(state) {
                if let rem = w.remainingPercent, (w.resetsAt ?? .distantFuture) > now, rem <= 20 || appState.forecast(w, now: now) != nil {
                    count += 1
                }
            }
        }
        return count
    }
}
