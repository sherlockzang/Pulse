import AppKit
import PulseCore
import PulseMacServices
import SwiftUI

/// The tables below the overview charts: days, models, projects and comparison.
extension DashboardView {
    // MARK: - Native Tables (Overview)

    var dailyRows: [DailyTableRow] {
        appState.activeReport.buckets
            .filter { $0.totalTokens > 0 }
            .map { b in
                DailyTableRow(
                    id: b.id,
                    bucket: b,
                    label: String(b.id.prefix(16)),
                    tooltip: intervalLabel(
                        max(b.startDate, appState.activeReport.startDate),
                        min(appState.activeReport.endDate, (b.isHourly ? TrendScale.hour : .day).interval(for: b.startDate).end)
                    ),
                    startDate: b.startDate,
                    totalTokens: b.totalTokens,
                    freshInputTokens: b.freshInputTokens,
                    outputTokens: b.outputTokens,
                    cachedInputTokens: b.cachedInputTokens,
                    reasoningTokens: b.reasoningTokens,
                    eventCount: b.eventCount
                )
            }
            .sorted(using: ui.dailySortOrder)
    }

    var dailyBreakdownSection: some View {
        let rows = dailyRows
        let unit = appState.preferences.tokenUnitStyle
        return Group {
            if rows.isEmpty {
                ContentUnavailableView(L("当前时间范围暂无有效用量明细"), systemImage: "calendar")
                    .frame(maxWidth: .infinity, minHeight: 140)
            } else {
                Table(rows, selection: $ui.selectedDailyId, sortOrder: $ui.dailySortOrder) {
                    TableColumn(L("日期"), value: \.startDate) { row in
                        Text(row.label)
                            .font(.caption.monospaced())
                            .help(row.tooltip)
                    }
                    .width(min: 110, ideal: 130)

                    TableColumn(L("总计"), value: \.totalTokens) { row in
                        Text(PulseDateHelpers.formatCompactTokens(row.totalTokens, unitStyle: unit))
                            .font(.caption.weight(.semibold).monospacedDigit())
                    }
                    .width(min: 76, ideal: 96)
                    .alignment(.trailing)

                    TableColumn(L("输入"), value: \.freshInputTokens) { row in
                        Text(PulseDateHelpers.formatCompactTokens(row.freshInputTokens, unitStyle: unit))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    .width(min: 68, ideal: 82)
                    .alignment(.trailing)

                    TableColumn(L("输出"), value: \.outputTokens) { row in
                        Text(PulseDateHelpers.formatCompactTokens(row.outputTokens, unitStyle: unit))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    .width(min: 68, ideal: 82)
                    .alignment(.trailing)

                    TableColumn(L("缓存"), value: \.cachedInputTokens) { row in
                        Text(PulseDateHelpers.formatCompactTokens(row.cachedInputTokens, unitStyle: unit))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    .width(min: 68, ideal: 82)
                    .alignment(.trailing)

                    TableColumn(L("推理"), value: \.reasoningTokens) { row in
                        Text(PulseDateHelpers.formatCompactTokens(row.reasoningTokens, unitStyle: unit))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    .width(min: 64, ideal: 76)
                    .alignment(.trailing)

                    TableColumn(L("调用数"), value: \.eventCount) { row in
                        Text("\(row.eventCount)")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    .width(min: 56, ideal: 70)
                    .alignment(.trailing)
                }
                .contextMenu(forSelectionType: String.self) { ids in
                    if let id = ids.first, let row = rows.first(where: { $0.id == id }) {
                        Button(L("查看当日小时分布")) {
                            ui.inspectDate = row.startDate
                            appState.rangeHeatmap = true
                            ui.showDay = true
                        }
                        Button(L("查看当日会话")) {
                            let end = (row.bucket.isHourly ? TrendScale.hour : .day).interval(for: row.startDate).end
                            ui.openSessions()
                            appState.selectInterval(DateInterval(start: row.startDate, end: end))
                        }
                        Button(L("拷贝用量摘要")) {
                            let text = L("\(row.label) · \(row.totalTokens.formatted()) Token · \(row.eventCount) 次调用")
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(text, forType: .string)
                            ui.statusBanner = StatusNote(L("已拷贝用量摘要"))
                        }
                    }
                } primaryAction: { ids in
                    if let id = ids.first, let row = rows.first(where: { $0.id == id }) {
                        ui.inspectDate = row.startDate
                        appState.rangeHeatmap = true
                        ui.showDay = true
                    }
                }
                .frame(height: PulseTheme.tableHeight(rows: rows.count, limit: 420))
            }
        }
    }

    var modelRows: [ModelTableRow] {
        let grand = max(Int64(1), appState.activeReport.cost.totalTokens)
        return appState.activeReport.models
            .map { m in
                let hit = m.inputTokens > 0 ? Double(m.cachedInputTokens) / Double(m.inputTokens) : 0
                return ModelTableRow(
                    id: m.id,
                    model: m,
                    modelId: m.modelId,
                    provider: m.provider,
                    providerName: m.provider.displayName,
                    share: Double(m.totalTokens) / Double(grand),
                    totalTokens: m.totalTokens,
                    cacheHitRate: hit,
                    estimatedUSD: m.estimatedAPIEquivalentUSD,
                    isPriced: m.isPriced,
                    eventCount: m.eventCount
                )
            }
            .sorted(using: ui.modelSortOrder)
    }

    var modelsBreakdownSection: some View {
        let rows = modelRows
        let unit = appState.preferences.tokenUnitStyle
        let cur = appState.preferences.currency
        let rate = appState.exchangeRates[cur]
        return Group {
            if rows.isEmpty {
                ContentUnavailableView(L("当前时间范围暂无模型用量记录"), systemImage: "cpu")
                    .frame(maxWidth: .infinity, minHeight: 140)
            } else {
                Table(rows, selection: $ui.selectedModelId, sortOrder: $ui.modelSortOrder) {
                    TableColumn(L("模型"), value: \.modelId) { row in
                        HStack(spacing: 6) {
                            ProviderIconView(provider: row.provider, size: 13, colored: true)
                            Text(row.modelId)
                                .font(.caption.monospaced().weight(.medium))
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                    }
                    .width(min: 180, ideal: 260)

                    TableColumn(L("平台"), value: \.providerName) { row in
                        Text(row.providerName)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .width(min: 76, ideal: 96)

                    TableColumn(L("占比"), value: \.share) { row in
                        Text(String(format: "%.1f%%", row.share * 100))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    .width(min: 56, ideal: 68)
                    .alignment(.trailing)

                    TableColumn(L("总 Token"), value: \.totalTokens) { row in
                        Text(PulseDateHelpers.formatCompactTokens(row.totalTokens, unitStyle: unit))
                            .font(.caption.weight(.semibold).monospacedDigit())
                    }
                    .width(min: 80, ideal: 100)
                    .alignment(.trailing)

                    TableColumn(L("命中率"), value: \.cacheHitRate) { row in
                        Text(String(format: "%.1f%%", row.cacheHitRate * 100))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    .width(min: 60, ideal: 72)
                    .alignment(.trailing)

                    TableColumn(L("API 估算"), value: \.estimatedUSD) { row in
                        EstimateLabel(text: row.model.costLabel(currency: cur, rate: rate))
                    }
                    .width(min: 74, ideal: 90)
                    .alignment(.trailing)

                    TableColumn(L("调用"), value: \.eventCount) { row in
                        Text("\(row.eventCount)")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    .width(min: 52, ideal: 64)
                    .alignment(.trailing)
                }
                .onChange(of: ui.selectedModelId) { _, newValue in
                    if newValue != nil { ui.showInspector = true }
                }
                .contextMenu(forSelectionType: String.self) { ids in
                    if let id = ids.first, let row = rows.first(where: { $0.id == id }) {
                        Button(L("查看拆分与单价")) {
                            ui.selectedModelId = row.id
                            ui.showInspector = true
                        }
                        Button(L("配置自定义单价…")) {
                            appState.settingsDestination = .pricing
                            appState.pricingDraft = row.modelId
                            openSettings()
                        }
                        Button(L("查看相关会话")) {
                            ui.openSessions()
                            ui.sessionModel = row.modelId
                        }
                        Divider()
                        Button(L("拷贝模型名")) {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(row.modelId, forType: .string)
                            ui.statusBanner = StatusNote(L("已拷贝模型名"))
                        }
                    }
                } primaryAction: { ids in
                    if let id = ids.first {
                        ui.selectedModelId = id
                        ui.showInspector = true
                    }
                }
                .frame(height: PulseTheme.tableHeight(rows: rows.count, limit: 420))
            }
        }
    }

    var projectRows: [ProjectTableRow] {
        let base = appState.activeReport.projects.map { p in
            let denom = p.freshInputTokens + p.cachedInputTokens + p.cacheWriteTokens
            let hit = denom > 0 ? Double(p.cachedInputTokens) / Double(denom) : 0
            return ProjectTableRow(
                id: p.id,
                project: p,
                displayName: p.displayName,
                primaryPath: p.paths.first ?? "",
                isGroup: appState.projectGroups.contains { "group:\($0.id)" == p.id },
                totalTokens: p.totalTokens,
                estimatedUSD: p.estimatedAPIEquivalentUSD,
                isPriced: p.unpricedEvents < p.eventCount,
                cacheHitRate: hit,
                activeDays: p.activeDays,
                sessionCount: p.sessionCount
            )
        }
        let sorted = base.sorted(using: ui.projectSortOrder)
        return ui.projectLimit == 0 ? sorted : Array(sorted.prefix(ui.projectLimit))
    }

    var projectsBreakdownSection: some View {
        let rows = projectRows
        let totalCount = appState.activeReport.projects.count
        let unit = appState.preferences.tokenUnitStyle
        let cur = appState.preferences.currency
        let rate = appState.exchangeRates[cur]

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                TextField(L("搜索项目名称或路径…"), text: $appState.projectSearchQuery)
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

                Picker(L("显示"), selection: $ui.projectLimit) {
                    Text(L("全部 \(totalCount) 项")).tag(0)
                    ForEach([3, 5, 10, 20], id: \.self) { n in Text(L("前 \(n) 名")).tag(n) }
                }
                .labelsHidden()
                .frame(width: 110)

                Button(L("新建项目组"), systemImage: "folder.badge.plus") {
                    ui.editingGroup = nil
                    ui.groupEditorState = GroupEditorState(existing: nil)
                    ui.showGroupEditor = true
                }
                .controlSize(.small)
            }

            if rows.isEmpty {
                ContentUnavailableView(L("当前筛选范围暂无项目记录"), systemImage: "folder")
                    .frame(maxWidth: .infinity, minHeight: 140)
            } else {
                Table(rows, selection: $ui.selectedProjectId, sortOrder: $ui.projectSortOrder) {
                    TableColumn(L("项目"), value: \.displayName) { row in
                        VStack(alignment: .leading, spacing: 1) {
                            HStack(spacing: 5) {
                                Text(row.displayName)
                                    .font(.caption.weight(.medium))
                                    .lineLimit(1)
                                if row.isGroup {
                                    Text(L("项目组"))
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(Color.accentColor)
                                }
                            }
                            if !row.primaryPath.isEmpty {
                                Text(row.primaryPath)
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(.tertiary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                        }
                    }
                    .width(min: 200, ideal: 280)

                    TableColumn(L("总计"), value: \.totalTokens) { row in
                        Text(PulseDateHelpers.formatCompactTokens(row.totalTokens, unitStyle: unit))
                            .font(.caption.weight(.semibold).monospacedDigit())
                    }
                    .width(min: 76, ideal: 92)
                    .alignment(.trailing)

                    TableColumn("API", value: \.estimatedUSD) { row in
                        Text(row.project.costLabel(currency: cur, rate: rate))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    .width(min: 74, ideal: 90)
                    .alignment(.trailing)

                    TableColumn(L("缓存命中"), value: \.cacheHitRate) { row in
                        Text(row.cacheHitRate > 0 ? String(format: "%.0f%%", row.cacheHitRate * 100) : "—")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    .width(min: 66, ideal: 76)
                    .alignment(.trailing)

                    TableColumn(L("活跃天数"), value: \.activeDays) { row in
                        Text(L("\(row.activeDays) 天"))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    .width(min: 64, ideal: 74)
                    .alignment(.trailing)

                    TableColumn(L("会话"), value: \.sessionCount) { row in
                        Text("\(row.sessionCount)")
                            .font(.caption.monospacedDigit())
                    }
                    .width(min: 48, ideal: 60)
                    .alignment(.trailing)
                }
                .onChange(of: ui.selectedProjectId) { _, newValue in
                    if newValue != nil { ui.showInspector = true }
                }
                .contextMenu(forSelectionType: String.self) { ids in
                    if let id = ids.first, let row = rows.first(where: { $0.id == id }) {
                        let p = row.project
                        let matchingGroup = appState.projectGroups.first { "group:\($0.id)" == p.id }
                        Button(L("筛选项目会话")) {
                            ui.openSessions()
                            appState.selectedProject = p.choice
                            Task { await appState.reloadReports(refreshData: false) }
                        }
                        Button(L("查看项目详情")) { ui.inspectingProject = p }
                        if let first = p.paths.first {
                            Button(L("在访达中显示")) {
                                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: first)])
                            }
                            Button(L("拷贝路径")) {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(first, forType: .string)
                                ui.statusBanner = StatusNote(L("已拷贝项目路径"))
                            }
                        }
                        if let g = matchingGroup {
                            Divider()
                            Button(L("编辑项目组…")) {
                                ui.editingGroup = g
                                ui.groupEditorState = GroupEditorState(existing: g)
                                ui.showGroupEditor = true
                            }
                            Button(L("删除项目组"), role: .destructive) {
                                Task { await appState.deleteProjectGroup(id: g.id) }
                            }
                        }
                    }
                } primaryAction: { ids in
                    if let id = ids.first, let row = rows.first(where: { $0.id == id }) {
                        ui.inspectingProject = row.project
                    }
                }
                .frame(height: min(420, max(180, CGFloat(rows.count) * 32 + 36)))
            }
        }
    }
}
