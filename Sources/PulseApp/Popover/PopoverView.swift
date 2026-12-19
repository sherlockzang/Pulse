import PulseCore
import SwiftUI

struct PopoverView: View {
    @Bindable var appState: PulseAppState
    let maxHeight: CGFloat
    let openDashboard: () -> Void
    let openSettings: () -> Void

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        VStack(spacing: 0) {
            header
                .padding(.horizontal, 14)
                .padding(.top, 12)
                .padding(.bottom, 10)

            Divider()

            ScrollView {
                LazyVStack(spacing: 10) {
                    ForEach(displayedProviders) { provider in
                        if let state = appState.quotaStates[provider] {
                            ProviderQuotaRow(
                                state: state,
                                valueMode: appState.preferences.valueMode,
                                pinnedAntigravityPool: Binding(
                                    get: { appState.preferences.antigravityPinnedPoolId },
                                    set: { appState.preferences.antigravityPinnedPoolId = $0 }
                                ),
                                primaryWindow: appState.primaryWindow(for: provider)
                            )
                        }
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
            }

            Divider()

            footer
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
        }
        .frame(width: 360)
        .frame(maxHeight: maxHeight)
        .onKeyPress(.escape) {
            NSApp.keyWindow?.close()
            return .handled
        }
    }

    private var displayedProviders: [ProviderID] {
        appState.preferences.providerOrder.filter { appState.preferences.trackedProviders.contains($0) }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Image(systemName: "waveform.path.ecg")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.tint)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 1) {
                Text("Pulse")
                    .font(.headline)
                Group {
                    if let updated = appState.lastUpdatedAt {
                        HStack(spacing: 3) {
                            Text("更新于")
                            Text(updated, style: .relative)
                        }
                    } else {
                        Text("尚未刷新")
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }

            Spacer()

            if let newVer = appState.updater.availableVersion {
                Button {
                    appState.updater.checkForUpdates()
                } label: {
                    Label("v\(newVer)", systemImage: "arrow.down.circle.fill")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(Color.accentColor, in: Capsule())
                }
                .buttonStyle(.plain)
                .help("发现 Pulse 新版本 v\(newVer)，点击安装更新")
                .accessibilityLabel("发现新版本 \(newVer)，点击更新")
            }

            Button {
                Task { await appState.refreshAll(force: true) }
            } label: {
                if appState.isRefreshing {
                    ProgressView()
                        .controlSize(.small)
                        .frame(width: 16, height: 16)
                } else {
                    Image(systemName: "arrow.clockwise")
                }
            }
            .buttonStyle(.borderless)
            .keyboardShortcut("r", modifiers: .command)
            .disabled(appState.isRefreshing)
            .help("立即刷新 (⌘R)")
            .accessibilityLabel("立即刷新")

            Button(action: openSettings) {
                Image(systemName: "gearshape")
            }
            .buttonStyle(.borderless)
            .keyboardShortcut(",", modifiers: .command)
            .help("设置 (⌘,)")
            .accessibilityLabel("设置")
        }
    }

    @ViewBuilder
    private var footer: some View {
        let content = Button(action: openDashboard) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("今日 Token")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Text(PulseDateHelpers.formatCompactTokens(appState.todaySummary.totalTokens))
                        .font(.system(.subheadline, design: .rounded).weight(.semibold))
                        .monospacedDigit()
                }

                Spacer()

                VStack(alignment: .trailing, spacing: 2) {
                    HStack(spacing: 4) {
                        Text("估算 API 等值")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        if appState.todaySummary.hasUnpricedUsage {
                            Image(systemName: "info.circle")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .help("含未计价模型：\(appState.todaySummary.unpricedModels.joined(separator: ", "))")
                        }
                    }
                    Text(PulseDateHelpers.formatCurrency(appState.todaySummary.estimatedAPIEquivalentUSD, currency: appState.preferences.currency))
                        .font(.system(.subheadline, design: .rounded).weight(.semibold))
                        .monospacedDigit()
                }

                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("今日用量与估算 API 等值，点击打开详情窗口")

        if reduceTransparency {
            content
                .background(.quaternary.opacity(0.5), in: Capsule())
        } else {
            GlassEffectContainer {
                content
                    .glassEffect(.regular, in: .capsule)
            }
        }
    }
}

private struct ProviderQuotaRow: View {
    let state: ProviderQuotaState
    let valueMode: UsageValueMode
    @Binding var pinnedAntigravityPool: String
    let primaryWindow: QuotaWindowSnapshot?

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            // Title row
            HStack(spacing: 6) {
                Image(systemName: state.provider.symbolName)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)

                Text(state.provider.displayName)
                    .font(.subheadline.weight(.semibold))

                if let plan = primaryWindow?.planName {
                    Text(plan)
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(.quaternary, in: Capsule())
                }

                Spacer()

                // Non-color-only health badge
                Label(state.health.status.localizedLabel, systemImage: state.health.status.symbolName)
                    .font(.caption2)
                    .foregroundStyle(state.health.status == .normal ? AnyShapeStyle(.secondary) : AnyShapeStyle(.orange))
            }

            if let primary = primaryWindow, let rem = primary.remainingPercent, let used = primary.usedPercent {
                let shown = valueMode == .remaining ? rem : used
                let fraction = min(max(shown / 100.0, 0), 1)
                HStack(alignment: .firstTextBaseline) {
                    Text("\(Int(shown.rounded()))%")
                        .font(.system(size: 26, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(rem <= 5 ? Color.red : (rem <= 20 ? Color.orange : Color.primary))

                    Text(valueMode == .remaining ? "剩余" : "已用")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    if rem <= 5 {
                        Label("告急", systemImage: "exclamationmark.octagon.fill")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.red)
                    } else if rem <= 20 {
                        Label("偏低", systemImage: "exclamationmark.triangle.fill")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.orange)
                    }

                    Spacer()

                    if state.provider == .antigravity && availablePools.count > 1 {
                        Menu {
                            ForEach(availablePools, id: \.poolId) { pool in
                                Button(pool.poolName) {
                                    pinnedAntigravityPool = pool.poolId
                                }
                            }
                        } label: {
                            Label(primary.poolName, systemImage: "pin")
                                .font(.caption2)
                        }
                        .menuStyle(.borderlessButton)
                        .fixedSize()
                    }
                }

                ProgressView(value: fraction)
                    .tint(rem <= 5 ? .red : (rem <= 20 ? .orange : .accentColor))
                    .accessibilityLabel("\(state.provider.displayName) \(primary.windowLabel) \(valueMode == .remaining ? "剩余" : "已用") \(Int(shown.rounded()))%")

                // Secondary line: window name, countdown, local wall-clock time
                HStack {
                    Text("\(primary.poolName) · \(primary.windowLabel)")
                    Spacer()
                    Text("重置 \(PulseDateHelpers.formatCountdown(until: primary.resetsAt)) · \(PulseDateHelpers.formatLocalClock(primary.resetsAt))")
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .monospacedDigit()

                // Additional windows (e.g., weekly) ONLY when data exists
                ForEach(secondaryWindows) { w in
                    if let wRem = w.remainingPercent, let wUsed = w.usedPercent {
                        let wVal = valueMode == .remaining ? wRem : wUsed
                        HStack {
                            Text("\(w.poolName) · \(w.windowLabel)")
                            Spacer()
                            Text("\(Int(wVal.rounded()))% · \(PulseDateHelpers.formatLocalClock(w.resetsAt))")
                                .monospacedDigit()
                        }
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    }
                }

                // Credits & banked resets ONLY when data exists
                if let credits = primary.creditsRemaining, credits > 0 {
                    HStack {
                        Text("可用积分")
                        Spacer()
                        Text(String(format: "%.0f（$%.2f）", credits, primary.creditsUSD ?? 0))
                            .monospacedDigit()
                    }
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                }

                if let resetCount = primary.resetsAvailableCount, resetCount > 0 {
                    HStack {
                        Text("额外重置次数")
                        Spacer()
                        if let exp = primary.nextResetExpiry {
                            Text("\(resetCount) 次 · 有效期 \(PulseDateHelpers.formatLocalClock(exp))")
                                .monospacedDigit()
                        } else {
                            Text("\(resetCount) 次")
                                .monospacedDigit()
                        }
                    }
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                }
            } else if let credits = primaryWindow?.creditsRemaining {
                // Balance-only provider (e.g., DeepSeek)
                HStack(alignment: .firstTextBaseline) {
                    Text(String(format: "%.2f", credits))
                        .font(.system(size: 22, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                    Text(primaryWindow?.poolName ?? "余额")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                }
            } else {
                HStack {
                    Text("—")
                        .font(.system(size: 22, weight: .semibold, design: .rounded))
                        .foregroundStyle(.tertiary)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(state.health.errorMessage ?? "暂无可用额度数据")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                        if let lastOK = state.health.lastSuccessAt {
                            Text("上次成功：\(PulseDateHelpers.formatLocalClock(lastOK))")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                        }
                    }
                    Spacer()
                }
            }

            // Source attribution line
            if otherRecentAccountCount > 0 {
                Text("另有 \(otherRecentAccountCount) 个近期账户（点击详情查看）")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            HStack {
                Text("来源：\(state.health.sourceLabel)")
                Spacer()
                if let ok = state.health.lastSuccessAt {
                    Text("采样 \(PulseDateHelpers.formatLocalClock(ok))")
                        .monospacedDigit()
                }
            }
            .font(.caption2)
            .foregroundStyle(.tertiary)
        }
        .padding(11)
        .background(.quaternary.opacity(0.32), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private var availablePools: [(poolId: String, poolName: String)] {
        var seen = Set<String>()
        var out: [(String, String)] = []
        for w in state.windows where seen.insert(w.poolId).inserted {
            out.append((w.poolId, w.poolName))
        }
        return out
    }

    private var secondaryWindows: [QuotaWindowSnapshot] {
        guard let primary = primaryWindow else { return [] }
        return state.windows
            .filter {
                $0.id != primary.id &&
                !$0.isEmptyPool &&
                $0.accountHash == primary.accountHash
            }
            .sorted { $0.capturedAt > $1.capturedAt }
    }

    private var otherRecentAccountCount: Int {
        guard let primary = primaryWindow else { return 0 }
        let cutoff = Date().addingTimeInterval(-7 * 86_400)
        var accounts = Set<String>()
        for w in state.windows where !w.isEmptyPool && w.accountHash != primary.accountHash && w.capturedAt >= cutoff {
            accounts.insert(w.accountHash)
        }
        return accounts.count
    }
}
