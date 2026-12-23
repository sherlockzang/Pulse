import AppKit
import PulseCore
import PulseMacServices
import SwiftUI

enum SessionSort: String, CaseIterable, Identifiable {
    case recent = "最近活跃"
    case tokens = "最多 Token"
    case cost = "最高估算费用"
    case perCall = "单次调用最大"
    var id: String { rawValue }
    var title: String { Localization.text(rawValue) }

    var order: [KeyPathComparator<SessionTableRow>] {
        switch self {
        case .recent: [KeyPathComparator(\.lastActive, order: .reverse)]
        case .tokens: [KeyPathComparator(\.totalTokens, order: .reverse)]
        case .cost: [KeyPathComparator(\.estimatedUSD, order: .reverse)]
        case .perCall: [KeyPathComparator(\.tokensPerCall, order: .reverse)]
        }
    }
}

/// The session table and its filters.
extension DashboardView {
    // MARK: - Page 3: 会话与项目 (Native Table + Native .inspector)

    var sessionsPage: some View {
        let rows = sessionTableRows
        return VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                DashboardNotices(appState: appState, ui: ui)
                sessionFilterRow
                sessionToolRow
                sessionFlagRow(rows)
            }
            .padding(.horizontal).padding(.vertical, 12)
            Divider()
            sessionTable(rows).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    var filteredSessions: [SessionSummary] {
        let scan = appState.sessionScan
        let company = appState.selectedCompany ?? ui.sessionCompanyFilter
        return appState.activeReport.sessions.filter {
            (ui.sessionFlag == nil || scan.contains($0, ui.sessionFlag!))
                && $0.matches(model: ui.sessionModel, company: company, query: ui.sessionSearchQuery)
        }
    }

    private var sessionTableRows: [SessionTableRow] {
        filteredSessions.map(SessionTableRow.init).sorted(using: ui.sessionSortOrder)
    }

    private func reload() { Task { await appState.reloadReports(refreshData: false) } }

    private var sessionFilterRow: some View {
        let report = appState.activeReport
        let company = appState.selectedCompany ?? ui.sessionCompanyFilter
        var companies = appState.unfilteredRangeReport.companyShares().map(\.company)
        if let company, !companies.contains(company) { companies.insert(company, at: 0) }
        return HStack(spacing: 8) {
            TextField(L("搜索项目、路径、模型或 ID"), text: $ui.sessionSearchQuery)
                .textFieldStyle(.roundedBorder)
                .frame(minWidth: 84, maxWidth: 300)
            filterMenu(appState.selectedProject?.displayName, all: Localization.isEnglish ? L("项目") : L("全部项目")) {
                Button(L("全部项目")) { selectSessionProject(nil) }
                Divider()
                ForEach(report.projectOptions) { project in Button(project.menuLabel) { selectSessionProject(project) } }
            }
            filterMenu(ui.sessionModel.map(TrendColumns.name), all: Localization.isEnglish ? L("模型") : L("全部模型")) {
                Button(L("全部模型")) { ui.sessionModel = nil }
                Divider()
                ForEach(Set(report.models.map(\.modelId)).sorted(), id: \.self) { model in
                    Button(TrendColumns.name(model)) { ui.sessionModel = model }
                }
            }
            .help(L("列出用过该模型的会话，用量仍按整个会话计"))
            filterMenu(company?.displayName, all: Localization.isEnglish ? L("公司") : L("全部公司")) {
                Button(L("全部公司")) { selectSessionCompany(nil) }
                Divider()
                ForEach(companies) { item in Button(item.displayName) { selectSessionCompany(item) } }
            }
            Spacer(minLength: 0)
            Menu {
                Picker(L("排序"), selection: Binding<SessionSort?>(
                    get: { SessionSort.allCases.first { $0.order == ui.sessionSortOrder } },
                    set: { if let sort = $0 { ui.sessionSortOrder = sort.order } }
                )) {
                    ForEach(SessionSort.allCases) { Text($0.title).tag(SessionSort?.some($0)) }
                }
                .pickerStyle(.inline).labelsHidden()
            } label: { Label(L("排序"), systemImage: "arrow.up.arrow.down") }
            .fixedSize()
            .help(L("也可以点击表头排序"))
        }
    }

    private func filterMenu(_ value: String?, all: String, @ViewBuilder content: () -> some View) -> some View {
        Menu(content: content) {
            Text(value ?? all).lineLimit(1).truncationMode(.middle).fontWeight(value == nil ? .regular : .semibold)
        }
        .frame(maxWidth: value == nil ? (Localization.isEnglish ? 102 : 96) : 150)
        .fixedSize(horizontal: value == nil, vertical: false)
    }

    private var sessionToolRow: some View {
        FlowRow(spacing: 6, lineSpacing: 6) {
            filterChip(L("全部工具"), active: appState.selectedProviderFilter == nil) {
                appState.selectedProviderFilter = nil
                reload()
            }
            ForEach(appState.providersWithData) { pid in
                let active = appState.selectedProviderFilter == pid
                filterChip(pid.displayName, active: active) {
                    ProviderIconView(provider: pid, size: 12, colored: true)
                } action: {
                    appState.selectedProviderFilter = active ? nil : pid
                    reload()
                }
            }
        }
    }

    private func sessionFlagRow(_ rows: [SessionTableRow]) -> some View {
        let scan = appState.sessionScan
        let currency = appState.preferences.currency
        let use = rows.reduce(into: ModelUse()) { sum, row in
            sum.tokens += row.totalTokens
            sum.usd += row.estimatedUSD
            sum.unpricedTokens += row.session.unpricedTokens
        }
        let filtered = !ui.sessionSearchQuery.isEmpty || ui.sessionModel != nil || ui.sessionCompanyFilter != nil || ui.sessionFlag != nil
            || appState.selectedProviderFilter != nil || appState.selectedProject != nil || appState.selectedCompany != nil
            || !appState.projectSearchQuery.isEmpty || appState.selectedBucketId != nil
        return HStack(alignment: .firstTextBaseline, spacing: 12) {
            FlowRow(spacing: 6, lineSpacing: 6) {
                ForEach(SessionFlag.allCases.filter { scan.count($0) > 0 }) { flag in
                    let active = ui.sessionFlag == flag
                    filterChip("\(flag.title) \(scan.count(flag))", active: active) {
                        Image(systemName: flag.symbol).font(.caption2).foregroundStyle(.secondary)
                    } action: { ui.sessionFlag = active ? nil : flag }
                    .help(scan.summary(flag))
                }
            }
            Spacer(minLength: 0)
            Text(L("\(rows.count) 个会话 · \(PulseDateHelpers.formatCompactTokens(use.tokens, unitStyle: appState.preferences.tokenUnitStyle)) · \(use.costLabel(currency: currency, rate: appState.exchangeRates[currency]))"))
                .font(.callout).monospacedDigit().foregroundStyle(.secondary).fixedSize()
                .help(intervalLabel(appState.activeReport.startDate, appState.activeReport.endDate) + " · " + TimeZone.current.identifier)
            if filtered {
                Button(L("清除筛选")) {
                    ui.openSessions()
                    ui.expandedCardKey = nil
                    appState.clearDrilldown()
                    appState.selectedProviderFilter = nil
                    reload()
                }
                .buttonStyle(.link).font(.callout)
            }
        }
    }

    private func selectSessionProject(_ project: ProjectChoice?) {
        appState.selectedProject = project
        appState.projectSearchQuery = ""
        reload()
    }

    private func selectSessionCompany(_ company: ModelCompany?) {
        ui.sessionCompanyFilter = company
        guard appState.selectedCompany != nil else { return }
        appState.selectedCompany = nil
        reload()
    }

    @ViewBuilder private func sessionTable(_ rows: [SessionTableRow]) -> some View {
        let unit = appState.preferences.tokenUnitStyle
        let currency = appState.preferences.currency
        let rate = appState.exchangeRates[currency]
        let scan = appState.sessionScan
        if rows.isEmpty {
            ContentUnavailableView {
                Label(L("没有符合条件的会话"), systemImage: "magnifyingglass")
            } description: {
                Text(appState.activeReport.sessions.isEmpty ? L("所选时段没有本地记录，可以换一段日期。") : L("试试减少筛选条件或更换搜索词。"))
            }
        } else {
            Table(rows, selection: $ui.selectedSessionId, sortOrder: $ui.sessionSortOrder, columnCustomization: $ui.sessionColumns) {
                TableColumn(L("项目 / 工具"), value: \.projectName) { row in
                    HStack(spacing: 8) {
                        ProviderIconView(provider: row.session.provider, size: 15, colored: true)
                        VStack(alignment: .leading, spacing: 1) {
                            HStack(spacing: 5) {
                                Text(row.projectName).fontWeight(.medium).lineLimit(1)
                                ForEach(scan.flags(row.session).filter { $0 == .lowCache || $0 == .largeCalls }) { flag in
                                    Image(systemName: flag.symbol).font(.caption2).foregroundStyle(PulseTheme.warmAmber)
                                        .help(scan.reason(flag, for: row.session, unit: unit))
                                        .accessibilityLabel(flag.title)
                                }
                            }
                            HStack(spacing: 4) {
                                Text(row.session.provider.displayName).fixedSize()
                                if let folder = row.folder { Text(folder).truncationMode(.head).foregroundStyle(.tertiary) }
                            }
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                    .help(row.session.projectPath ?? row.projectName)
                }
                .width(min: 140, ideal: 230)
                .customizationID("project")
                .disabledCustomizationBehavior(.visibility)

                TableColumn(L("主要模型"), value: \.primaryModel) { row in
                    Text(TrendColumns.name(row.primaryModel) + (row.session.modelsUsed.count > 1 ? " +\(row.session.modelsUsed.count - 1)" : ""))
                        .foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        .help(row.session.modelsUsed.map { TrendColumns.name($0.modelId) }.joined(separator: "\n"))
                }
                .width(min: Localization.isEnglish ? 74 : 88, ideal: 160)
                .customizationID("model")

                TableColumn(L("Token"), value: \.totalTokens) { row in
                    Text(PulseDateHelpers.formatCompactTokens(row.totalTokens, unitStyle: unit)).fontWeight(.semibold).monospacedDigit()
                        .help(L("\(row.totalTokens.formatted()) Token"))
                }
                .width(min: 60, ideal: 78)
                .alignment(.trailing)
                .customizationID("tokens")

                TableColumn(Localization.isEnglish ? "Est. cost" : L("API 估算"), value: \.estimatedUSD) { row in
                    EstimateLabel(text: row.session.costLabel(currency: currency, rate: rate)).foregroundStyle(.secondary)
                }
                .width(min: 60, ideal: 78)
                .alignment(.trailing)
                .customizationID("cost")

                TableColumn(L("缓存命中"), value: \.cacheHitRate) { row in
                    Text(row.cacheHitRate < 0 ? "—" : row.cacheHitRate.formatted(.percent.precision(.fractionLength(0))))
                        .monospacedDigit().foregroundStyle(.secondary)
                }
                .width(min: 56, ideal: 62)
                .alignment(.trailing)
                .customizationID("cache")
                .defaultVisibility(.hidden)

                TableColumn(L("调用"), value: \.eventCount) { row in
                    Text(row.eventCount.formatted()).monospacedDigit().foregroundStyle(.secondary)
                }
                .width(min: 40, ideal: 52)
                .alignment(.trailing)
                .customizationID("calls")

                TableColumn(L("每次调用"), value: \.tokensPerCall) { row in
                    Text(PulseDateHelpers.formatCompactTokens(row.tokensPerCall, unitStyle: unit)).monospacedDigit().foregroundStyle(.secondary)
                }
                .width(min: 60, ideal: 68)
                .alignment(.trailing)
                .customizationID("perCall")
                .defaultVisibility(.hidden)

                TableColumn(L("最近活跃"), value: \.lastActive) { row in
                    Text(PulseDateHelpers.formatLocalClock(row.lastActive)).monospacedDigit().foregroundStyle(.secondary)
                }
                .width(min: Localization.isEnglish ? 90 : 76, ideal: Localization.isEnglish ? 96 : 88)
                .alignment(.trailing)
                .customizationID("active")
            }
            .font(.callout)
            // The inspector always describes the highlighted row.
            .onChange(of: rows.contains { $0.id == ui.selectedSessionId }, initial: true) { _, visible in
                if !visible { ui.selectedSessionId = rows.first?.id }
            }
            .contextMenu(forSelectionType: String.self) { ids in
                if let session = rows.first(where: { ids.contains($0.id) })?.session { sessionMenu(session) }
            } primaryAction: { ids in
                if let session = rows.first(where: { ids.contains($0.id) })?.session { ui.inspectingSession = session }
            }
        }
    }

    @ViewBuilder private func sessionMenu(_ session: SessionSummary) -> some View {
        Button(L("在检查器中查看")) {
            ui.selectedSessionId = session.id
            ui.showInspector = true
        }
        Button(L("在独立弹窗打开")) { ui.inspectingSession = session }
        if let project = appState.activeReport.projectOptions.first(where: { $0.displayName == session.projectDisplayName }) {
            Button(L("只看此项目")) { selectSessionProject(project) }
        }
        Button(L("只看此模型")) { ui.sessionModel = session.primaryModel }
        if let path = session.projectPath, !path.isEmpty {
            Divider()
            Button(L("在访达中显示")) { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)]) }
            Button(L("拷贝项目路径")) { copyFromSession(path, L("已拷贝项目路径")) }
        }
        Divider()
        Button(L("拷贝会话 ID")) { copyFromSession(session.sessionId, L("已拷贝会话 ID")) }
    }

    private func copyFromSession(_ text: String, _ notice: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        ui.statusBanner = StatusNote(notice)
    }

    func filterChip(_ title: String, active: Bool, @ViewBuilder icon: () -> some View = { EmptyView() }, action: @escaping () -> Void) -> some View {
        Toggle(isOn: Binding(get: { active }, set: { _ in action() })) {
            HStack(spacing: 5) {
                icon()
                Text(title).font(.callout).monospacedDigit()
            }
        }
        .toggleStyle(.button)
        .controlSize(.small)
    }
}
