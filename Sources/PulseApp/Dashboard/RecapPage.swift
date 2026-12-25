import AppKit
import PulseCore
import SwiftUI

@MainActor
@Observable
final class RecapState {
    var period = RecapPeriod.week {
        didSet { if period != oldValue { interval = period.interval(containing: min(Date(), interval.end.addingTimeInterval(-1))) } }
    }
    var interval = RecapPeriod.week.interval(containing: Date())
    var recap: UsageRecap?
    var isLoading = true
    var showsShare = false

    // What the shared picture shows. Names of projects are private until the user adds them.
    var cardShowsCost = true
    var cardShowsProjects = false
    var cardSignature = ""
    var cardIsDark = false
}

/// A week, month or year at a glance.
extension DashboardView {
    var recapPage: some View {
        RecapPage(appState: appState, ui: ui, state: ui.recap)
    }
}

private struct RecapPage: View {
    let appState: PulseAppState
    let ui: DashboardUIState
    @Bindable var state: RecapState

    private struct Request: Equatable {
        let period: RecapPeriod
        let start: Date
        let records: Int64
        let firstDay: String?
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            controls
            if let recap = state.recap {
                summary(recap)
                chart(recap)
                HStack(alignment: .top, spacing: 14) {
                    ranking(L("常用模型"), recap.models) { TrendColumns.name($0) }
                    ranking(L("常用工具"), recap.tools) { $0 }
                    ranking(L("主要项目"), recap.projects) { $0 }
                }
                .fixedSize(horizontal: false, vertical: true)
            } else if state.isLoading {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity).frame(height: 320)
            } else {
                ContentUnavailableView(L("这段时间没有用量记录"), systemImage: "calendar",
                                       description: Text(appState.lifetimeStats.firstUsedDay.map { L("记录从 \($0) 开始。") } ?? L("开始使用后，这里会显示回顾。")))
                    .frame(height: 320)
            }
        }
        .task(id: Request(period: state.period, start: state.interval.start, records: appState.lifetimeStats.allTimeTokens, firstDay: appState.lifetimeStats.firstUsedDay)) {
            guard appState.lifetimeStats.firstUsedDay != nil else { state.isLoading = false; return }
            state.isLoading = state.recap?.period != state.period
            if let made = await appState.loadRecap(state.period, state.interval) { state.recap = made.recap }
            state.isLoading = false
        }
        .sheet(isPresented: $state.showsShare) {
            if let recap = state.recap { RecapShareSheet(appState: appState, state: state, recap: recap) }
        }
    }

    private var controls: some View {
        let next = state.period.moved(state.interval, by: 1)
        let first = appState.lifetimeStats.firstUsedDay.map { PulseDateHelpers.localDayString(from: state.interval.start) > $0 } ?? false
        return HStack(spacing: 10) {
            Picker(L("回顾周期"), selection: $state.period) {
                ForEach(RecapPeriod.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented).labelsHidden().fixedSize()
            Spacer()
            Button(L("上一段"), systemImage: "chevron.left") { state.interval = state.period.moved(state.interval, by: -1) }
                .labelStyle(.iconOnly).disabled(!first)
            Text(RecapText.name(state.period, state.interval)).font(.headline).monospacedDigit().frame(minWidth: 190)
            Button(L("下一段"), systemImage: "chevron.right") { state.interval = next }
                .labelStyle(.iconOnly).disabled(next.start > Date())
            Spacer()
            Button(L("制作分享卡片…"), systemImage: "square.and.arrow.up") { state.showsShare = true }
                .disabled(state.recap == nil)
        }
    }

    private func summary(_ recap: UsageRecap) -> some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .firstTextBaseline, spacing: 14) {
                    Text(L("\(amount(recap.use.tokens)) Token")).font(.largeTitle.weight(.bold)).fontDesign(.rounded).help(L("\(recap.use.tokens.formatted()) Token"))
                    Text("API " + recap.use.costLabel(currency: currency, rate: rate)).font(.title3.weight(.semibold)).fontDesign(.rounded)
                        .foregroundStyle(PulseTheme.costGreen).help(L("按模型单价估算，不是账单"))
                    Spacer()
                    Text(RecapText.comparison(recap)).font(.callout).foregroundStyle(.secondary)
                }
                .monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
                Divider()
                Grid(alignment: .leading, horizontalSpacing: 24, verticalSpacing: 14) {
                    let facts = RecapText.facts(recap, unit: unit, currency: currency, rate: rate, withCost: true)
                    ForEach(Array(stride(from: 0, to: facts.count, by: 4)), id: \.self) { start in
                        GridRow {
                            ForEach(facts[start..<min(start + 4, facts.count)], id: \.title) { fact in
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(fact.title).font(.caption).foregroundStyle(.secondary)
                                    Text(fact.value).font(.headline).monospacedDigit().lineLimit(1).minimumScaleFactor(0.8)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                    }
                }
                if let note = RecapText.coverage(recap) {
                    Divider()
                    Label(note, systemImage: "info.circle").font(.callout).foregroundStyle(.secondary)
                }
            }
            .padding(6)
        }
    }

    private func chart(_ recap: UsageRecap) -> some View {
        let scale: TrendScale = recap.period == .year ? .month : .day
        let columns = recap.bars.map { bar in
            ChartColumn(label: RecapText.barLabel(bar, recap.period), title: TrendColumns.title(bar.range, scale: scale), values: [bar.tokens ?? 0], recorded: bar.tokens != nil)
        }
        let all = Array(columns.indices)
        return GroupBox {
            VStack(alignment: .leading, spacing: 12) {
                Text(recap.period == .year ? L("每月用量") : L("每日用量")).font(.headline)
                StackedColumns(series: [ChartSeries(id: "all", name: L("Token"), slot: 0)], columns: columns,
                               ticks: recap.period == .month ? [all.filter { $0 % 7 == 0 }, all.filter { $0 % 2 == 0 }] : [all], unit: unit)
                    .frame(height: 190)
            }
            .padding(6)
        }
    }

    private func ranking(_ title: String, _ list: [UsageRecap.Ranked], name: @escaping (String) -> String) -> some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 9) {
                Text(title).font(.headline)
                ForEach(list) { item in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 8) {
                            Text(name(item.name)).lineLimit(1).truncationMode(.middle).help(item.fullName)
                            Spacer(minLength: 6)
                            Text(amount(item.tokens)).fontWeight(.medium)
                            Text(item.share.formatted(.percent.precision(.fractionLength(0)))).foregroundStyle(.secondary).frame(width: 40, alignment: .trailing)
                        }
                        ShareBar(share: item.share, color: PulseTheme.seriesColor(0))
                    }
                }
                if list.isEmpty { Text(L("没有记录")).foregroundStyle(.secondary) }
            }
            .font(.callout).monospacedDigit()
            .padding(6)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    private var currency: CurrencyCode { appState.preferences.currency }
    private var rate: Double? { appState.exchangeRates[currency] }
    private var unit: TokenUnitStyle { appState.preferences.tokenUnitStyle }
    private func amount(_ tokens: Int64) -> String { PulseDateHelpers.formatCompactTokens(tokens, unitStyle: unit) }
}

struct ShareBar: View {
    let share: Double
    let color: Color
    var track = PulseTheme.insetSurface
    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(track)
                Capsule().fill(color).frame(width: share > 0 ? max(3, geo.size.width * min(1, share)) : 0)
            }
        }
        .frame(height: 4)
        .accessibilityHidden(true)
    }
}

/// Texts that the page and the picture have in common.
enum RecapText {
    static func name(_ period: RecapPeriod, _ interval: DateInterval) -> String {
        switch period {
        case .week:
            days(interval)
        case .month:
            Localization.dateFormatter(L("yyyy年M月")).string(from: interval.start)
        case .year:
            Localization.year(Calendar.current.component(.year, from: interval.start))
        }
    }

    /// First and last day, both included.
    static func days(_ interval: DateInterval) -> String {
        let last = max(interval.start, interval.end.addingTimeInterval(-1))
        let full = Localization.dateFormatter(L("yyyy年M月d日")), short = Localization.dateFormatter(L("M月d日"))
        if Calendar.current.isDate(interval.start, inSameDayAs: last) { return full.string(from: interval.start) }
        let sameYear = Calendar.current.isDate(interval.start, equalTo: last, toGranularity: .year)
        // English puts the year at the end, so it goes with the last day there.
        return Localization.isEnglish
            ? (sameYear ? short : full).string(from: interval.start) + " – " + full.string(from: last)
            : full.string(from: interval.start) + " – " + (sameYear ? short : full).string(from: last)
    }

    static func barLabel(_ bar: UsageRecap.Bar, _ period: RecapPeriod) -> String {
        let calendar = Calendar.current
        switch period {
        case .week: return Localization.dateFormatter("EEE").string(from: bar.range.start)
        case .month: return "\(calendar.component(.day, from: bar.range.start))"
        case .year: return Localization.month(calendar.component(.month, from: bar.range.start))
        }
    }

    static func comparison(_ recap: UsageRecap) -> String {
        guard let change = recap.change else {
            return recap.previous == nil ? L("之前没有完整的记录可以比较") : L("前一段时间没有用量")
        }
        let name = switch (recap.period, recap.isInProgress) {
        case (.week, false): L("较上周")
        case (.week, true): L("较上周同期")
        case (.month, false): L("较上月")
        case (.month, true): L("较上月同期")
        case (.year, false): L("较上年")
        case (.year, true): L("较上年同期")
        }
        let size = change > 9.99 ? L("约 \(Int((change + 1).rounded())) 倍") : (change >= 0 ? "+" : "−") + abs(change).formatted(.percent.precision(.fractionLength(0)))
        return "\(name) \(size)"
    }

    /// Says so when the records do not cover the whole period.
    static func coverage(_ recap: UsageRecap) -> String? {
        let range = days(recap.covered)
        switch (recap.startsLate, recap.isInProgress) {
        case (true, true): return L("记录从中途开始，这段时间也还没有结束。实际覆盖 \(range)。")
        case (true, false): return L("记录从中途开始。实际覆盖 \(range)。")
        case (false, true): return L("这段时间还没有结束。实际覆盖 \(range)。")
        case (false, false): return nil
        }
    }

    static func facts(_ recap: UsageRecap, unit: TokenUnitStyle, currency: CurrencyCode, rate: Double?, withCost: Bool) -> [(title: String, value: String)] {
        let covered = Calendar.current.dateComponents([.day], from: recap.covered.start, to: recap.covered.end.addingTimeInterval(86_399)).day ?? 0
        var facts: [(title: String, value: String)] = [
            (L("会话"), recap.sessions.formatted()),
            (L("调用"), recap.calls.formatted()),
            (L("活跃日"), L("\(recap.activeDays) / \(max(covered, recap.activeDays)) 天")),
            (L("最长连续使用"), L("\(recap.longestStreak) 天"))
        ]
        if let day = recap.busiestDay {
            facts.append((L("用量最高的一天"), Localization.dateFormatter(L("M月d日")).string(from: day.date) + " · " + PulseDateHelpers.formatCompactTokens(day.tokens, unitStyle: unit)))
        }
        if let hour = recap.busiestHours { facts.append((L("最忙时段"), String(format: "%02d:00 – %02d:00", hour, (hour + 3) % 24))) }
        facts.append((L("缓存命中率"), recap.cacheHitRate.formatted(.percent.precision(.fractionLength(1)))))
        if withCost { facts.append((L("缓存估省"), PulseDateHelpers.formatCurrency(recap.cacheSavingsUSD, currency: currency, rateFromUSD: rate))) }
        else { facts.append((L("使用模型"), L("\(recap.modelCount) 个"))) }
        return facts
    }
}
