import AppKit
import PulseCore
import SwiftUI

// MARK: - 1. Native Table Row Wrappers (Dashboard)

struct DailyTableRow: Identifiable, Sendable {
    let id: String
    let bucket: TimeBucketSummary
    let label: String
    let tooltip: String
    let startDate: Date
    let totalTokens: Int64
    let freshInputTokens: Int64
    let outputTokens: Int64
    let cachedInputTokens: Int64
    let reasoningTokens: Int64
    let eventCount: Int
}

struct ModelTableRow: Identifiable, Sendable {
    let id: String
    let model: ModelSummary
    let modelId: String
    let provider: ProviderID
    let providerName: String
    let share: Double
    let totalTokens: Int64
    let cacheHitRate: Double
    let estimatedUSD: Double
    let isPriced: Bool
    let eventCount: Int
}

struct ProjectTableRow: Identifiable, Sendable {
    let id: String
    let project: ProjectSummary
    let displayName: String
    let primaryPath: String
    let isGroup: Bool
    let totalTokens: Int64
    let estimatedUSD: Double
    let isPriced: Bool
    let cacheHitRate: Double
    let activeDays: Int
    let sessionCount: Int
}

struct SessionTableRow: Identifiable, Sendable {
    let session: SessionSummary
    /// Tells projects of the same name apart.
    let folder: String?
    /// Below zero when there was no input to cache, so that these sort last.
    let cacheHitRate: Double

    var id: String { session.id }
    var projectName: String { session.projectDisplayName }
    var primaryModel: String { session.primaryModel }
    var totalTokens: Int64 { session.totalTokens }
    var estimatedUSD: Double { session.estimatedAPIEquivalentUSD }
    var eventCount: Int { session.eventCount }
    var tokensPerCall: Int64 { session.tokensPerCall }
    var lastActive: Date { session.lastActive }

    init(_ session: SessionSummary) {
        self.session = session
        folder = session.projectPath.flatMap { $0.isEmpty ? nil : ($0 as NSString).abbreviatingWithTildeInPath }
        cacheHitRate = session.inputTokens > 0 ? session.cacheHitRate : -1
    }
}

// MARK: - 2. Model & Project Native Inspector Panels

struct ModelInspectorPanel: View {
    let model: ModelSummary
    let rule: PricingRule?
    let periodTotalTokens: Int64
    let currency: CurrencyCode
    let exchangeRate: Double?
    let unitStyle: TokenUnitStyle
    var onConfigurePricing: () -> Void
    var onFilterSessions: () -> Void
    var onCopyNotice: ((String) -> Void)? = nil

    var body: some View {
        let fresh = max(0, model.inputTokens - model.cachedInputTokens - model.cacheWriteTokens)
        let share = periodTotalTokens > 0 ? Double(model.totalTokens) / Double(periodTotalTokens) * 100 : 0
        let hitRate = model.inputTokens > 0 ? Double(model.cachedInputTokens) / Double(model.inputTokens) * 100 : 0

        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .top, spacing: 10) {
                    ProviderIconView(provider: model.provider, size: 22, colored: true)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(model.modelId)
                            .font(.headline.monospaced())
                            .lineLimit(2)
                            .textSelection(.enabled)
                        Text(model.provider.displayName)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 4)
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(model.modelId, forType: .string)
                        onCopyNotice?(L("已拷贝模型名称"))
                    } label: {
                        Image(systemName: "doc.on.doc")
                    }
                    .help(L("拷贝模型名称"))
                }

                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                    InspectorTile(L("总 Token"), PulseDateHelpers.formatCompactTokens(model.totalTokens, unitStyle: unitStyle), .primary)
                    InspectorTile(L("周期占比"), String(format: "%.1f%%", share), PulseTheme.sapphire)
                    InspectorTile(L("缓存命中率"), model.inputTokens > 0 ? String(format: "%.1f%%", hitRate) : "—", PulseTheme.cacheTeal)
                    InspectorTile(
                        L("API 估算"),
                        model.costLabel(currency: currency, rate: exchangeRate),
                        model.isPriced ? PulseTheme.costGreen : PulseTheme.warmAmber
                    )
                    InspectorTile(L("调用次数"), "\(model.eventCount)", .primary)
                    InspectorTile(L("会话数"), "\(model.sessionCount)", .secondary)
                }

                TokenMix(fresh: fresh, cached: model.cachedInputTokens, cacheWrite: model.cacheWriteTokens,
                         output: model.outputTokens, reasoning: model.reasoningTokens, unit: unitStyle)

                Divider()

                VStack(alignment: .leading, spacing: 6) {
                    Text(L("模型单价（USD / 百万 Token）"))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    if let r = rule {
                        LabeledContent(L("输入"), value: String(format: "$%.3f", r.inputPerMTok))
                        LabeledContent(L("缓存读取"), value: String(format: "$%.4f", r.cacheReadPerMTok))
                        LabeledContent(L("输出"), value: String(format: "$%.3f", r.outputPerMTok))
                        LabeledContent(L("来源"), value: Localization.display(r.source))
                        LabeledContent(L("缓存已省"), value: PulseDateHelpers.formatCurrency(model.cacheSavingsUSD, currency: currency, rateFromUSD: exchangeRate))
                    } else {
                        Text(L("当前模型未定价，未计入 API 费用估算。"))
                            .font(.caption)
                            .foregroundStyle(PulseTheme.warmAmber)
                        Button(L("前往设置自定义单价…"), action: onConfigurePricing)
                            .buttonStyle(.glassProminent)
                    }
                }
                .font(.caption.monospacedDigit())

                Divider()

                Button(L("在会话列表中查看"), systemImage: "bubble.left.and.text.bubble.right", action: onFilterSessions)
                    .frame(maxWidth: .infinity)
            }
            .padding()
        }
    }
}

struct ProjectInspectorPanel: View {
    let project: ProjectSummary
    let isGroup: Bool
    let periodTotalTokens: Int64
    let currency: CurrencyCode
    let exchangeRate: Double?
    let unitStyle: TokenUnitStyle
    var onFilterSessions: () -> Void
    var onOpenDetail: () -> Void
    var onCopyNotice: ((String) -> Void)? = nil

    var body: some View {
        let denom = project.freshInputTokens + project.cachedInputTokens + project.cacheWriteTokens
        let hitRate = denom > 0 ? Double(project.cachedInputTokens) / Double(denom) * 100 : 0

        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: isGroup ? "folder.badge.gearshape" : "folder.fill")
                        .font(.title3)
                        .foregroundStyle(Color.accentColor)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(project.displayName)
                            .font(.headline)
                            .lineLimit(2)
                        if isGroup {
                            Text(L("项目归并组"))
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(Color.accentColor)
                        }
                    }
                    Spacer()
                }

                if let first = project.paths.first {
                    HStack(spacing: 6) {
                        Text(first)
                            .font(.caption2.monospaced())
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                            .truncationMode(.middle)
                            .textSelection(.enabled)
                        Spacer(minLength: 4)
                        ControlGroup {
                            Button {
                                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: first)])
                            } label: {
                                Image(systemName: "folder")
                            }
                            .help(L("在访达中显示"))
                            Button {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(first, forType: .string)
                                onCopyNotice?(L("已拷贝项目路径"))
                            } label: {
                                Image(systemName: "doc.on.doc")
                            }
                            .help(L("拷贝路径"))
                        }
                        .fixedSize()
                    }
                    .padding(8)
                    .background(PulseTheme.insetSurface, in: PulseTheme.concentricShape)
                }

                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                    InspectorTile(L("总 Token"), PulseDateHelpers.formatCompactTokens(project.totalTokens, unitStyle: unitStyle), .primary)
                    InspectorTile(L("周期占比"), String(format: "%.1f%%", periodTotalTokens > 0 ? Double(project.totalTokens) / Double(periodTotalTokens) * 100 : 0), PulseTheme.sapphire)
                    InspectorTile(L("API 估算"), project.costLabel(currency: currency, rate: exchangeRate), PulseTheme.costGreen)
                    InspectorTile(L("缓存命中"), denom > 0 ? String(format: "%.1f%%", hitRate) : "—", PulseTheme.cacheTeal)
                    InspectorTile(L("会话数"), "\(project.sessionCount)", .primary)
                    InspectorTile(L("活跃天数"), "\(project.activeDays)", .secondary)
                }

                TokenMix(fresh: project.freshInputTokens, cached: project.cachedInputTokens, cacheWrite: project.cacheWriteTokens,
                         output: project.outputTokens, reasoning: project.reasoningTokens, unit: unitStyle)

                Divider()

                VStack(spacing: 8) {
                    Button(L("筛选项目会话"), systemImage: "bubble.left.and.text.bubble.right", action: onFilterSessions)
                        .buttonStyle(.glassProminent)
                        .frame(maxWidth: .infinity)
                    Button(L("在弹窗查看详情…"), action: onOpenDetail)
                        .frame(maxWidth: .infinity)
                }
            }
            .padding()
        }
    }
}
