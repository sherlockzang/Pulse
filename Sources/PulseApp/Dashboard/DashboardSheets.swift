import AppKit
import PulseCore
import PulseMacServices
import SwiftUI

struct ProjectDetailSheet: View {
    let project: ProjectSummary
    var inspectSessions: () -> Void
    let periodTotalTokens: Int64
    let currency: CurrencyCode
    let exchangeRate: Double?
    let unitStyle: TokenUnitStyle
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(project.displayName).font(.headline)
                    if let first = project.paths.first {
                        Text(first).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    }
                }
                Spacer()
                Button(L("查看项目会话"), action: inspectSessions).buttonStyle(.glassProminent)
                Button(L("完成")) { dismiss() }.keyboardShortcut(.cancelAction)
            }

            HStack(spacing: 10) {
                InspectorTile(L("总 Token"), PulseDateHelpers.formatCompactTokens(project.totalTokens, unitStyle: unitStyle))
                InspectorTile(L("周期占比"), String(format: "%.1f%%", periodTotalTokens > 0 ? (Double(project.totalTokens) / Double(periodTotalTokens) * 100) : 0))
                InspectorTile(L("会话 / 活跃天"), "\(project.sessionCount) / \(project.activeDays)")
                InspectorTile("API", project.costLabel(currency: currency, rate: exchangeRate))
            }

            TokenMix(fresh: project.freshInputTokens, cached: project.cachedInputTokens, cacheWrite: project.cacheWriteTokens,
                     output: project.outputTokens, reasoning: project.reasoningTokens, unit: unitStyle)
        }
        .padding()
        .frame(width: 560)
    }
}

@MainActor
@Observable
final class SubscriptionRowState {
    var enabled: Bool
    var planName: String
    var billingDay: Int
    var amountText: String
    var currency: CurrencyCode
    init(existing: SubscriptionConfig?) {
        self.enabled = existing?.enabled ?? false
        self.planName = existing?.planName ?? "Plus"
        self.billingDay = existing?.billingDay ?? 1
        self.amountText = existing.map { String(format: "%.2f", $0.monthlyAmount) } ?? "20"
        self.currency = existing?.currency ?? .USD
    }
}

struct SubscriptionRow: View {
    let provider: ProviderID
    @Bindable var row: SubscriptionRowState
    let onSave: (SubscriptionConfig) -> Void

    var body: some View {
        HStack(spacing: 10) {
            Toggle(isOn: $row.enabled) {
                HStack(spacing: 6) {
                    ProviderIconView(provider: provider, size: 14, colored: true)
                    Text(provider.displayName)
                }
            }
            .frame(width: 150, alignment: .leading)
            TextField(L("方案名称"), text: $row.planName)
                .textFieldStyle(.roundedBorder)
                .frame(width: 120)
            TextField(L("月费"), text: $row.amountText)
                .textFieldStyle(.roundedBorder)
                .frame(width: 80)
            Picker("", selection: $row.currency) {
                ForEach(CurrencyCode.allCases) { c in Text(c.rawValue).tag(c) }
            }
            .frame(width: 80)
            Spacer()
            Stepper(L("每月 \(row.billingDay) 日"), value: $row.billingDay, in: 1...31)
                .fixedSize().help(L("当月没有该日期时使用月末最后一天"))
            Button(L("保存")) {
                guard let amount = Double(row.amountText), amount.isFinite, amount >= 0 else { return }
                onSave(SubscriptionConfig(
                    provider: provider,
                    planName: row.planName,
                    monthlyAmount: amount,
                    currency: row.currency,
                    billingDay: row.billingDay,
                    enabled: row.enabled
                ))
            }
            .disabled(!(Double(row.amountText).map { $0.isFinite && $0 >= 0 } ?? false))
        }
    }
}

@MainActor
@Observable
final class GroupEditorState {
    var name: String
    var selectedPaths: Set<String>
    var filter: String = ""
    init(existing: ProjectGroup?) {
        self.name = existing?.displayName ?? ""
        self.selectedPaths = Set(existing?.paths ?? [])
    }
}

struct ProjectGroupEditorSheet: View {
    let existing: ProjectGroup?
    let availablePaths: [String]
    @Bindable var editor: GroupEditorState
    let onSave: (ProjectGroup) -> Void

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(existing == nil ? L("新建项目归并") : L("编辑项目归并"))
                .font(.headline)

            TextField(L("逻辑项目名称（如 APEX44）"), text: $editor.name)
                .textFieldStyle(.roundedBorder)

            TextField(L("筛选目录路径…"), text: $editor.filter)
                .textFieldStyle(.roundedBorder)

            List(filteredPaths, id: \.self) { path in
                Toggle(isOn: Binding(
                    get: { editor.selectedPaths.contains(path) },
                    set: { checked in
                        if checked { editor.selectedPaths.insert(path) } else { editor.selectedPaths.remove(path) }
                    }
                )) {
                    Text(path)
                        .font(.caption.monospaced())
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            .frame(height: 240)

            HStack {
                Text(L("已选 \(editor.selectedPaths.count) 个目录"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button(L("取消")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(L("保存")) {
                    let group = ProjectGroup(
                        id: existing?.id ?? UUID().uuidString,
                        displayName: editor.name.trimmingCharacters(in: .whitespacesAndNewlines),
                        paths: editor.selectedPaths.sorted(),
                        createdAt: existing?.createdAt ?? Date()
                    )
                    onSave(group)
                    dismiss()
                }
                .buttonStyle(.glassProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(editor.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || editor.selectedPaths.isEmpty)
            }
        }
        .padding()
        .frame(width: 520)
    }

    private var filteredPaths: [String] {
        let q = editor.filter.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return availablePaths }
        return availablePaths.filter { $0.lowercased().contains(q) }
    }
}
