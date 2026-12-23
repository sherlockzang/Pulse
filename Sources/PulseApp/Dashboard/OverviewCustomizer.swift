import PulseCore
import SwiftUI

/// Chooses what the overview shows. The page behind it changes at once.
struct OverviewCustomizer: View {
    @Bindable var preferences: PulsePreferences

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(L("自定义总览")).font(.headline)
                Text(L("拖动排序，取消勾选即可隐藏。")).font(.caption).foregroundStyle(.secondary)
            }
            List {
                ForEach(preferences.dashboardLayout.items) { item in row(item) }
                    .onMove { preferences.dashboardLayout.move(from: $0, to: $1) }
            }
            .listStyle(.bordered)
            .frame(height: CGFloat(DashboardModule.allCases.count) * 32 + 12)
            Text(L("相邻的两个半宽模块并排显示。分布卡片和明细表始终占满整行。"))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button(L("恢复默认")) { preferences.dashboardLayout = .standard }.disabled(preferences.dashboardLayout == .standard)
            }
        }
        .padding(16)
        .frame(width: 380)
    }

    private func row(_ item: DashboardLayout.Item) -> some View {
        let items = preferences.dashboardLayout.items, index = items.firstIndex(of: item) ?? 0
        return HStack(spacing: 8) {
            Image(systemName: "line.3.horizontal").foregroundStyle(.tertiary).accessibilityHidden(true)
            Toggle(item.module.title, isOn: Binding(get: { item.isVisible }, set: { preferences.dashboardLayout[item.module].isVisible = $0 }))
                .toggleStyle(.checkbox)
            Spacer()
            if item.module.canBeHalf {
                Picker(L("宽度"), selection: Binding(get: { item.isHalf }, set: { preferences.dashboardLayout[item.module].isHalf = $0 })) {
                    Text(L("半宽")).tag(true)
                    Text(L("整行")).tag(false)
                }
                .labelsHidden().pickerStyle(.menu).controlSize(.small).fixedSize().disabled(!item.isVisible)
            } else {
                Text(L("整行")).font(.callout).foregroundStyle(.secondary).padding(.trailing, 10)
            }
        }
        .frame(height: 24)
        // The same moves without dragging, for keyboard and VoiceOver users.
        .contextMenu {
            Button(L("上移")) { preferences.dashboardLayout.move(from: [index], to: index - 1) }.disabled(index == 0)
            Button(L("下移")) { preferences.dashboardLayout.move(from: [index], to: index + 2) }.disabled(index == items.count - 1)
        }
        .accessibilityAction(named: L("上移")) { if index > 0 { preferences.dashboardLayout.move(from: [index], to: index - 1) } }
        .accessibilityAction(named: L("下移")) { if index < items.count - 1 { preferences.dashboardLayout.move(from: [index], to: index + 2) } }
    }
}

/// Remaining quota per tool, for people who want it on the overview.
struct QuotaSummaryCard: View {
    let appState: PulseAppState
    let ui: DashboardUIState

    var body: some View {
        let states = appState.trackedQuotaProviders.compactMap { appState.quotaStates[$0] }
            .map { ($0, appState.visibleQuotaWindows($0).filter { $0.remainingPercent != nil }) }.filter { !$0.1.isEmpty }
        GroupBox {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text(L("剩余额度")).font(.headline)
                    Spacer()
                    Button(L("实时配额  →")) { ui.activePage = .quotas }.buttonStyle(.link).font(.caption)
                }
                if states.isEmpty { Text(L("还没有读取到额度。")).font(.callout).foregroundStyle(.secondary) }
                ForEach(states, id: \.0.provider) { state, windows in
                    VStack(alignment: .leading, spacing: 7) {
                        HStack(spacing: 6) {
                            ProviderIconView(provider: state.provider, size: 14, colored: true)
                            Text(state.provider.displayName).font(.callout.weight(.semibold))
                            if state.requiresConfirmation(at: Date()) { Text(L("待确认")).font(.caption).foregroundStyle(.secondary) }
                        }
                        ForEach(windows.prefix(4)) { window in line(window) }
                    }
                }
            }
            .padding(6)
            .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    private func line(_ window: QuotaWindowSnapshot) -> some View {
        let left = window.remainingPercent ?? 0
        return HStack(spacing: 10) {
            Text(window.poolText + " · " + window.windowText).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).frame(maxWidth: 210, alignment: .leading)
            QuotaProgressTrack(fraction: left / 100, target: nil, tint: UsagePalette.progressTint(usedPercent: 100 - left))
            Text(quotaPercentage(left)).fontWeight(.medium).frame(width: 44, alignment: .trailing)
        }
        .font(.callout).monospacedDigit()
        .help(L("重置 \(PulseDateHelpers.formatLocalClock(window.resetsAt))"))
    }
}
