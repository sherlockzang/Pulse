import AppKit
import PulseCore
import SwiftUI
import UniformTypeIdentifiers

struct InsightsDashboardView: View {
    @Bindable var appState: PulseAppState
    @Bindable var ui: DashboardUIState
    var embedsScrollView: Bool = true
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        if embedsScrollView {
            ScrollView {
                content.padding(20)
            }
            .navigationTitle("深度洞察")
        } else {
            content
        }
    }

    private var content: some View {
        LazyVStack(alignment: .leading, spacing: 14) {
            // Session Performance (DSH / Codex timed events)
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
            .bentoCard()

            // Reasoning Depth & Model × Effort Ranking
            VStack(alignment: .leading, spacing: 10) {
                Text("模型 × 推理强度排行（含 P50 / P90 / Max 分布）")
                    .font(.headline)
                if appState.activeReport.modelEfforts.isEmpty {
                    Text("当前时间范围暂无数据。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 4)
                } else {
                    LazyVStack(spacing: 0) {
                        HStack(spacing: 8) {
                            Text("模型").frame(width: 170, alignment: .leading)
                            Text("推理强度").frame(width: 68, alignment: .leading)
                            Text("会话").frame(width: 44, alignment: .trailing)
                            Text("总 Token").frame(width: 78, alignment: .trailing)
                            Text("P50").frame(width: 68, alignment: .trailing)
                            Text("P90").frame(width: 68, alignment: .trailing)
                            Text("Max").frame(width: 68, alignment: .trailing)
                            Spacer()
                            Text("估算/会话").frame(width: 78, alignment: .trailing)
                        }
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                        PulseHairline(horizontalInset: 8)

                        detailPager(appState.activeReport.modelEfforts.count, page: $ui.effortPage)
                        ForEach(detailSlice(appState.activeReport.modelEfforts, page: ui.effortPage)) { row in
                            let effTint = PulseTheme.effortTint(row.effort)
                            HStack(spacing: 8) {
                                Text(row.modelId)
                                    .font(.caption.monospaced())
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                    .frame(width: 170, alignment: .leading)
                                HStack {
                                    Text(PulseTheme.localizedEffort(row.effort))
                                        .font(.system(size: 10.5, weight: .semibold))
                                        .foregroundStyle(effTint)
                                        .padding(.horizontal, 7)
                                        .padding(.vertical, 2)
                                        .background(effTint.opacity(0.14), in: Capsule())
                                    Spacer(minLength: 0)
                                }
                                .frame(width: 68, alignment: .leading)
                                Text("\(row.sessions)").monospacedDigit().frame(width: 44, alignment: .trailing)
                                Text(PulseDateHelpers.formatCompactTokens(row.totalTokens, unitStyle: appState.preferences.tokenUnitStyle))
                                    .fontWeight(.semibold)
                                    .monospacedDigit()
                                    .frame(width: 78, alignment: .trailing)
                                Text(PulseDateHelpers.formatCompactTokens(row.p50Tokens, unitStyle: appState.preferences.tokenUnitStyle))
                                    .monospacedDigit().foregroundStyle(.secondary).frame(width: 68, alignment: .trailing)
                                Text(PulseDateHelpers.formatCompactTokens(row.p90Tokens, unitStyle: appState.preferences.tokenUnitStyle))
                                    .monospacedDigit().foregroundStyle(.secondary).frame(width: 68, alignment: .trailing)
                                Text(PulseDateHelpers.formatCompactTokens(row.maxTokens, unitStyle: appState.preferences.tokenUnitStyle))
                                    .monospacedDigit().foregroundStyle(.secondary).frame(width: 68, alignment: .trailing)
                                Spacer()
                                Text(PulseDateHelpers.formatCurrency(row.costPerSessionUSD, currency: appState.preferences.currency, rateFromUSD: appState.exchangeRates[appState.preferences.currency]))
                                    .monospacedDigit()
                                    .frame(width: 78, alignment: .trailing)
                            }
                            .font(.caption)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 7)
                            PulseHairline(horizontalInset: 8)
                        }
                    }
                }
            }
            .bentoCard()

            // Project Context Compaction Habits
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
                        detailPager(appState.activeReport.projectHabits.count, page: $ui.habitPage)
                        ForEach(detailSlice(appState.activeReport.projectHabits, page: ui.habitPage)) { h in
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
                            .padding(.horizontal, 8)
                            .padding(.vertical, 8)
                            PulseHairline(horizontalInset: 8)
                        }
                    }
                }
            }
            .bentoCard()
        }
    }

    private func perfMetric(_ title: String, _ value: String, _ sub: String, _ tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value)
                .font(.system(size: 19, weight: .bold, design: .rounded).monospacedDigit())
                .foregroundStyle(tint)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
            Text(sub).font(.caption2).foregroundStyle(.tertiary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(11)
        .background(PulseTheme.insetSurface(for: colorScheme), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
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
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        if embedsScrollView {
            ScrollView {
                content.padding(20)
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
                // macOS System Settings Storage-style Proportional Breakdown Bar
                let grouped = Dictionary(grouping: snap.categories, by: \.toolName)
                    .map { (tool: $0.key, bytes: $0.value.reduce(Int64(0)) { $0 + $1.bytes }) }
                    .filter { $0.bytes > 0 }
                    .sorted { $0.bytes > $1.bytes }
                let totalDenom = max(Int64(1), snap.totalBytes)

                VStack(alignment: .leading, spacing: 12) {
                    HStack(alignment: .firstTextBaseline) {
                        Text("本地 AI 数据总占用")
                            .font(.headline)
                        Spacer()
                        Text(ByteCountFormatter.string(fromByteCount: snap.totalBytes, countStyle: .file))
                            .font(.system(size: 22, weight: .bold, design: .rounded).monospacedDigit())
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
                    .frame(height: 16)
                    .background(PulseTheme.insetSurface(for: colorScheme))
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))

                    HStack(spacing: 16) {
                        ForEach(Array(grouped.enumerated()), id: \.element.tool) { idx, item in
                            HStack(spacing: 5) {
                                RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                                    .fill(PulseTheme.chartPalette[idx % PulseTheme.chartPalette.count])
                                    .frame(width: 9, height: 9)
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
                .bentoCard()

                VStack(alignment: .leading, spacing: 10) {
                    Text("各工具目录明细")
                        .font(.headline)
                    LazyVStack(spacing: 0) {
                        ForEach(snap.categories) { c in
                            let rColor = riskColor(c.risk)
                            HStack(spacing: 12) {
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 6) {
                                        Text(c.toolName)
                                            .font(.subheadline.weight(.semibold))
                                        Text(c.categoryName)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                        Text(c.risk.localizedLabel)
                                            .font(.caption2.weight(.medium))
                                            .foregroundStyle(rColor)
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 1.5)
                                            .background(rColor.opacity(0.14), in: Capsule())
                                    }
                                    Text(c.path)
                                        .font(.caption2.monospaced())
                                        .foregroundStyle(.tertiary)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                }
                                Spacer()
                                Text("\(c.fileCount) 文件")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                                Text(ByteCountFormatter.string(fromByteCount: c.bytes, countStyle: .file))
                                    .font(.subheadline.monospacedDigit().weight(.medium))
                                    .frame(width: 84, alignment: .trailing)
                                Button("在访达中显示") {
                                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: c.path)])
                                }
                                .font(.caption)
                                .controlSize(.small)
                            }
                            .padding(.vertical, 8)
                            .padding(.horizontal, 8)
                            PulseHairline(horizontalInset: 8)
                        }
                    }
                }
                .bentoCard()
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
