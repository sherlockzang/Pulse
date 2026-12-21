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
    let id: String
    let session: SessionSummary
    let projectName: String
    let provider: ProviderID
    let providerName: String
    let primaryModel: String
    let totalTokens: Int64
    let estimatedUSD: Double
    let lastActive: Date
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
        let splitTotal = max(Int64(1), fresh + model.cachedInputTokens + model.cacheWriteTokens + model.outputTokens + model.reasoningTokens)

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
                        onCopyNotice?("已拷贝模型名称")
                    } label: {
                        Image(systemName: "doc.on.doc")
                    }
                    .help("拷贝模型名称")
                }

                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                    inspectorTile("总 Token", PulseDateHelpers.formatCompactTokens(model.totalTokens, unitStyle: unitStyle), .primary)
                    inspectorTile("周期占比", String(format: "%.1f%%", share), PulseTheme.sapphire)
                    inspectorTile("缓存命中率", model.inputTokens > 0 ? String(format: "%.1f%%", hitRate) : "—", PulseTheme.cacheTeal)
                    inspectorTile(
                        "API 估算",
                        model.isPriced ? PulseDateHelpers.formatCurrency(model.estimatedAPIEquivalentUSD, currency: currency, rateFromUSD: exchangeRate) : "未定价",
                        model.isPriced ? PulseTheme.costGreen : PulseTheme.warmAmber
                    )
                    inspectorTile("调用次数", "\(model.eventCount)", .primary)
                    inspectorTile("会话数", "\(model.sessionCount)", .secondary)
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text("Token 构成")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    GeometryReader { geo in
                        HStack(spacing: 1.5) {
                            tokenBarSegment(geo.size.width, fresh, splitTotal, PulseTheme.sapphire)
                            tokenBarSegment(geo.size.width, model.cachedInputTokens, splitTotal, PulseTheme.oceanTeal)
                            tokenBarSegment(geo.size.width, model.cacheWriteTokens, splitTotal, PulseTheme.softViolet)
                            tokenBarSegment(geo.size.width, model.outputTokens, splitTotal, PulseTheme.warmAmber)
                            tokenBarSegment(geo.size.width, model.reasoningTokens, splitTotal, PulseTheme.coralRose)
                        }
                    }
                    .frame(height: 8)
                    .clipShape(Capsule())

                    tokenLegend("新输入", fresh, PulseTheme.sapphire)
                    tokenLegend("缓存读", model.cachedInputTokens, PulseTheme.oceanTeal)
                    tokenLegend("缓存写", model.cacheWriteTokens, PulseTheme.softViolet)
                    tokenLegend("输出", model.outputTokens, PulseTheme.warmAmber)
                    tokenLegend("推理", model.reasoningTokens, PulseTheme.coralRose)
                }

                Divider()

                VStack(alignment: .leading, spacing: 6) {
                    Text("模型单价（USD / 百万 Token）")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    if let r = rule {
                        LabeledContent("输入", value: String(format: "$%.3f", r.inputPerMTok))
                        LabeledContent("缓存读取", value: String(format: "$%.4f", r.cacheReadPerMTok))
                        LabeledContent("输出", value: String(format: "$%.3f", r.outputPerMTok))
                        LabeledContent("来源", value: r.source)
                        LabeledContent("缓存已省", value: PulseDateHelpers.formatCurrency(model.cacheSavingsUSD, currency: currency, rateFromUSD: exchangeRate))
                    } else {
                        Text("当前模型未定价，未计入 API 费用估算。")
                            .font(.caption)
                            .foregroundStyle(PulseTheme.warmAmber)
                        Button("前往设置自定义单价…", action: onConfigurePricing)
                            .buttonStyle(.glassProminent)
                    }
                }
                .font(.caption.monospacedDigit())

                Divider()

                Button("在会话列表中查看", systemImage: "bubble.left.and.text.bubble.right", action: onFilterSessions)
                    .frame(maxWidth: .infinity)
            }
            .padding()
        }
    }

    private func inspectorTile(_ title: String, _ value: String, _ tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.subheadline.weight(.semibold).monospacedDigit())
                .foregroundStyle(tint)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(PulseTheme.insetSurface, in: PulseTheme.concentricShape)
    }

    private func tokenBarSegment(_ w: CGFloat, _ val: Int64, _ total: Int64, _ color: Color) -> some View {
        let frac = CGFloat(val) / CGFloat(total)
        return val > 0 ? AnyView(Rectangle().fill(color).frame(width: max(2, w * frac))) : AnyView(EmptyView())
    }

    private func tokenLegend(_ label: String, _ val: Int64, _ color: Color) -> some View {
        HStack(spacing: 6) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(label).foregroundStyle(.secondary)
            Spacer()
            Text(PulseDateHelpers.formatCompactTokens(val, unitStyle: unitStyle))
                .monospacedDigit()
        }
        .font(.caption)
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
        let splitTotal = max(Int64(1), project.freshInputTokens + project.cachedInputTokens + project.cacheWriteTokens + project.outputTokens + project.reasoningTokens)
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
                            Text("项目归并组")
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
                            .help("在访达中显示")
                            Button {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(first, forType: .string)
                                onCopyNotice?("已拷贝项目路径")
                            } label: {
                                Image(systemName: "doc.on.doc")
                            }
                            .help("拷贝路径")
                        }
                        .fixedSize()
                    }
                    .padding(8)
                    .background(PulseTheme.insetSurface, in: PulseTheme.concentricShape)
                }

                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                    inspectorTile("总 Token", PulseDateHelpers.formatCompactTokens(project.totalTokens, unitStyle: unitStyle), .primary)
                    inspectorTile("周期占比", String(format: "%.1f%%", periodTotalTokens > 0 ? Double(project.totalTokens) / Double(periodTotalTokens) * 100 : 0), PulseTheme.sapphire)
                    inspectorTile("API 估算", project.costLabel(currency: currency, rate: exchangeRate), PulseTheme.costGreen)
                    inspectorTile("缓存命中", denom > 0 ? String(format: "%.1f%%", hitRate) : "—", PulseTheme.cacheTeal)
                    inspectorTile("会话数", "\(project.sessionCount)", .primary)
                    inspectorTile("活跃天数", "\(project.activeDays)", .secondary)
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text("Token 构成")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    GeometryReader { geo in
                        HStack(spacing: 1.5) {
                            tokenBarSegment(geo.size.width, project.freshInputTokens, splitTotal, PulseTheme.sapphire)
                            tokenBarSegment(geo.size.width, project.cachedInputTokens, splitTotal, PulseTheme.oceanTeal)
                            tokenBarSegment(geo.size.width, project.cacheWriteTokens, splitTotal, PulseTheme.softViolet)
                            tokenBarSegment(geo.size.width, project.outputTokens, splitTotal, PulseTheme.warmAmber)
                            tokenBarSegment(geo.size.width, project.reasoningTokens, splitTotal, PulseTheme.coralRose)
                        }
                    }
                    .frame(height: 8)
                    .clipShape(Capsule())
                }

                Divider()

                VStack(spacing: 8) {
                    Button("筛选项目会话", systemImage: "bubble.left.and.text.bubble.right", action: onFilterSessions)
                        .buttonStyle(.glassProminent)
                        .frame(maxWidth: .infinity)
                    Button("在弹窗查看详情…", action: onOpenDetail)
                        .frame(maxWidth: .infinity)
                }
            }
            .padding()
        }
    }

    private func inspectorTile(_ title: String, _ value: String, _ tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.subheadline.weight(.semibold).monospacedDigit())
                .foregroundStyle(tint)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(PulseTheme.insetSurface, in: PulseTheme.concentricShape)
    }

    private func tokenBarSegment(_ w: CGFloat, _ val: Int64, _ total: Int64, _ color: Color) -> some View {
        let frac = CGFloat(val) / CGFloat(total)
        return val > 0 ? AnyView(Rectangle().fill(color).frame(width: max(2, w * frac))) : AnyView(EmptyView())
    }
}
