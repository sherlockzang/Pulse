import AppKit
import PulseCore
import SwiftUI
import UniformTypeIdentifiers

struct EffortTableRow: Identifiable, Sendable {
    let id: String
    let modelId: String
    let effort: String
    let effortLabel: String
    let sessions: Int
    let totalTokens: Int64
    let p50Tokens: Int64
    let p90Tokens: Int64
    let maxTokens: Int64
    let costPerSessionUSD: Double
    let summary: ModelEffortSummary
}

struct StorageTableRow: Identifiable, Sendable {
    let id: String
    let toolName: String
    let categoryName: String
    let risk: StorageCleanupRisk
    let riskLabel: String
    let path: String
    let fileCount: Int
    let bytes: Int64
}

struct InsightsDashboardView: View {
    @Bindable var appState: PulseAppState
    @Bindable var ui: DashboardUIState
    var embedsScrollView: Bool = true

    var body: some View {
        if embedsScrollView {
            ScrollView {
                content.padding()
            }
            .navigationTitle(L("深度洞察"))
        } else {
            content
        }
    }

    private var effortRows: [EffortTableRow] {
        appState.activeReport.modelEfforts
            .map { row in
                EffortTableRow(
                    id: row.id,
                    modelId: row.modelId,
                    effort: row.effort,
                    effortLabel: PulseTheme.localizedEffort(row.effort),
                    sessions: row.sessions,
                    totalTokens: row.totalTokens,
                    p50Tokens: row.p50Tokens,
                    p90Tokens: row.p90Tokens,
                    maxTokens: row.maxTokens,
                    costPerSessionUSD: row.costPerSessionUSD,
                    summary: row
                )
            }
            .sorted(using: ui.effortSortOrder)
    }

    private var content: some View {
        LazyVStack(alignment: .leading, spacing: 14) {
            GroupBox {
                VStack(alignment: .leading, spacing: 12) {
                    Text(L("生成速度与等待时间"))
                        .font(.headline)
                    let perf = appState.activeReport.sessionPerf
                    if perf.timedEventCount == 0 {
                        Text(L("所选时段没有带计时的记录。目前只有 DeepSeek Harness 的日志会写入首 Token 等待时间和生成速度。"))
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .padding(.vertical, 4)
                    } else {
                        HStack(spacing: 10) {
                            perfMetric(L("样本数"), L("\(perf.timedEventCount.formatted()) 次"), L("只含完整结束的输出"), .primary)
                            perfMetric(L("首 Token 等待"), perf.medianTTFTMs.map { String(format: L("%.2f 秒"), $0 / 1000) } ?? "—", L("中位数"), .primary)
                            perfMetric(L("首 Token 等待"), perf.avgTTFTMs.map { String(format: L("%.2f 秒"), $0 / 1000) } ?? "—", L("平均值"), .primary)
                            perfMetric(L("生成速度"), perf.medianTokensPerSec.map { String(format: L("%.0f Token/秒"), $0) } ?? "—", L("中位数，含推理"), .primary)
                            perfMetric(L("生成速度"), perf.avgTokensPerSec.map { String(format: L("%.0f Token/秒"), $0) } ?? "—", L("平均值，含推理"), .primary)
                        }
                    }
                }
                .padding(6)
            }

            GroupBox {
                VStack(alignment: .leading, spacing: 10) {
                    Text(L("模型与推理强度")).help(L("每个会话的 Token 用量分布：一半的会话不超过中位数，九成不超过 P90"))
                        .font(.headline)
                    let rows = effortRows
                    if rows.isEmpty {
                        ContentUnavailableView(L("当前时间范围暂无数据"), systemImage: "chart.bar.doc.horizontal")
                            .frame(maxWidth: .infinity, minHeight: 120)
                    } else {
                        Table(rows, selection: $ui.selectedEffortId, sortOrder: $ui.effortSortOrder) {
                            TableColumn(L("模型"), value: \.modelId) { row in
                                Text(TrendColumns.name(row.modelId))
                                    .font(.callout)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                            .width(min: 150, ideal: 210)

                            TableColumn(L("推理强度"), value: \.effortLabel) { row in
                                Text(row.effortLabel).font(.callout).foregroundStyle(.secondary)
                            }
                            .width(min: 68, ideal: 80)

                            TableColumn(L("会话"), value: \.sessions) { row in
                                Text("\(row.sessions)")
                                    .font(.caption.monospacedDigit())
                            }
                            .width(min: 48, ideal: 58)
                            .alignment(.trailing)

                            TableColumn(L("总 Token"), value: \.totalTokens) { row in
                                Text(PulseDateHelpers.formatCompactTokens(row.totalTokens, unitStyle: appState.preferences.tokenUnitStyle))
                                    .font(.caption.weight(.semibold).monospacedDigit())
                            }
                            .width(min: 76, ideal: 90)
                            .alignment(.trailing)

                            TableColumn(L("会话中位"), value: \.p50Tokens) { row in
                                Text(PulseDateHelpers.formatCompactTokens(row.p50Tokens, unitStyle: appState.preferences.tokenUnitStyle))
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                            .width(min: 64, ideal: 76)
                            .alignment(.trailing)

                            TableColumn(L("会话 P90"), value: \.p90Tokens) { row in
                                Text(PulseDateHelpers.formatCompactTokens(row.p90Tokens, unitStyle: appState.preferences.tokenUnitStyle))
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                            .width(min: 64, ideal: 76)
                            .alignment(.trailing)

                            TableColumn(L("会话最大"), value: \.maxTokens) { row in
                                Text(PulseDateHelpers.formatCompactTokens(row.maxTokens, unitStyle: appState.preferences.tokenUnitStyle))
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                            .width(min: 64, ideal: 76)
                            .alignment(.trailing)

                            TableColumn(L("估算/会话"), value: \.costPerSessionUSD) { row in
                                EstimateLabel(text: row.summary.costPerSessionLabel(currency: appState.preferences.currency, rate: appState.exchangeRates[appState.preferences.currency]))
                            }
                            .width(min: 74, ideal: 88)
                            .alignment(.trailing)
                        }
                        .contextMenu(forSelectionType: String.self) { ids in
                            if let id = ids.first, let row = rows.first(where: { $0.id == id }) {
                                Button(L("拷贝模型名")) {
                                    NSPasteboard.general.clearContents()
                                    NSPasteboard.general.setString(row.modelId, forType: .string)
                                    ui.statusBanner = StatusNote(L("已拷贝模型名"))
                                }
                            }
                        }
                        .frame(height: PulseTheme.tableHeight(rows: rows.count, limit: 380))
                    }
                }
                .padding(6)
            }

            GroupBox {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(L("项目的会话长度与上下文压缩")).font(.headline)
                        Spacer()
                        Text(L("只有 Codex 的日志记录压缩次数")).font(.caption).foregroundStyle(.secondary)
                    }
                    let habits = appState.activeReport.projectHabits.sorted { $0.riskLevel.needsAttention && !$1.riskLevel.needsAttention }
                    if habits.isEmpty {
                        Text(L("所选时段没有可归类到项目的会话。"))
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .padding(.vertical, 4)
                    } else {
                        LazyVStack(spacing: 0) {
                            ForEach(habits) { h in
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack(spacing: 10) {
                                        Text(h.displayName).lineLimit(1).truncationMode(.middle)
                                        if h.riskLevel.needsAttention {
                                            Text(h.riskLevel.localizedLabel)
                                                .font(.caption2.weight(.semibold))
                                                .foregroundStyle(PulseTheme.warmAmber)
                                                .padding(.horizontal, 7)
                                                .padding(.vertical, 2)
                                                .background(PulseTheme.warmAmber.opacity(0.14), in: Capsule())
                                                .fixedSize()
                                        }
                                        Spacer(minLength: 8)
                                        Text(habitFacts(h)).font(.caption).foregroundStyle(.secondary).fixedSize()
                                        Text(PulseDateHelpers.formatCompactTokens(h.totalTokens, unitStyle: appState.preferences.tokenUnitStyle))
                                            .fontWeight(.medium)
                                            .frame(width: 82, alignment: .trailing)
                                    }
                                    .font(.callout).monospacedDigit()
                                    if h.riskLevel.needsAttention {
                                        Text(h.riskLevel.recommendation).font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                                .padding(.vertical, 7)
                                Divider()
                            }
                        }
                    }
                }
                .padding(6)
            }
        }
    }

    private func perfMetric(_ title: String, _ value: String, _ sub: String, _ tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value)
                .font(.title3.weight(.bold).monospacedDigit())
                .fontDesign(.rounded)
                .foregroundStyle(tint)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
            Text(sub).font(.caption2).foregroundStyle(.tertiary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .background(PulseTheme.insetSurface, in: PulseTheme.concentricShape)
    }

    /// Only what the tools actually wrote down. A missing count is left out rather than shown as zero.
    private func habitFacts(_ h: ProjectHabitSummary) -> String {
        var parts = [L("\(h.sessions) 个会话")]
        if h.turnSessions > 0, h.turns > 0 { parts.append(L("\(h.turns.formatted()) 轮")) }
        parts.append(h.compactionSessions > 0 ? L("压缩 \(h.compactionCount) 次") : L("压缩未记录"))
        return parts.joined(separator: " · ")
    }
}

struct LocalStorageView: View {
    @Bindable var appState: PulseAppState
    @Bindable var ui: DashboardUIState
    var embedsScrollView: Bool = true

    var body: some View {
        if embedsScrollView {
            ScrollView {
                content.padding()
            }
            .navigationTitle(L("本地存储"))
            .task {
                if appState.diskSnapshot == nil {
                    await appState.scanLocalStorage()
                }
            }
        } else {
            content
                .task {
                    if appState.diskSnapshot == nil {
                        await appState.scanLocalStorage()
                    }
                }
        }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(L("扫描各 AI 工具在本地磁盘上的日志与数据库占用（严格只读，绝不自动删除）。"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                if let snap = appState.diskSnapshot {
                    Button(L("导出 Markdown 报告…")) {
                        exportMarkdown(snap)
                    }
                }
                Button(appState.isScanningDisk ? L("扫描中…") : L("重新扫描")) {
                    Task { await appState.scanLocalStorage() }
                }
                .disabled(appState.isScanningDisk)
            }
            .controlSize(.small)

            if let banner = ui.storageBanner {
                Text(banner).font(.caption).foregroundStyle(.secondary)
            }

            if let snap = appState.diskSnapshot {
                let grouped = Dictionary(grouping: snap.categories, by: \.toolName)
                    .map { (tool: $0.key, bytes: $0.value.reduce(Int64(0)) { $0 + $1.bytes }) }
                    .filter { $0.bytes > 0 }
                    .sorted { $0.bytes > $1.bytes }
                let totalDenom = max(Int64(1), snap.totalBytes)
                let tableRows = snap.categories.map { c in
                    StorageTableRow(
                        id: c.id,
                        toolName: c.toolName,
                        categoryName: c.categoryName,
                        risk: c.risk,
                        riskLabel: c.risk.localizedLabel,
                        path: c.path,
                        fileCount: c.fileCount,
                        bytes: c.bytes
                    )
                }.sorted(using: ui.storageSortOrder)

                GroupBox {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack(alignment: .firstTextBaseline) {
                            Text(L("本地 AI 数据总占用"))
                                .font(.headline)
                            Spacer()
                            Text(ByteCountFormatter.string(fromByteCount: snap.totalBytes, countStyle: .file))
                                .font(.title2.weight(.bold).monospacedDigit())
                                .fontDesign(.rounded)
                            Text(L("· \(snap.totalFiles) 文件 · \(snap.categories.count) 目录"))
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }

                        GeometryReader { geo in
                            HStack(spacing: 2) {
                                ForEach(Array(grouped.enumerated()), id: \.element.tool) { idx, item in
                                    let frac = CGFloat(item.bytes) / CGFloat(totalDenom)
                                    Rectangle()
                                        .fill(PulseTheme.seriesColor(idx < PulseTheme.seriesCount ? idx : nil))
                                        .frame(width: max(4, geo.size.width * frac))
                                }
                            }
                        }
                        .frame(height: 14)
                        .background(PulseTheme.insetSurface)
                        .clipShape(Capsule())

                        HStack(spacing: 16) {
                            ForEach(Array(grouped.enumerated()), id: \.element.tool) { idx, item in
                                HStack(spacing: 5) {
                                    Circle()
                                        .fill(PulseTheme.seriesColor(idx < PulseTheme.seriesCount ? idx : nil))
                                        .frame(width: 8, height: 8)
                                    Text(item.tool)
                                        .font(.caption.weight(.medium))
                                    Text(ByteCountFormatter.string(fromByteCount: item.bytes, countStyle: .file))
                                        .font(.caption2.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                        }
                    }
                    .padding(6)
                }

                GroupBox {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(L("各工具目录明细"))
                            .font(.headline)
                        Table(tableRows, selection: $ui.selectedStorageId, sortOrder: $ui.storageSortOrder) {
                            TableColumn(L("工具"), value: \.toolName) { r in
                                Text(r.toolName)
                                    .font(.caption.weight(.semibold))
                            }
                            .width(min: 90, ideal: 110)

                            TableColumn(L("类别"), value: \.categoryName) { r in
                                Text(r.categoryName)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            .width(min: 100, ideal: 130)

                            TableColumn(L("风险"), value: \.riskLabel) { r in
                                let rColor = riskColor(r.risk)
                                Text(r.riskLabel)
                                    .font(.caption2.weight(.medium))
                                    .foregroundStyle(rColor)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(rColor.opacity(0.14), in: Capsule())
                            }
                            .width(min: 76, ideal: 90)

                            TableColumn(L("路径"), value: \.path) { r in
                                Text(r.path)
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(.tertiary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                            .width(min: 180, ideal: 230)

                            TableColumn(L("文件数"), value: \.fileCount) { r in
                                Text("\(r.fileCount)")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                            .width(min: 56, ideal: 70)
                            .alignment(.trailing)

                            TableColumn(L("占用"), value: \.bytes) { r in
                                Text(ByteCountFormatter.string(fromByteCount: r.bytes, countStyle: .file))
                                    .font(.caption.monospacedDigit().weight(.medium))
                            }
                            .width(min: 76, ideal: 92)
                            .alignment(.trailing)
                        }
                        .contextMenu(forSelectionType: String.self) { ids in
                            if let id = ids.first, let r = tableRows.first(where: { $0.id == id }) {
                                Button(L("在访达中显示")) {
                                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: r.path)])
                                }
                                Button(L("拷贝路径")) {
                                    NSPasteboard.general.clearContents()
                                    NSPasteboard.general.setString(r.path, forType: .string)
                                    ui.storageBanner = L("已拷贝目录路径")
                                }
                            }
                        } primaryAction: { ids in
                            if let id = ids.first, let r = tableRows.first(where: { $0.id == id }) {
                                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: r.path)])
                            }
                        }
                        .frame(height: PulseTheme.tableHeight(rows: tableRows.count, limit: 420))
                    }
                    .padding(6)
                }
            } else {
                ProgressView(L("正在扫描本地存储…"))
                    .frame(maxWidth: .infinity, minHeight: 180)
            }
        }
    }

    private func riskColor(_ risk: StorageCleanupRisk) -> Color {
        switch risk {
        case .safeToClear: PulseTheme.emerald
        case .reviewFirst: PulseTheme.warmAmber
        case .doNotClean: PulseTheme.coralRose
        }
    }

    private func exportMarkdown(_ snap: DiskStorageSnapshot) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "pulse-storage-report.md"
        panel.allowedContentTypes = [.plainText]
        if panel.runModal() == .OK, let url = panel.url {
            try? snap.markdownReport().data(using: .utf8)?.write(to: url, options: .atomic)
            ui.storageBanner = L("已导出存储报告至 \(url.lastPathComponent)")
        }
    }
}
