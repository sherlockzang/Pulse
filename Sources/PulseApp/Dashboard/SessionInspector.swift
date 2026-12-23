import AppKit
import PulseCore
import SwiftUI

struct SessionInspectorPanel: View {
    let session: SessionSummary
    let scan: SessionScan
    let currency: CurrencyCode
    let exchangeRate: Double?
    let unitStyle: TokenUnitStyle
    var onCopyNotice: ((String) -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                InspectorTile(L("总 Token"), amount(session.totalTokens)).help(L("\(session.totalTokens.formatted()) Token"))
                InspectorTile(L("API 估算"), session.costLabel(currency: currency, rate: exchangeRate), PulseTheme.costGreen)
                InspectorTile(L("缓存命中率"), session.inputTokens > 0 ? session.cacheHitRate.formatted(.percent.precision(.fractionLength(1))) : "—", PulseTheme.cacheTeal)
                InspectorTile(L("缓存估省"), session.cacheSavingsUSD > 0 ? PulseDateHelpers.formatCurrency(session.cacheSavingsUSD, currency: currency, rateFromUSD: exchangeRate) : "—", PulseTheme.cacheTeal)
                InspectorTile(session.turnCount > 0 ? L("调用 / 轮次") : L("调用"),
                              session.eventCount.formatted() + (session.turnCount > 0 ? " / \(session.turnCount.formatted())" : ""))
                InspectorTile(L("平均每次调用"), session.eventCount > 0 ? amount(session.tokensPerCall) : "—")
            }
            timeline
            notes
            TokenMix(fresh: session.freshInputTokens, cached: session.cachedInputTokens, cacheWrite: session.cacheWriteTokens,
                     output: session.outputTokens, reasoning: session.reasoningTokens, unit: unitStyle)
            models
            performance
            Divider()
            HStack(spacing: 6) {
                Text(session.sessionId).font(.caption.monospaced()).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle).textSelection(.enabled).help(L("会话 ID：\(session.sessionId)"))
                Spacer(minLength: 4)
                Button(L("拷贝 ID")) { copy(session.sessionId, L("已拷贝会话 ID")) }.buttonStyle(.link).font(.caption)
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    private var header: some View {
        let company = ModelCompany.resolve(modelId: session.primaryModel, fallbackProvider: session.provider)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 10) {
                ProviderIconView(provider: session.provider, size: 22, colored: true).padding(.top, 2)
                VStack(alignment: .leading, spacing: 3) {
                    Text(session.projectDisplayName).font(.headline).lineLimit(2)
                    HStack(spacing: 5) {
                        Text(session.provider.displayName)
                        Text("·")
                        CompanyIconView(company: company, size: 11)
                        Text(company.displayName)
                    }
                    .font(.caption).foregroundStyle(.secondary)
                }
            }
            if let path = session.projectPath, !path.isEmpty {
                HStack(spacing: 8) {
                    Text((path as NSString).abbreviatingWithTildeInPath)
                        .font(.caption).foregroundStyle(.secondary).lineLimit(2).truncationMode(.middle).textSelection(.enabled).help(path)
                    Spacer(minLength: 0)
                    Button(L("在访达中显示"), systemImage: "folder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)]) }
                        .help(L("在访达中显示项目目录"))
                    Button(L("拷贝项目路径"), systemImage: "doc.on.doc") { copy(path, L("已拷贝项目路径")) }.help(L("拷贝项目路径"))
                }
                .labelStyle(.iconOnly).buttonStyle(.borderless)
            }
        }
    }

    private var timeline: some View {
        let seconds = session.lastActive.timeIntervalSince(session.firstActive)
        return HStack(spacing: 6) {
            Image(systemName: "clock").foregroundStyle(.secondary)
            Text(seconds < 60 ? PulseDateHelpers.formatLocalClock(session.lastActive)
                 : "\(PulseDateHelpers.formatLocalClock(session.firstActive)) – \(PulseDateHelpers.formatLocalClock(session.lastActive))")
            Spacer(minLength: 4)
            if seconds >= 60 {
                Text(Duration.seconds(seconds).formatted(.units(allowed: [.days, .hours, .minutes], width: .narrow, maximumUnitCount: 2).locale(Localization.locale)))
                    .foregroundStyle(.secondary)
            }
        }
        .font(.callout).monospacedDigit().lineLimit(1).minimumScaleFactor(0.8)
        .help(L("所选范围内第一次到最后一次调用的跨度，包含中间的空闲时间"))
    }

    @ViewBuilder private var notes: some View {
        let flags = scan.flags(session)
        if !flags.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text(L("值得留意")).font(.subheadline.weight(.semibold))
                ForEach(flags) { flag in
                    HStack(alignment: .firstTextBaseline, spacing: 7) {
                        Image(systemName: flag.symbol).foregroundStyle(flag == .heavy ? Color.secondary : PulseTheme.warmAmber).frame(width: 14)
                        Text(scan.reason(flag, for: session, unit: unitStyle)).fixedSize(horizontal: false, vertical: true)
                    }
                    .font(.callout)
                }
            }
        }
    }

    @ViewBuilder private var models: some View {
        if !session.modelsUsed.isEmpty {
            Divider()
            VStack(alignment: .leading, spacing: 8) {
                Text(session.modelsUsed.count > 1 ? L("\(session.modelsUsed.count) 个模型") : L("模型")).font(.subheadline.weight(.semibold))
                ForEach(session.modelsUsed) { model in
                    VStack(spacing: 4) {
                        HStack(spacing: 6) {
                            Text(TrendColumns.name(model.modelId)).lineLimit(1).truncationMode(.middle).help(model.modelId)
                            Spacer(minLength: 4)
                            Text(amount(model.tokens))
                            EstimateLabel(text: model.costLabel(currency: currency, rate: exchangeRate))
                                .foregroundStyle(.secondary).frame(minWidth: 54, alignment: .trailing)
                        }
                        if session.modelsUsed.count > 1 {
                            GeometryReader { geo in
                                Capsule().fill(PulseTheme.insetSurface)
                                Capsule().fill(PulseTheme.seriesColor(0)).frame(width: max(2, geo.size.width * model.share))
                            }
                            .frame(height: 3)
                        }
                    }
                }
            }
            .font(.callout).monospacedDigit()
        }
    }

    @ViewBuilder private var performance: some View {
        if session.avgTTFTMs != nil || session.avgTokensPerSec != nil || session.compactionCount > 0 {
            Divider()
            VStack(alignment: .leading, spacing: 6) {
                Text(L("性能与上下文")).font(.subheadline.weight(.semibold))
                if let wait = session.avgTTFTMs { fact(L("首 Token 平均等待"), String(format: L("%.1f 秒"), wait / 1000)) }
                if let speed = session.avgTokensPerSec { fact(L("平均生成速度"), String(format: L("%.0f Token/秒"), speed)) }
                if session.compactionCount > 0 { fact(L("上下文压缩"), L("\(session.compactionCount) 次")) }
            }
            .font(.callout).monospacedDigit()
        }
    }

    private func fact(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title).foregroundStyle(.secondary)
            Spacer(minLength: 8)
            Text(value)
        }
    }

    private func amount(_ tokens: Int64) -> String { PulseDateHelpers.formatCompactTokens(tokens, unitStyle: unitStyle) }

    private func copy(_ text: String, _ notice: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        onCopyNotice?(notice)
    }
}

extension SessionFlag {
    var symbol: String {
        switch self {
        case .heavy: "chart.bar.fill"
        case .lowCache: "bolt.slash.fill"
        case .largeCalls: "arrow.up.left.and.arrow.down.right"
        case .unpriced: "questionmark.circle.fill"
        }
    }
}

struct SessionDetailSheet: View {
    let session: SessionSummary
    let scan: SessionScan
    let currency: CurrencyCode
    let exchangeRate: Double?
    let unitStyle: TokenUnitStyle
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(L("会话详情")).font(.headline)
                Spacer()
                Button(L("完成")) { dismiss() }.keyboardShortcut(.cancelAction)
            }
            .padding()
            Divider()
            ScrollView(.vertical) {
                SessionInspectorPanel(session: session, scan: scan, currency: currency, exchangeRate: exchangeRate, unitStyle: unitStyle).padding()
            }
        }
        .frame(width: 520, height: 600)
    }
}
