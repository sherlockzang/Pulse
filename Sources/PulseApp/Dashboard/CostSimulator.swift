import PulseCore
import SwiftUI

@MainActor
@Observable
final class SimulationState {
    /// The model whose usage is priced again. Nil means all usage in the period.
    var source: String?
    var search = ""
    var showsPicker = false
    var result: CostSimulation?
    /// Nil until the user changes the list.
    var chosen: [String]? = UserDefaults.standard.stringArray(forKey: "simulator.targets") {
        didSet {
            if let chosen { UserDefaults.standard.set(chosen, forKey: "simulator.targets") }
            else { UserDefaults.standard.removeObject(forKey: "simulator.targets") }
        }
    }
}

/// Prices the usage of the selected period with other models.
struct CostSimulator: View {
    let appState: PulseAppState
    @Bindable var ui: DashboardUIState
    @Bindable var state: SimulationState

    private struct Request: Equatable {
        let source: String?
        let targets: [String]
        let start: Date
        let tokens: Int64
        let selection: UsageSelection
    }

    var body: some View {
        let targets = targets
        GroupBox {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    Text(L("成本模拟")).font(.headline)
                    Text(L("同样的用量换成其他模型要多少钱")).font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Picker(L("用量来源"), selection: $state.source) {
                        Text(L("全部用量")).tag(String?.none)
                        Divider()
                        ForEach(sources, id: \.self) { Text(TrendColumns.name($0)).tag(String?.some($0)) }
                    }
                    .labelsHidden().fixedSize()
                    Button(L("选择模型…")) { state.showsPicker = true }
                        .popover(isPresented: $state.showsPicker, arrowEdge: .bottom) { picker(targets) }
                }
                if let result = state.result, result.calls > 0 {
                    table(result)
                } else {
                    Text(L("所选时段没有用量记录。")).font(.callout).foregroundStyle(.secondary).padding(.vertical, 6)
                }
                Text(L("按相同的 Token 数和当前公开标价计算。实际换用时，分词、回答长度和缓存规则都会不同，费用会有出入，完成任务的效果也不一定相同。"))
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .padding(6)
        }
        .task(id: Request(source: state.source, targets: targets, start: appState.reportRange.start,
                          tokens: appState.activeReport.cost.totalTokens, selection: appState.currentSelection)) {
            if let source = state.source, !appState.activeReport.models.isEmpty, !sources.contains(source) { state.source = nil; return }
            if let result = await appState.simulate(replacing: state.source, targets: targets) { state.result = result }
        }
    }

    private var sources: [String] {
        appState.activeReport.models.map(\.modelId).reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
    }

    private var targets: [String] { state.chosen ?? appState.suggestedTargets }

    private func table(_ result: CostSimulation) -> some View {
        let widest = max(result.actual.usd, result.rows.filter { $0.rule != nil }.map(\.usd).max() ?? 0)
        return VStack(spacing: 0) {
            let comparable = result.rows.contains { result.difference($0) != nil }
            row(name: Text(state.source.map { L("实际使用 · \(TrendColumns.name($0))") } ?? L("实际使用 · 全部模型")).fontWeight(.semibold), company: nil,
                detail: L("\(amount(result.actual.tokens)) Token · \(result.calls) 次调用"),
                usd: result.actual.usd, label: result.actual.costLabel(currency: currency, rate: rate), widest: widest, tint: .secondary, difference: comparable ? "" : nil)
            ForEach(result.rows) { item in
                Divider()
                row(name: Text(item.model), company: item.company, detail: item.rule.map(price) ?? L("没有公开价格"),
                    usd: item.usd, label: item.rule == nil ? EstimateText.unpriced : money(item.usd), widest: widest, tint: PulseTheme.companyColor(item.company),
                    difference: comparable ? result.difference(item).map { change($0, of: result.actual.usd) } ?? "" : nil)
                    .contextMenu { Button(L("从比较中移除")) { state.chosen = targets.filter { $0 != item.model } } }
            }
            if result.rows.isEmpty { Text(L("没有要比较的模型。")).font(.callout).foregroundStyle(.secondary).padding(.vertical, 8) }
            if result.actual.unpricedTokens > 0 {
                Text(L("实际用量里有模型没有价格，因此不计算差额。选择单个有价格的模型可以看到差额。"))
                    .font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading).padding(.top, 8)
            }
        }
    }

    private func row(name: Text, company: ModelCompany?, detail: String, usd: Double, label: String, widest: Double, tint: Color, difference: String?) -> some View {
        HStack(spacing: 10) {
            Group {
                if let company { CompanyIconView(company: company, size: 15) } else { Image(systemName: "checkmark.circle").foregroundStyle(.secondary) }
            }
            .frame(width: 18)
            VStack(alignment: .leading, spacing: 1) {
                name.lineLimit(1).truncationMode(.middle)
                Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            .frame(width: 250, alignment: .leading)
            GeometryReader { geo in
                RoundedRectangle(cornerRadius: 2).fill(tint.opacity(0.75))
                    .frame(width: usd > 0 && widest > 0 ? max(2, geo.size.width * usd / widest) : 0)
            }
            .frame(height: 8)
            .accessibilityHidden(true)
            Text(label).fontWeight(.medium).frame(width: 96, alignment: .trailing)
            if let difference { Text(difference).foregroundStyle(.secondary).frame(width: 150, alignment: .trailing) }
        }
        .font(.callout).monospacedDigit()
        .padding(.vertical, 7)
        .accessibilityElement(children: .combine)
    }

    private func picker(_ targets: [String]) -> some View {
        let (known, catalog) = appState.pricedModels
        let query = state.search.trimmingCharacters(in: .whitespaces).lowercased()
        let shown = query.isEmpty ? known : (known + catalog).filter { $0.lowercased().contains(query) }
        return VStack(alignment: .leading, spacing: 8) {
            TextField(L("搜索模型"), text: $state.search).textFieldStyle(.roundedBorder)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 5) {
                    ForEach(shown.prefix(200), id: \.self) { model in
                        Toggle(model, isOn: Binding(get: { targets.contains(model) }, set: { on in
                            state.chosen = on ? targets + [model] : targets.filter { $0 != model }
                        }))
                        .toggleStyle(.checkbox)
                    }
                    if shown.isEmpty { Text(L("没有找到有价格的模型。")).foregroundStyle(.secondary) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(height: 260)
            HStack {
                Text(L("已选 \(targets.count) 个")).foregroundStyle(.secondary)
                Spacer()
                Button(L("恢复推荐")) { state.chosen = nil }.disabled(state.chosen == nil)
            }
            .font(.callout)
        }
        .padding(14)
        .frame(width: 320)
    }

    private var currency: CurrencyCode { appState.preferences.currency }
    private var rate: Double? { appState.exchangeRates[currency] }
    private func amount(_ tokens: Int64) -> String { PulseDateHelpers.formatCompactTokens(tokens, unitStyle: appState.preferences.tokenUnitStyle) }
    private func money(_ usd: Double) -> String { PulseDateHelpers.formatCurrency(usd, currency: currency, rateFromUSD: rate) }
    private func price(_ rule: PricingRule) -> String {
        func usd(_ value: Double) -> String { "$" + value.formatted(.number.precision(.fractionLength(0...3)).locale(Locale(identifier: "en_US"))) }
        return L("每百万：输入 \(usd(rule.inputPerMTok)) · 缓存 \(usd(rule.cacheReadPerMTok)) · 输出 \(usd(rule.outputPerMTok))")
    }
    private func change(_ difference: Double, of actual: Double) -> String {
        guard actual > 0, abs(difference) >= actual * 0.005 else { return L("基本相同") }
        let sign = difference > 0 ? "+" : "−"
        return "\(sign)\(money(abs(difference))) (\(sign)\((abs(difference) / actual).formatted(.percent.precision(.fractionLength(0)))))"
    }
}
