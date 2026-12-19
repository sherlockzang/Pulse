import Charts
import PulseCore
import SwiftUI
import UniformTypeIdentifiers

enum DashboardSection: String, CaseIterable, Identifiable {
    case overview
    case quotas
    case costs
    case diagnostics

    var id: String { rawValue }
    var title: String {
        switch self {
        case .overview: "总览与趋势"
        case .quotas: "配额状态"
        case .costs: "订阅与成本"
        case .diagnostics: "数据诊断"
        }
    }
    var symbolName: String {
        switch self {
        case .overview: "chart.bar.xaxis"
        case .quotas: "gauge.with.dots.needle.50percent"
        case .costs: "creditcard"
        case .diagnostics: "stethoscope"
        }
    }
}

enum DrilldownTab: String, CaseIterable, Identifiable {
    case models = "模型"
    case projects = "项目"
    case sessions = "会话"
    var id: String { rawValue }
}

@MainActor
@Observable
final class DashboardUIState {
    var section: DashboardSection = .overview
    var drilldownTab: DrilldownTab = .models
    var chartSelectionLabel: String?
    var showGroupEditor = false
    var editingGroup: ProjectGroup?
    var groupEditorState = GroupEditorState(existing: nil)
    var subscriptionRows: [ProviderID: SubscriptionRowState] = [:]
    var showClearConfirm = false
    var statusBanner: String?
    var searchDebounceTask: Task<Void, Never>?

    func subscriptionRow(for provider: ProviderID, existing: SubscriptionConfig?) -> SubscriptionRowState {
        if let cached = subscriptionRows[provider] {
            return cached
        }
        let created = SubscriptionRowState(existing: existing)
        subscriptionRows[provider] = created
        return created
    }
}

struct DashboardView: View {
    @Bindable var appState: PulseAppState
    @Bindable var ui: DashboardUIState

    var body: some View {
        NavigationSplitView {
            List(DashboardSection.allCases, selection: $ui.section) { item in
                Label(item.title, systemImage: item.symbolName)
                    .tag(item)
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 165, ideal: 185, max: 220)
        } detail: {
            Group {
                switch ui.section {
                case .overview: overviewPage
                case .quotas: quotasPage
                case .costs: costsPage
                case .diagnostics: diagnosticsPage
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .toolbar {
                ToolbarItemGroup(placement: .principal) {
                    Picker("时间范围", selection: $appState.selectedRangePreset) {
                        ForEach(TimeRangePreset.allCases) { preset in
                            Text(preset.localizedLabel).tag(preset)
                        }
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 240)
                    .onChange(of: appState.selectedRangePreset) { _, _ in
                        appState.selectedBucketId = nil
                        ui.chartSelectionLabel = nil
                        Task { await appState.reloadReports() }
                    }
                }
                ToolbarItemGroup(placement: .primaryAction) {
                    if appState.selectedRangePreset == .custom {
                        DatePicker("起", selection: $appState.customStartDate, displayedComponents: .date)
                            .labelsHidden()
                            .onChange(of: appState.customStartDate) { _, _ in Task { await appState.reloadReports() } }
                        DatePicker("止", selection: $appState.customEndDate, displayedComponents: .date)
                            .labelsHidden()
                            .onChange(of: appState.customEndDate) { _, _ in Task { await appState.reloadReports() } }
                    }

                    Button {
                        Task { await appState.refreshAll(force: true) }
                    } label: {
                        Label("刷新", systemImage: "arrow.clockwise")
                    }
                    .keyboardShortcut("r", modifiers: .command)
                    .disabled(appState.isRefreshing)

                    Menu {
                        Button("导出 JSON…") { exportFile(.json) }
                        Button("导出 CSV…") { exportFile(.csv) }
                    } label: {
                        Label("导出", systemImage: "square.and.arrow.up")
                    }
                }
            }
        }
        .frame(minWidth: 880, minHeight: 580)
        .sheet(isPresented: $ui.showGroupEditor) {
            ProjectGroupEditorSheet(
                existing: ui.editingGroup,
                availablePaths: discoveredProjectPaths,
                editor: ui.groupEditorState
            ) { saved in
                Task { await appState.saveProjectGroup(saved) }
            }
        }
        .confirmationDialog("确定清除 Pulse 自身存储的全部数据吗？", isPresented: $ui.showClearConfirm, titleVisibility: .visible) {
            Button("清除全部 Pulse 数据", role: .destructive) {
                Task {
                    await appState.clearAllPulseData()
                    ui.statusBanner = "已清除 Pulse 自身数据库（未触碰任何原应用或原始日志）"
                }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("此操作仅清除 Pulse 的 SQLite 记录与游标，不会修改或删除 Codex、Antigravity 或原有三款应用的任何文件。")
        }
    }

    // MARK: - 1. Overview & Trend (Swift Charts + Linked Drill-Down)

    private var overviewPage: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                // KPI Row
                HStack(spacing: 12) {
                    kpiCard(
                        title: "总 Token",
                        value: PulseDateHelpers.formatCompactTokens(appState.activeReport.cost.totalTokens),
                        subtitle: "共 \(appState.activeReport.eventCount) 条事件",
                        symbol: "number"
                    )
                    kpiCard(
                        title: "缓存命中率",
                        value: String(format: "%.1f%%", appState.activeReport.cacheHitRate * 100),
                        subtitle: "缓存 \(PulseDateHelpers.formatCompactTokens(appState.activeReport.cachedInputTokens))",
                        symbol: "bolt.fill"
                    )
                    kpiCard(
                        title: "估算 API 等值",
                        value: PulseDateHelpers.formatCurrency(appState.activeReport.cost.estimatedAPIEquivalentUSD, currency: appState.preferences.currency),
                        subtitle: String(format: "价格覆盖 %.1f%% · 非实付", appState.activeReport.cost.coverageRatio * 100),
                        symbol: "dollarsign.circle"
                    )
                    kpiCard(
                        title: "实际 API 账单",
                        value: appState.activeReport.cost.actualAPIBillUSD > 0
                            ? PulseDateHelpers.formatCurrency(appState.activeReport.cost.actualAPIBillUSD, currency: appState.preferences.currency)
                            : "—",
                        subtitle: "独立于等值估算",
                        symbol: "doc.text"
                    )
                }

                // Trend Chart
                GroupBox {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text(appState.activeReport.isHourly ? "按小时 Token 趋势" : "按日 Token 趋势")
                                .font(.headline)
                            Text("点击柱条联动筛选下方明细")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Spacer()
                            if let sel = appState.selectedBucketId {
                                Button {
                                    appState.selectedBucketId = nil
                                    ui.chartSelectionLabel = nil
                                    Task { await appState.reloadReports() }
                                } label: {
                                    Label("清除筛选：\(sel)", systemImage: "xmark.circle.fill")
                                        .font(.caption)
                                }
                                .buttonStyle(.borderless)
                            }
                        }

                        if appState.activeReport.buckets.isEmpty {
                            ContentUnavailableView("暂无用量数据", systemImage: "chart.bar", description: Text("产生新的 Codex 或 Antigravity 用量后将自动显示。"))
                                .frame(height: 220)
                        } else {
                            Chart(appState.activeReport.buckets) { bucket in
                                BarMark(
                                    x: .value("时间", bucket.label),
                                    y: .value("Tokens", bucket.totalTokens)
                                )
                                .foregroundStyle(appState.selectedBucketId == bucket.id ? Color.accentColor : Color.accentColor.opacity(appState.selectedBucketId == nil ? 0.8 : 0.35))
                                .cornerRadius(4)
                            }
                            .chartXSelection(value: $ui.chartSelectionLabel)
                            .onChange(of: ui.chartSelectionLabel) { _, newLabel in
                                if let newLabel, let match = appState.activeReport.buckets.first(where: { $0.label == newLabel }) {
                                    appState.selectedBucketId = (appState.selectedBucketId == match.id) ? nil : match.id
                                    Task { await appState.reloadReports() }
                                }
                            }
                            .chartYAxis {
                                AxisMarks(position: .leading) { val in
                                    AxisGridLine()
                                    if let num = val.as(Int64.self) {
                                        AxisValueLabel {
                                            Text(PulseDateHelpers.formatCompactTokens(num))
                                                .monospacedDigit()
                                        }
                                    }
                                }
                            }
                            .frame(height: 230)
                        }
                    }
                    .padding(6)
                }

                // Linked Drill-Down Controls
                HStack(spacing: 12) {
                    Picker("下钻维度", selection: $ui.drilldownTab) {
                        ForEach(DrilldownTab.allCases) { tab in
                            Text(tab.rawValue).tag(tab)
                        }
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 240)

                    TextField("搜索项目路径或模型…", text: $appState.projectSearchQuery)
                        .textFieldStyle(.roundedBorder)
                        .frame(maxWidth: 260)
                        .onChange(of: appState.projectSearchQuery) { _, _ in
                            ui.searchDebounceTask?.cancel()
                            ui.searchDebounceTask = Task {
                                try? await Task.sleep(for: .milliseconds(180))
                                guard !Task.isCancelled else { return }
                                await appState.reloadReports()
                            }
                        }

                    Spacer()

                    Button {
                        ui.editingGroup = nil
                        ui.groupEditorState = GroupEditorState(existing: nil)
                        ui.showGroupEditor = true
                    } label: {
                        Label("新建项目归并", systemImage: "folder.badge.plus")
                    }
                }

                // Drill-Down Tables
                switch ui.drilldownTab {
                case .models: modelsTable
                case .projects: projectsTable
                case .sessions: sessionsTable
                }
            }
            .padding(20)
        }
        .navigationTitle("总览与趋势")
    }

    private var modelsTable: some View {
        GroupBox("模型明细（\(appState.activeReport.models.count)）") {
            LazyVStack(spacing: 0) {
                ForEach(appState.activeReport.models) { m in
                    HStack(spacing: 12) {
                        Label(m.provider.displayName, systemImage: m.provider.symbolName)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .frame(width: 100, alignment: .leading)
                        Text(m.modelId)
                            .font(.body.monospaced())
                            .lineLimit(1)
                        Spacer()
                        Text("\(m.eventCount) 次")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                            .frame(width: 68, alignment: .trailing)
                        Text(PulseDateHelpers.formatCompactTokens(m.totalTokens))
                            .font(.body.weight(.medium))
                            .monospacedDigit()
                            .frame(width: 82, alignment: .trailing)
                        if m.isPriced {
                            Text(PulseDateHelpers.formatCurrency(m.estimatedAPIEquivalentUSD, currency: appState.preferences.currency))
                                .monospacedDigit()
                                .frame(width: 86, alignment: .trailing)
                                .help(m.priceSource ?? "")
                        } else {
                            Text("未计价")
                                .font(.caption)
                                .foregroundStyle(.orange)
                                .frame(width: 86, alignment: .trailing)
                        }
                    }
                    .padding(.vertical, 7)
                    .padding(.horizontal, 8)
                    Divider()
                }
            }
        }
    }

    private var projectsTable: some View {
        GroupBox("项目与目录归并（\(appState.activeReport.projects.count)）") {
            LazyVStack(spacing: 0) {
                ForEach(appState.activeReport.projects) { p in
                    HStack(spacing: 12) {
                        Image(systemName: p.isUnclassified ? "questionmark.folder" : (p.isGrouped ? "folder.fill" : "folder"))
                            .foregroundStyle(p.isUnclassified ? Color.secondary : Color.accentColor)
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(p.displayName)
                                    .font(.body.weight(.medium))
                                if p.isGrouped {
                                    Text("已归并 \(p.paths.count) 个目录")
                                        .font(.caption2)
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 1)
                                        .background(.quaternary, in: Capsule())
                                }
                            }
                            if let firstPath = p.paths.first {
                                Text(p.paths.count > 1 ? "\(firstPath) 等 \(p.paths.count) 处" : firstPath)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                        }
                        Spacer()
                        Text(PulseDateHelpers.formatCompactTokens(p.totalTokens))
                            .monospacedDigit()
                            .font(.body.weight(.medium))
                            .frame(width: 82, alignment: .trailing)
                        Text(PulseDateHelpers.formatCurrency(p.estimatedAPIEquivalentUSD, currency: appState.preferences.currency))
                            .monospacedDigit()
                            .frame(width: 86, alignment: .trailing)
                        if p.isGrouped, let g = appState.projectGroups.first(where: { "group:\($0.id)" == p.id }) {
                            Button("编辑") {
                                ui.editingGroup = g
                                ui.groupEditorState = GroupEditorState(existing: g)
                                ui.showGroupEditor = true
                            }
                            .buttonStyle(.borderless)
                            .font(.caption)
                        }
                    }
                    .padding(.vertical, 7)
                    .padding(.horizontal, 8)
                    Divider()
                }
            }
        }
    }

    private var sessionsTable: some View {
        GroupBox("会话明细（前 100 项）") {
            LazyVStack(spacing: 0) {
                ForEach(Array(appState.activeReport.sessions.prefix(100))) { s in
                    HStack(spacing: 12) {
                        Text(s.projectDisplayName)
                            .font(.body.weight(.medium))
                            .frame(width: 150, alignment: .leading)
                            .lineLimit(1)
                        Text(s.primaryModel)
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                            .frame(width: 150, alignment: .leading)
                            .lineLimit(1)
                        Text(s.sessionId.prefix(12))
                            .font(.caption.monospaced())
                            .foregroundStyle(.tertiary)
                        Spacer()
                        Text(PulseDateHelpers.formatLocalClock(s.lastActive))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                        Text(PulseDateHelpers.formatCompactTokens(s.totalTokens))
                            .font(.body.weight(.medium))
                            .monospacedDigit()
                            .frame(width: 82, alignment: .trailing)
                        Text(PulseDateHelpers.formatCurrency(s.estimatedAPIEquivalentUSD, currency: appState.preferences.currency))
                            .monospacedDigit()
                            .frame(width: 82, alignment: .trailing)
                    }
                    .padding(.vertical, 6)
                    .padding(.horizontal, 8)
                    Divider()
                }
            }
        }
    }

    // MARK: - 2. Quotas Page (strictly no pool averaging)

    private var quotasPage: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("各平台额度池严格独立展示，绝不平均多个模型组；无数据时显示短横线，仅真实耗尽显示 0%。")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                ForEach(appState.preferences.providerOrder) { pid in
                    if let state = appState.quotaStates[pid] {
                        GroupBox {
                            VStack(alignment: .leading, spacing: 8) {
                                HStack {
                                    Label(pid.displayName, systemImage: pid.symbolName)
                                        .font(.headline)
                                    Spacer()
                                    Label(state.health.status.localizedLabel, systemImage: state.health.status.symbolName)
                                        .font(.caption)
                                        .foregroundStyle(state.health.status == .normal ? Color.secondary : Color.orange)
                                }
                                let sortedWindows = state.windows
                                    .filter { !$0.isEmptyPool }
                                    .sorted { $0.capturedAt > $1.capturedAt }
                                let distinctAccounts = Set(sortedWindows.map(\.accountHash)).count
                                if sortedWindows.isEmpty {
                                    Text(state.health.errorMessage ?? "暂无可用配额快照")
                                        .font(.subheadline)
                                        .foregroundStyle(.secondary)
                                } else {
                                    ForEach(sortedWindows) { w in
                                        HStack {
                                            VStack(alignment: .leading, spacing: 2) {
                                                Text("\(w.poolName) · \(w.windowLabel)")
                                                    .font(.subheadline.weight(.medium))
                                                Text(distinctAccounts > 1
                                                    ? "账户 #\(String(w.accountHash.prefix(6))) · 采样 \(PulseDateHelpers.formatLocalClock(w.capturedAt)) · 来源：\(w.sourceKind) · 重置：\(PulseDateHelpers.formatLocalClock(w.resetsAt))"
                                                    : "来源：\(w.sourceKind) · 重置：\(PulseDateHelpers.formatLocalClock(w.resetsAt))")
                                                    .font(.caption)
                                                    .foregroundStyle(.secondary)
                                            }
                                            Spacer()
                                            if let rem = w.remainingPercent {
                                                Text("\(Int(rem.rounded()))% 剩余")
                                                    .font(.title3.weight(.semibold))
                                                    .monospacedDigit()
                                            } else if let cred = w.creditsRemaining {
                                                Text(String(format: "%.2f", cred))
                                                    .font(.title3.weight(.semibold))
                                                    .monospacedDigit()
                                            } else {
                                                Text("—")
                                                    .foregroundStyle(.tertiary)
                                            }
                                        }
                                        .padding(.vertical, 3)
                                        Divider()
                                    }
                                }
                            }
                            .padding(6)
                        }
                    }
                }
            }
            .padding(20)
        }
        .navigationTitle("配额状态")
    }

    // MARK: - 3. Costs & Subscriptions Page

    private var costsPage: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 12) {
                    kpiCard(title: "实际 API 账单", value: appState.activeReport.cost.actualAPIBillUSD > 0 ? PulseDateHelpers.formatCurrency(appState.activeReport.cost.actualAPIBillUSD, currency: appState.preferences.currency) : "—", subtitle: "仅计入接口/账单实付", symbol: "checkmark.seal")
                    kpiCard(title: "估算 API 等值", value: PulseDateHelpers.formatCurrency(appState.activeReport.cost.estimatedAPIEquivalentUSD, currency: appState.preferences.currency), subtitle: "按公开单价估算，非实付", symbol: "function")
                    kpiCard(title: "固定订阅月费", value: PulseDateHelpers.formatCurrency(appState.activeReport.cost.fixedSubscriptionMonthlyUSD, currency: appState.preferences.currency), subtitle: "按启用订阅汇总/月", symbol: "calendar")
                }

                if appState.activeReport.cost.hasUnpricedUsage {
                    GroupBox("未计价覆盖提示") {
                        Text("当前范围包含未计价 Token \(PulseDateHelpers.formatCompactTokens(appState.activeReport.cost.unpricedTokens))，涉及模型：\(appState.activeReport.cost.unpricedModels.joined(separator: "、"))。可在「设置 → 模型价格」中手动添加单价与生效日。")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .padding(6)
                    }
                }

                GroupBox("固定订阅配置（独立于 API 等值）") {
                    VStack(spacing: 8) {
                        ForEach([ProviderID.codex, .antigravity, .claude, .gemini]) { pid in
                            SubscriptionRow(
                                provider: pid,
                                row: ui.subscriptionRow(for: pid, existing: appState.subscriptions.first { $0.provider == pid })
                            ) { updated in
                                Task { await appState.saveSubscription(updated) }
                            }
                            Divider()
                        }
                    }
                    .padding(6)
                }
            }
            .padding(20)
        }
        .navigationTitle("订阅与成本")
    }

    // MARK: - 4. Diagnostics & Transparency Page

    private var diagnosticsPage: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if let banner = ui.statusBanner {
                    Text(banner)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }

                GroupBox("本地数据库状态") {
                    HStack(spacing: 24) {
                        Label("已追踪文件游标：\(appState.dbCursorCount)", systemImage: "doc.text.magnifyingglass")
                        Label("已去重用量事件：\(appState.dbEventCount)", systemImage: "list.bullet.rectangle")
                        Label("网络：\(appState.isOnline ? "在线" : "离线")", systemImage: appState.isOnline ? "wifi" : "wifi.slash")
                        Spacer()
                        Button("清除 Pulse 自身数据…", role: .destructive) {
                            ui.showClearConfirm = true
                        }
                    }
                    .font(.subheadline)
                    .padding(6)
                }

                GroupBox("平台数据源健康状态") {
                    LazyVStack(spacing: 0) {
                        ForEach(appState.preferences.providerOrder) { pid in
                            if let state = appState.quotaStates[pid] {
                                HStack {
                                    Text(pid.displayName)
                                        .font(.body.weight(.medium))
                                        .frame(width: 130, alignment: .leading)
                                    Label(state.health.status.localizedLabel, systemImage: state.health.status.symbolName)
                                        .font(.caption)
                                        .frame(width: 90, alignment: .leading)
                                    Text(state.health.sourceLabel)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .frame(width: 160, alignment: .leading)
                                    Text(state.health.errorMessage ?? state.health.diagnosticsDetail ?? "运行正常")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(2)
                                    Spacer()
                                }
                                .padding(.vertical, 6)
                                Divider()
                            }
                        }
                    }
                    .padding(4)
                }

                GroupBox("联网目标服务与用途清单（透明声明）") {
                    VStack(spacing: 0) {
                        ForEach(NetworkDisclosures.all) { item in
                            HStack(alignment: .top, spacing: 10) {
                                Text(item.provider.displayName)
                                    .font(.caption.weight(.semibold))
                                    .frame(width: 100, alignment: .leading)
                                Text(item.endpoint)
                                    .font(.caption.monospaced())
                                    .frame(width: 280, alignment: .leading)
                                Text(item.purpose)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Text(item.nature)
                                    .font(.caption2)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(.quaternary, in: Capsule())
                            }
                            .padding(.vertical, 5)
                            Divider()
                        }
                    }
                    .padding(4)
                }
            }
            .padding(20)
        }
        .navigationTitle("数据诊断")
    }

    // MARK: - Helpers

    private var discoveredProjectPaths: [String] {
        var paths = Set<String>()
        for p in appState.activeReport.projects where !p.isUnclassified {
            paths.formUnion(p.paths)
        }
        for g in appState.projectGroups {
            paths.formUnion(g.paths)
        }
        return paths.sorted()
    }

    private func kpiCard(title: String, value: String, subtitle: String, symbol: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(title, systemImage: symbol)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.system(size: 24, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.75)
            Text(subtitle)
                .font(.caption2)
                .foregroundStyle(.tertiary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(.quaternary.opacity(0.32), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func exportFile(_ format: ExportFormat) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "pulse-export-\(PulseDateHelpers.localDayString(from: Date())).\(format.rawValue)"
        panel.allowedContentTypes = format == .json ? [.json] : [.commaSeparatedText]
        if panel.runModal() == .OK, let url = panel.url {
            Task {
                try? await appState.exportData(format: format, to: url)
                ui.statusBanner = "已导出至 \(url.lastPathComponent)"
            }
        }
    }
}

@MainActor
@Observable
final class SubscriptionRowState {
    var enabled: Bool
    var planName: String
    var amountText: String
    var currency: CurrencyCode
    init(existing: SubscriptionConfig?) {
        self.enabled = existing?.enabled ?? false
        self.planName = existing?.planName ?? "Plus"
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
            Toggle(provider.displayName, isOn: $row.enabled)
                .frame(width: 140, alignment: .leading)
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
            Button("保存") {
                onSave(SubscriptionConfig(
                    provider: provider,
                    planName: row.planName,
                    monthlyAmount: Double(row.amountText) ?? 0,
                    currency: row.currency,
                    enabled: row.enabled
                ))
            }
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
