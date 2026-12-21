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
            .navigationTitle("深度洞察")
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
                    costPerSessionUSD: row.costPerSessionUSD
                )
            }
            .sorted(using: ui.effortSortOrder)
    }

    private var content: some View {
        LazyVStack(alignment: .leading, spacing: 14) {
            GroupBox {
                VStack(alignment: .leading, spacing: 12) {
                    Text("生成速度与首字延迟（TTFT / tok/s）")
                        .font(.headline)
                    let perf = appState.activeReport.sessionPerf
                    if perf.timedEventCount == 0 {
                        Text("当前时间范围暂无带精确流式计时的事件（DeepSeek Harness DSH 会话会自动记录 TTFT 与生成速率）。")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .padding(.vertical, 4)
                    } else {
                        HStack(spacing: 10) {
                            perfMetric("样本数", "\(perf.timedEventCount) 次", "仅含非中断完整输出", .primary)
                            perfMetric("平均 TTFT", perf.avgTTFTMs.map { String(format: "%.0f ms", $0) } ?? "—", "首字响应时间", PulseTheme.sapphire)
                            perfMetric("中位 TTFT", perf.medianTTFTMs.map { String(format: "%.0f ms", $0) } ?? "—", "P50 延迟", PulseTheme.oceanTeal)
                            perfMetric("平均吞吐", perf.avgTokensPerSec.map { String(format: "%.1f tok/s", $0) } ?? "—", "输出+推理速率", PulseTheme.emerald)
                            perfMetric("中位吞吐", perf.medianTokensPerSec.map { String(format: "%.1f tok/s", $0) } ?? "—", "P50 吞吐", PulseTheme.irisIndigo)
                        }
                    }
                }
                .padding(6)
            }

            GroupBox {
                VStack(alignment: .leading, spacing: 10) {
                    Text("模型 × 推理强度排行（含 P50 / P90 / Max 分布）")
                        .font(.headline)
                    let rows = effortRows
                    if rows.isEmpty {
                        ContentUnavailableView("当前时间范围暂无数据", systemImage: "chart.bar.doc.horizontal")
                            .frame(maxWidth: .infinity, minHeight: 120)
                    } else {
                        Table(rows, selection: $ui.selectedEffortId, sortOrder: $ui.effortSortOrder) {
                            TableColumn("模型", value: \.modelId) { row in
                                Text(row.modelId)
                                    .font(.caption.monospaced())
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                            .width(min: 150, ideal: 210)

                            TableColumn("推理强度", value: \.effortLabel) { row in
                                let effTint = PulseTheme.effortTint(row.effort)
                                Text(row.effortLabel)
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(effTint)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2)
                                    .background(effTint.opacity(0.14), in: Capsule())
                            }
                            .width(min: 68, ideal: 80)

                            TableColumn("会话", value: \.sessions) { row in
                                Text("\(row.sessions)")
                                    .font(.caption.monospacedDigit())
                            }
                            .width(min: 48, ideal: 58)
                            .alignment(.trailing)

                            TableColumn("总 Token", value: \.totalTokens) { row in
                                Text(PulseDateHelpers.formatCompactTokens(row.totalTokens, unitStyle: appState.preferences.tokenUnitStyle))
                                    .font(.caption.weight(.semibold).monospacedDigit())
                            }
                            .width(min: 76, ideal: 90)
                            .alignment(.trailing)

                            TableColumn("P50", value: \.p50Tokens) { row in
                                Text(PulseDateHelpers.formatCompactTokens(row.p50Tokens, unitStyle: appState.preferences.tokenUnitStyle))
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                            .width(min: 64, ideal: 76)
                            .alignment(.trailing)

                            TableColumn("P90", value: \.p90Tokens) { row in
                                Text(PulseDateHelpers.formatCompactTokens(row.p90Tokens, unitStyle: appState.preferences.tokenUnitStyle))
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                            .width(min: 64, ideal: 76)
                            .alignment(.trailing)

                            TableColumn("Max", value: \.maxTokens) { row in
                                Text(PulseDateHelpers.formatCompactTokens(row.maxTokens, unitStyle: appState.preferences.tokenUnitStyle))
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                            .width(min: 64, ideal: 76)
                            .alignment(.trailing)

                            TableColumn("估算/会话", value: \.costPerSessionUSD) { row in
                                Text(PulseDateHelpers.formatCurrency(row.costPerSessionUSD, currency: appState.preferences.currency, rateFromUSD: appState.exchangeRates[appState.preferences.currency]))
                                    .font(.caption.monospacedDigit())
                            }
                            .width(min: 74, ideal: 88)
                            .alignment(.trailing)
                        }
                        .contextMenu(forSelectionType: String.self) { ids in
                            if let id = ids.first, let row = rows.first(where: { $0.id == id }) {
                                Button("拷贝模型名") {
                                    NSPasteboard.general.clearContents()
                                    NSPasteboard.general.setString(row.modelId, forType: .string)
                                    ui.statusBanner = "已拷贝模型名"
                                }
                            }
                        }
                        .frame(height: min(380, max(160, CGFloat(rows.count) * 28 + 36)))
                    }
                }
                .padding(6)
            }

            GroupBox {
                VStack(alignment: .leading, spacing: 10) {
                    Text("项目上下文习惯与压缩风险分析")
                        .font(.headline)
                    if appState.activeReport.projectHabits.isEmpty {
                        Text("当前时间范围暂无项目习惯统计。")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .padding(.vertical, 4)
                    } else {
                        LazyVStack(spacing: 0) {
                            ForEach(appState.activeReport.projectHabits) { h in
                                let rColor = riskColor(h.riskLevel)
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack(spacing: 10) {
                                        Text(h.displayName)
                                            .font(.subheadline.weight(.medium))
                                        Text(h.riskLevel.localizedLabel)
                                            .font(.caption2.weight(.semibold))
                                            .foregroundStyle(rColor)
                                            .padding(.horizontal, 7)
                                            .padding(.vertical, 2)
                                            .background(rColor.opacity(0.14), in: Capsule())
                                        Spacer()
                                        Text("\(h.sessions) 会话 · \(h.turns) 轮 · 压缩 \(h.compactionCount) 次")
                                            .font(.caption.monospacedDigit())
                                            .foregroundStyle(.secondary)
                                        Text(PulseDateHelpers.formatCompactTokens(h.totalTokens, unitStyle: appState.preferences.tokenUnitStyle))
                                            .font(.subheadline.monospacedDigit().weight(.semibold))
                                            .frame(width: 82, alignment: .trailing)
                                    }
                                    Text(h.riskLevel.recommendation)
                                        .font(.caption2)
                                        .foregroundStyle(.tertiary)
                                }
                                .padding(.vertical, 8)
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

    private func riskColor(_ risk: CompactionRiskLevel) -> Color {
        switch risk {
        case .frequent: PulseTheme.coralRose
        case .longRunning: PulseTheme.warmAmber
        case .wellSplit: PulseTheme.emerald
        case .healthy: PulseTheme.oceanTeal
        }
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
            .navigationTitle("本地存储")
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
                Text("扫描各 AI 工具在本地磁盘上的日志与数据库占用（严格只读，绝不自动删除）。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                if let snap = appState.diskSnapshot {
                    Button("导出 Markdown 报告…") {
                        exportMarkdown(snap)
                    }
                }
                Button(appState.isScanningDisk ? "扫描中…" : "重新扫描") {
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
                            Text("本地 AI 数据总占用")
                                .font(.headline)
                            Spacer()
                            Text(ByteCountFormatter.string(fromByteCount: snap.totalBytes, countStyle: .file))
                                .font(.title2.weight(.bold).monospacedDigit())
                                .fontDesign(.rounded)
                            Text("· \(snap.totalFiles) 文件 · \(snap.categories.count) 目录")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }

                        GeometryReader { geo in
                            HStack(spacing: 2) {
                                ForEach(Array(grouped.enumerated()), id: \.element.tool) { idx, item in
                                    let frac = CGFloat(item.bytes) / CGFloat(totalDenom)
                                    Rectangle()
                                        .fill(PulseTheme.chartPalette[idx % PulseTheme.chartPalette.count])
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
                                        .fill(PulseTheme.chartPalette[idx % PulseTheme.chartPalette.count])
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
                        Text("各工具目录明细")
                            .font(.headline)
                        Table(tableRows, selection: $ui.selectedStorageId, sortOrder: $ui.storageSortOrder) {
                            TableColumn("工具", value: \.toolName) { r in
                                Text(r.toolName)
                                    .font(.caption.weight(.semibold))
                            }
                            .width(min: 90, ideal: 110)

                            TableColumn("类别", value: \.categoryName) { r in
                                Text(r.categoryName)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            .width(min: 100, ideal: 130)

                            TableColumn("风险", value: \.riskLabel) { r in
                                let rColor = riskColor(r.risk)
                                Text(r.riskLabel)
                                    .font(.caption2.weight(.medium))
                                    .foregroundStyle(rColor)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(rColor.opacity(0.14), in: Capsule())
                            }
                            .width(min: 76, ideal: 90)

                            TableColumn("路径", value: \.path) { r in
                                Text(r.path)
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(.tertiary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                            .width(min: 180, ideal: 280)

                            TableColumn("文件数", value: \.fileCount) { r in
                                Text("\(r.fileCount)")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                            .width(min: 56, ideal: 70)
                            .alignment(.trailing)

                            TableColumn("占用", value: \.bytes) { r in
                                Text(ByteCountFormatter.string(fromByteCount: r.bytes, countStyle: .file))
                                    .font(.caption.monospacedDigit().weight(.medium))
                            }
                            .width(min: 76, ideal: 92)
                            .alignment(.trailing)
                        }
                        .contextMenu(forSelectionType: String.self) { ids in
                            if let id = ids.first, let r = tableRows.first(where: { $0.id == id }) {
                                Button("在访达中显示") {
                                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: r.path)])
                                }
                                Button("拷贝路径") {
                                    NSPasteboard.general.clearContents()
                                    NSPasteboard.general.setString(r.path, forType: .string)
                                    ui.storageBanner = "已拷贝目录路径"
                                }
                            }
                        } primaryAction: { ids in
                            if let id = ids.first, let r = tableRows.first(where: { $0.id == id }) {
                                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: r.path)])
                            }
                        }
                        .frame(height: min(420, max(180, CGFloat(tableRows.count) * 28 + 36)))
                    }
                    .padding(6)
                }
            } else {
                ProgressView("正在扫描本地存储…")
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
            ui.storageBanner = "已导出存储报告至 \(url.lastPathComponent)"
        }
    }
}
