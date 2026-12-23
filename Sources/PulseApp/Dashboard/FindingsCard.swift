import PulseCore
import SwiftUI

/// What stands out in the selected range. Every line is computed from local records and leads to the records behind it.
struct FindingsCard: View {
    let appState: PulseAppState
    let ui: DashboardUIState
    let openPricing: () -> Void

    private struct Finding: Identifiable {
        let id: String
        let symbol: String
        let text: String
        let detail: String
        let action: String
        let open: () -> Void
    }

    var body: some View {
        let findings = findings
        if appState.activeReport.eventCount > 0 {
            GroupBox {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(L("值得留意与建议")).font(.headline)
                        Spacer()
                        Text(L("由所选时段的本地记录直接算出")).font(.caption).foregroundStyle(.secondary)
                    }
                    if findings.isEmpty {
                        Text(L("用量分布平稳，没有特别突出的会话或日期。")).font(.callout).foregroundStyle(.secondary).padding(.vertical, 6)
                    }
                    ForEach(findings) { item in
                        if item.id != findings.first?.id { Divider() }
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Image(systemName: item.symbol).foregroundStyle(.secondary).frame(width: 18)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.text)
                                Text(item.detail).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer(minLength: 10)
                            Button(item.action, action: item.open).buttonStyle(.link)
                        }
                        .font(.callout).monospacedDigit()
                        .padding(.vertical, 7)
                    }
                }
                .padding(6)
            }
        }
    }

    private var findings: [Finding] {
        let report = appState.activeReport, scan = appState.sessionScan
        let unit = appState.preferences.tokenUnitStyle
        func amount(_ tokens: Int64) -> String { PulseDateHelpers.formatCompactTokens(tokens, unitStyle: unit) }
        func percent(_ value: Double) -> String { value.formatted(.percent.precision(.fractionLength(value < 0.1 ? 1 : 0))) }
        func sessions(_ flag: SessionFlag) -> () -> Void {
            { ui.openSessions(); ui.sessionFlag = flag }
        }
        var list: [Finding] = []

        let days = report.days.filter { $0.totalTokens > 0 }
        if days.count >= 7, let top = days.max(by: { $0.totalTokens < $1.totalTokens }) {
            let median = days.map(\.totalTokens).sorted()[days.count / 2]
            let ratio = Double(top.totalTokens) / Double(max(1, median))
            if ratio >= 2 {
                list.append(Finding(id: "day", symbol: "calendar", text: L("\(TrendColumns.title(DateInterval(start: top.date, duration: 1), scale: .day))用量最高，为 \(amount(top.totalTokens))"),
                                    detail: L("是活跃日中位数 \(amount(median)) 的 \(ratio.formatted(.number.precision(.fractionLength(1)))) 倍"), action: L("查看当天")) {
                    ui.inspectDate = top.date
                    ui.activePage = .activity
                })
            }
        }
        let heavy = scan.count(.heavy)
        if heavy > 0, heavy * 4 <= report.sessions.count {
            list.append(Finding(id: "heavy", symbol: SessionFlag.heavy.symbol, text: L("\(heavy) 个会话用掉了 \(percent(scan.heavyShare)) 的 Token"),
                                detail: L("这个时段共有 \(report.sessions.count) 个会话"), action: L("查看会话"), open: sessions(.heavy)))
        }
        for advice in appState.advice { list.append(finding(advice, sessions: sessions)) }
        return list
    }

    /// What could be done differently, with the numbers behind it. Savings are estimates for the same number of tokens.
    private func finding(_ advice: UsageAdvice, sessions: (SessionFlag) -> () -> Void) -> Finding {
        let currency = appState.preferences.currency
        func amount(_ tokens: Int64) -> String { PulseDateHelpers.formatCompactTokens(tokens, unitStyle: appState.preferences.tokenUnitStyle) }
        func money(_ usd: Double) -> String { PulseDateHelpers.formatCurrency(usd, currency: currency, rateFromUSD: appState.exchangeRates[currency]) }
        func percent(_ value: Double) -> String { value.formatted(.percent.precision(.fractionLength(value < 0.1 ? 1 : 0))) }

        switch advice {
        case let .expensiveModel(model, usd, share, other, otherUSD):
            return Finding(id: advice.id, symbol: "dollarsign.arrow.circlepath",
                           text: L("\(TrendColumns.name(model)) 占估算费用的 \(percent(share))，为 \(money(usd))"),
                           detail: L("同样的 Token 按你也在用的 \(TrendColumns.name(other)) 标价约为 \(money(otherUSD))。两者能力不同，可以考虑把简单任务交给它。"),
                           action: L("模拟比较")) {
                ui.simulation.source = model
                ui.activePage = .costs
                ui.requestSimulator = true
            }
        case let .longContext(calls, extraUSD):
            return Finding(id: advice.id, symbol: "arrow.up.left.and.arrow.down.right",
                           text: L("\(calls) 次调用超过长上下文门槛，按更高单价估算"),
                           detail: L("比普通单价多约 \(money(extraUSD))。及时压缩上下文或另开会话，可以避免越过门槛。"),
                           action: L("查看会话"), open: { ui.openSessions() })
        case let .lowCache(count, input, rate, usual, savingUSD):
            var detail = L("把相关工作留在同一个会话、少在中途切换模型，更容易命中缓存。")
            if let usual, let savingUSD {
                detail = L("若达到其他会话的中位数 \(percent(usual))，同样的 Token 约可少 \(money(savingUSD))。") + (Localization.isEnglish ? " " : "") + detail
            }
            return Finding(id: advice.id, symbol: SessionFlag.lowCache.symbol, text: L("\(count) 个会话的 \(amount(input)) 输入只有 \(percent(rate)) 命中缓存"),
                           detail: detail, action: L("查看会话"), open: sessions(.lowCache))
        case let .largeCalls(count, tokens):
            return Finding(id: advice.id, symbol: SessionFlag.largeCalls.symbol, text: L("\(count) 个会话单次调用偏大，合计 \(amount(tokens)) Token"),
                           detail: L("平均每次调用达到同一工具会话中位数的 3 倍以上，通常是上下文较长。完成一件事后另开会话可以减小它。"),
                           action: L("查看会话"), open: sessions(.largeCalls))
        case let .dominantSession(id, project, tokens, share):
            return Finding(id: advice.id, symbol: "bubble.left.fill", text: L("一个会话用掉了 \(percent(share)) 的 Token（\(amount(tokens))）"),
                           detail: project, action: L("查看会话")) {
                ui.inspectingSession = appState.activeReport.sessions.first { $0.id == id }
            }
        case let .unpriced(models, share):
            let names = models.map(TrendColumns.name).reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
            return Finding(id: advice.id, symbol: SessionFlag.unpriced.symbol, text: L("\(percent(share)) 的 Token 没有价格，费用只是下限"),
                           detail: names.count > 3 ? L("\(names.prefix(3).joined(separator: ", ")) 等 \(names.count) 个模型") : names.joined(separator: ", "),
                           action: L("补充价格"), open: openPricing)
        }
    }
}
