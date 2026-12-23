import AppKit
import PulseCore
import PulseMacServices
import SwiftUI

/// When usage happens: trend, calendar and daily rhythm.
extension DashboardView {
    // MARK: - Page 4: 时段与热力图

    var activityPage: some View {
        LazyVStack(alignment: .leading, spacing: 14) {
            GroupBox {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text(L("按模型查看趋势")).font(.headline)
                        zoomButton
                        Spacer()
                        Text(formattedRangeSubtitle).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                    UsageTrend(appState: appState, ui: ui, report: appState.activeReport)
                }
                .padding(6)
            }
            ActivityDetailView(appState: appState, ui: ui)
        }
    }
}
