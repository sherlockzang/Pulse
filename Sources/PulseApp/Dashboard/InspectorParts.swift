import PulseCore
import SwiftUI

/// One labelled figure in a detail panel.
struct InspectorTile: View {
    let title: String
    let value: String
    var tint: Color = .primary

    init(_ title: String, _ value: String, _ tint: Color = .primary) {
        self.title = title
        self.value = value
        self.tint = tint
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value)
                .font(.callout.weight(.semibold)).monospacedDigit()
                .foregroundStyle(tint)
                .lineLimit(1).minimumScaleFactor(0.75)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 10).padding(.vertical, 8)
        .background(PulseTheme.insetSurface, in: PulseTheme.concentricShape)
        .accessibilityElement(children: .combine)
    }
}

/// What a token total is made of. The parts never overlap, so they add up to the total.
struct TokenMix: View {
    private let parts: [(name: String, tokens: Int64, color: Color)]
    private let total: Int64
    private let unit: TokenUnitStyle

    /// `output` includes `reasoning`, as in every summary.
    init(fresh: Int64, cached: Int64, cacheWrite: Int64, output: Int64, reasoning: Int64, unit: TokenUnitStyle) {
        let thinking = min(output, reasoning)
        parts = [(L("新输入"), fresh, PulseTheme.seriesColor(0)), (L("缓存读取"), cached, PulseTheme.seriesColor(2)),
                 (L("缓存写入"), cacheWrite, PulseTheme.seriesColor(6)), (thinking > 0 ? L("输出（不含推理）") : L("输出"), output - thinking, PulseTheme.seriesColor(1)),
                 (L("推理"), thinking, PulseTheme.seriesColor(4))].filter { $0.1 > 0 }
        total = parts.reduce(0) { $0 + $1.tokens }
        self.unit = unit
    }

    var body: some View {
        if total > 0 {
            VStack(alignment: .leading, spacing: 8) {
                Text(L("Token 构成")).font(.subheadline.weight(.semibold))
                GeometryReader { geo in
                    let room = geo.size.width - 1.5 * CGFloat(parts.count - 1)
                    HStack(spacing: 1.5) {
                        ForEach(parts, id: \.name) { part in
                            Rectangle().fill(part.color).frame(width: max(2, room * CGFloat(Double(part.tokens) / Double(total))))
                        }
                    }
                }
                .frame(height: 8)
                .clipShape(Capsule())
                ForEach(parts, id: \.name) { part in
                    HStack(spacing: 6) {
                        RoundedRectangle(cornerRadius: 2).fill(part.color).frame(width: 8, height: 8)
                        Text(part.name).foregroundStyle(.secondary)
                        Spacer(minLength: 4)
                        Text(PulseDateHelpers.formatCompactTokens(part.tokens, unitStyle: unit)).help(L("\(part.tokens.formatted()) Token"))
                        Text(share(part.tokens)).foregroundStyle(.secondary).frame(width: 44, alignment: .trailing)
                    }
                }
            }
            .font(.callout).monospacedDigit()
        }
    }

    private func share(_ tokens: Int64) -> String {
        let value = Double(tokens) / Double(total)
        return value < 0.001 ? "<0.1%" : value.formatted(.percent.precision(.fractionLength(1)))
    }
}

/// The filters in force, each removable on its own.
struct ActiveFilters: View {
    let appState: PulseAppState
    let ui: DashboardUIState

    private var items: [(id: String, title: String, icon: String, remove: () -> Void)] {
        var list: [(id: String, title: String, icon: String, remove: () -> Void)] = []
        if let tool = appState.selectedProviderFilter {
            list.append(("tool", tool.displayName, "hammer", {
                appState.selectedProviderFilter = nil
                if ui.expandedCardKey?.hasPrefix("tool:") == true { ui.expandedCardKey = nil }
            }))
        }
        if let company = appState.selectedCompany { list.append(("company", company.displayName, "building.2", { appState.selectedCompany = nil })) }
        if let project = appState.selectedProject { list.append(("project", project.displayName, "folder", { appState.selectedProject = nil })) }
        if !appState.projectSearchQuery.isEmpty { list.append(("search", "“\(appState.projectSearchQuery)”", "magnifyingglass", { appState.projectSearchQuery = "" })) }
        if let bucket = appState.selectedBucketId { list.append(("bucket", PulseDateHelpers.bucketLabel(bucket), "calendar", { appState.selectedBucketId = nil })) }
        return list
    }

    var body: some View {
        let items = items
        if !items.isEmpty {
            HStack(spacing: 8) {
                Text(L("筛选")).font(.callout).foregroundStyle(.secondary)
                ForEach(items, id: \.id) { item in
                    Button {
                        item.remove()
                        Task { await appState.reloadReports(refreshData: false) }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: item.icon).foregroundStyle(.secondary)
                            Text(item.title).lineLimit(1).truncationMode(.middle)
                            Image(systemName: "xmark").font(.caption2.weight(.bold)).foregroundStyle(.secondary)
                        }
                        .font(.callout)
                        .padding(.horizontal, 9).padding(.vertical, 4)
                        .background(Color.accentColor.opacity(0.14), in: Capsule())
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .help(L("移除筛选：\(item.title)"))
                }
                Spacer(minLength: 0)
                if items.count > 1 {
                    Button(L("全部清除")) {
                        items.forEach { $0.remove() }
                        Task { await appState.reloadReports(refreshData: false) }
                    }
                    .buttonStyle(.link).font(.callout)
                }
            }
        }
    }
}
