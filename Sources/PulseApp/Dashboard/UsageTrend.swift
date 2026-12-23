import PulseCore
import SwiftUI

extension PulseAppState {
    var seriesSlots: SeriesSlots {
        SeriesSlots(ranking: modelRanking, count: PulseTheme.seriesCount)
    }
}

/// Turns a stretch of the trend into columns, with the models used most as series and the rest as one.
struct TrendColumns {
    let series: [ChartSeries]
    let columns: [ChartColumn]
    let ticks: [[Int]]

    static let otherID = "\u{0}other"

    @MainActor
    init(_ trend: TrendSeries, window: Range<Int>? = nil, app: PulseAppState, limit: Int = 6, calendar: Calendar = .current) {
        let window = (window ?? trend.axis.indices).clamped(to: trend.axis.indices)
        // Ranked over the whole range, so that panning does not swap series.
        let totals = trend.bins.reduce(into: [String: Int64]()) { sum, bin in
            for (model, use) in bin.sample.use where use.tokens > 0 { sum[model, default: 0] += use.tokens }
        }
        let ranked = totals.sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }.map(\.key)
        let shown = ranked.count <= limit + 1 ? ranked : Array(ranked.prefix(limit))
        let slots = app.seriesSlots.assign(shown)
        let order = app.seriesSlots.order(shown)
        var series = order.map { ChartSeries(id: $0, name: Self.name($0), slot: slots[$0]) }
        let hasOther = shown.count < ranked.count
        if hasOther { series.append(ChartSeries(id: Self.otherID, name: L("其他 \(ranked.count - shown.count) 个模型"), slot: nil)) }
        self.series = series

        let currency = app.preferences.currency, rate = app.exchangeRates[currency]
        let bins = trend.axis[window]
        let spansYears = bins.first.map { !calendar.isDate($0.range.start, equalTo: bins.last!.range.start, toGranularity: .year) } ?? false
        let clock = DateFormatter()
        clock.dateFormat = "HH:mm"
        columns = bins.map { bin in
            var values = order.map { bin.sample.use[$0]?.tokens ?? 0 }
            if hasOther { values.append(bin.sample.tokens - values.reduce(0, +)) }
            return ChartColumn(label: Self.label(bin.range.start, scale: trend.scale, spansYears: spansYears, clock: clock, calendar: calendar),
                               title: Self.title(bin.range, scale: trend.scale, calendar: calendar), values: values,
                               recorded: bin.sample.count > 0,
                               note: L("\(bin.sample.count.formatted()) 次调用 · API 估算 \(bin.sample.costLabel(currency: currency, rate: rate))"))
        }
        let starts = bins.map(\.range.start)
        func where_(_ test: (DateComponents) -> Bool) -> [Int] {
            starts.indices.filter { test(calendar.dateComponents([.month, .day, .hour, .minute, .weekday], from: starts[$0])) }
        }
        switch trend.scale {
        case .halfHour, .hour:
            ticks = [where_ { $0.hour == 0 && $0.minute == 0 }, where_ { $0.hour! % 12 == 0 && $0.minute == 0 },
                     where_ { $0.hour! % 6 == 0 && $0.minute == 0 }, where_ { $0.hour! % 3 == 0 && $0.minute == 0 }, where_ { $0.minute == 0 }]
        case .day:
            ticks = [where_ { $0.day == 1 }, where_ { $0.day == 1 || $0.day == 15 }, where_ { $0.weekday == 2 }]
        case .week:
            let firsts = starts.indices.filter { Self.firstOfMonth(inWeek: starts[$0], calendar) != nil }
            ticks = [firsts.filter { (Self.firstOfMonth(inWeek: starts[$0], calendar)! - 1) % 3 == 0 }, firsts]
        case .month:
            ticks = [where_ { $0.month == 1 }, where_ { ($0.month! - 1) % 3 == 0 }]
        }
    }

    /// The month that begins within this week, if one does.
    private static func firstOfMonth(inWeek start: Date, _ calendar: Calendar) -> Int? {
        let end = calendar.date(byAdding: .day, value: 6, to: start) ?? start
        let day = calendar.component(.day, from: end)
        return day <= 7 ? calendar.component(.month, from: end) : nil
    }

    static func name(_ model: String) -> String { model.isEmpty || model == "unknown" ? L("模型未提供") : model }

    private static func label(_ date: Date, scale: TrendScale, spansYears: Bool, clock: DateFormatter, calendar: Calendar) -> String {
        let c = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        let year = c.year ?? 0, month = c.month ?? 0, day = c.day ?? 0
        switch scale {
        case .halfHour, .hour: return c.hour == 0 && c.minute == 0 ? "\(month)/\(day)" : clock.string(from: date)
        case .week:
            guard let first = firstOfMonth(inWeek: date, calendar) else { return "\(month)/\(day)" }
            return first == 1 && spansYears ? Localization.year(month == 12 ? year + 1 : year) : Localization.month(first)
        case .day: return day == 1 ? (month == 1 && spansYears ? Localization.year(year) : Localization.month(month)) : "\(month)/\(day)"
        case .month: return month == 1 && spansYears ? Localization.year(year) : Localization.month(month)
        }
    }

    static func title(_ range: DateInterval, scale: TrendScale, calendar: Calendar = .current) -> String {
        switch scale {
        case .halfHour, .hour:
            return intervalLabel(range.start, range.end)
        case .day:
            return Localization.dateFormatter(L("yyyy年M月d日 EEE"), calendar: calendar).string(from: range.start)
        case .week:
            return Localization.dateFormatter(L("yyyy年M月d日"), calendar: calendar).string(from: range.start) + " – "
                + Localization.dateFormatter(L("M月d日"), calendar: calendar).string(from: range.end.addingTimeInterval(-1))
        case .month:
            return Localization.dateFormatter(L("yyyy年M月"), calendar: calendar).string(from: range.start)
        }
    }
}

struct ChartLegend: View {
    let series: [ChartSeries]
    var body: some View {
        FlowRow(spacing: 14, lineSpacing: 5) {
            ForEach(series) { item in
                HStack(spacing: 5) {
                    RoundedRectangle(cornerRadius: 2).fill(item.color).frame(width: 8, height: 8)
                    Text(item.name).lineLimit(1)
                }
            }
        }
        .font(.caption).foregroundStyle(.secondary)
        .accessibilityElement(children: .combine)
    }
}

/// Lays items out in rows, like words in a paragraph.
struct FlowRow: Layout {
    var spacing: CGFloat = 8
    var lineSpacing: CGFloat = 6

    private func rows(_ width: CGFloat, _ subviews: Subviews) -> (points: [CGPoint], size: CGSize) {
        var points: [CGPoint] = [], x: CGFloat = 0, y: CGFloat = 0, line: CGFloat = 0, widest: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.init(width: width, height: nil))
            if x > 0, x + size.width > width { x = 0; y += line + lineSpacing; line = 0 }
            points.append(CGPoint(x: x, y: y))
            x += size.width + spacing
            widest = max(widest, x - spacing)
            line = max(line, size.height)
        }
        return (points, CGSize(width: widest, height: y + line))
    }
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        rows(proposal.width ?? .infinity, subviews).size
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (view, point) in zip(subviews, rows(bounds.width, subviews).points) {
            view.place(at: CGPoint(x: bounds.minX + point.x, y: bounds.minY + point.y), proposal: .init(width: bounds.width, height: nil))
        }
    }
}

/// The trend as it appears in a card. Drag to zoom in, click a column to see its sessions.
struct UsageTrend: View {
    let appState: PulseAppState
    let ui: DashboardUIState
    let report: AnalyticsReport
    var height: CGFloat = 200
    var showsLegend = true
    var singleDay = false

    var body: some View {
        let scale = singleDay ? .hour : TrendInspector.defaultScale(report)
        let trend = TrendSeries(report: report, scale: scale, trimsStart: TrendInspector.trims(report))
        if trend.total <= 0 {
            ContentUnavailableView(L("该时段暂无记录"), systemImage: "chart.bar").frame(height: height)
        } else {
            let data = TrendColumns(trend, app: appState)
            VStack(alignment: .leading, spacing: 8) {
                StackedColumns(series: data.series, columns: data.columns, ticks: data.ticks, unit: appState.preferences.tokenUnitStyle,
                               pickHint: L("查看会话"),
                               onPick: { i in
                                   guard trend.axis[i].sample.count > 0 else { return }
                                   ui.showDay = false
                                   ui.openSessions()
                                   appState.selectInterval(trend.axis[i].range)
                               },
                               onSelect: singleDay ? nil : { range in
                                   ui.trendDetail.focus = DateInterval(start: trend.axis[range.lowerBound].range.start, end: trend.axis[range.upperBound - 1].range.end)
                                   ui.showTrend = true
                               })
                    .frame(height: height)
                if showsLegend { ChartLegend(series: data.series) }
                HStack {
                    Text(L("每柱 \(scale.spanLabel)"))
                    Spacer()
                    Text(singleDay ? L("点击柱形查看会话") : L("拖选一段放大 · 点击柱形查看会话"))
                }
                .font(.caption).foregroundStyle(.tertiary).lineLimit(1)
            }
        }
    }
}

extension TrendScale {
    var spanLabel: String {
        switch self {
        case .halfHour: L("30 分钟")
        case .hour: L("1 小时")
        case .day: L("1 天")
        case .week: L("1 周")
        case .month: L("1 个月")
        }
    }
    var unitName: String {
        switch self {
        case .halfHour, .hour: L("个时段")
        case .day: L("天")
        case .week: L("周")
        case .month: L("个月")
        }
    }
}

@MainActor @Observable final class TrendDetailState {
    var editRange = false
    var scale: TrendScale = .day
    var series: TrendSeries?
    /// The columns on screen.
    var window = 0..<0
    /// The stretch of time to show, kept while the scale changes.
    var focus: DateInterval?
    var pinned: Int?
    var isolated: String?
}

/// The full trend: every scale, zoom by dragging, and the model mix of whatever is on screen.
struct TrendInspector: View {
    @Bindable var appState: PulseAppState
    @Bindable var ui: DashboardUIState
    @Bindable var state: TrendDetailState
    private static let widest = 124

    static func trims(_ report: AnalyticsReport) -> Bool { report.endDate.timeIntervalSince(report.startDate) > 400 * 86_400 }
    static func span(_ report: AnalyticsReport) -> DateInterval {
        let first = trims(report) ? report.trendSamples.keys.min() ?? report.startDate : report.startDate
        return DateInterval(start: min(first, report.endDate), end: report.endDate)
    }
    static func defaultScale(_ report: AnalyticsReport) -> TrendScale { .fitting(span(report), columns: 93) }

    private struct Request: Equatable {
        let scale: TrendScale, start: Date, end: Date, events: Int, tokens: Int64, usd: Double
        init(_ scale: TrendScale, _ r: AnalyticsReport) {
            self.scale = scale
            (start, end, events, tokens, usd) = (r.startDate, r.endDate, r.eventCount, r.cost.totalTokens, r.cost.estimatedAPIEquivalentUSD)
        }
    }

    var body: some View {
        let report = appState.activeReport
        VStack(alignment: .leading, spacing: 12) {
            header(report)
            if let series = state.series, series.total > 0, !state.window.isEmpty {
                content(series)
            } else if state.series == nil {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ContentUnavailableView(L("当前筛选无记录"), systemImage: "chart.bar")
            }
        }
        .padding(18)
        .frame(width: 940, height: 650)
        .onAppear {
            state.editRange = false
            state.isolated = nil
            state.scale = state.focus.map { .fitting($0, columns: 96) } ?? Self.defaultScale(report)
        }
        .onDisappear { state.focus = nil; state.pinned = nil }
        .onChange(of: DateInterval(start: report.startDate, end: max(report.startDate, report.endDate))) {
            state.focus = nil
            state.scale = Self.defaultScale(report)
        }
        .task(id: Request(state.scale, report)) {
            let scale = state.scale, trims = Self.trims(report)
            let made = await Task.detached(priority: .userInitiated) { TrendSeries(report: report, scale: scale, trimsStart: trims) }.value
            guard !Task.isCancelled else { return }
            state.pinned = nil
            state.window = Self.window(for: state.focus, in: made)
            state.series = made
        }
    }

    /// Columns that cover `focus`. Without one, the most recent stretch that fits.
    private static func window(for focus: DateInterval?, in series: TrendSeries) -> Range<Int> {
        let all = series.axis.indices
        guard let focus, let first = all.first(where: { series.axis[$0].range.end > focus.start }),
              let last = all.last(where: { series.axis[$0].range.start < focus.end }), first <= last else {
            return max(0, all.count - widest)..<all.count
        }
        return max(first, last + 1 - widest)..<last + 1
    }

    private func header(_ report: AnalyticsReport) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(L("使用趋势")).font(.title2.bold())
                Text(visibleRange.map { intervalLabel($0.start, $0.end) } ?? intervalLabel(report.startDate, report.endDate))
                    .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                    .help(L("\(TimeZone.current.identifier) · 包含开始，不含结束"))
            }
            Spacer()
            Button(L("调整日期"), systemImage: "calendar") {
                ui.prepareRange(appState)
                state.editRange = true
            }
            .popover(isPresented: $state.editRange) {
                RangeEditor(appState: appState, ui: ui) { state.editRange = false }.padding().frame(width: 410)
            }
            .help(L("修改全局范围，同步更新总览、项目与会话"))
            Picker(L("粒度"), selection: Binding(get: { state.scale }, set: { next in
                state.focus = visibleRange
                state.scale = next
            })) {
                ForEach(TrendScale.allCases, id: \.self) { scale in
                    Text(scale.title).tag(scale)
                        .selectionDisabled(scale.columns(in: Self.span(report)) > TrendSeries.axisLimit)
                }
            }
            .labelsHidden().pickerStyle(.segmented).fixedSize()
            Button(L("完成")) { ui.showTrend = false }.keyboardShortcut(.cancelAction)
        }
    }

    private var visibleRange: DateInterval? {
        guard let axis = state.series?.axis, !state.window.isEmpty, state.window.upperBound <= axis.count else { return nil }
        return DateInterval(start: axis[state.window.lowerBound].range.start, end: axis[state.window.upperBound - 1].range.end)
    }

    @ViewBuilder private func content(_ series: TrendSeries) -> some View {
        let window = state.window.clamped(to: series.axis.indices)
        let data = TrendColumns(series, window: window, app: appState)
        let visible = series.summary(window)
        let currency = appState.preferences.currency, rate = appState.exchangeRates[currency]
        let recorded = window.filter { series.axis[$0].sample.count > 0 }
        let peak = recorded.max { series.axis[$0].sample.tokens < series.axis[$1].sample.tokens }

        HStack(alignment: .top, spacing: 26) {
            metric(L("Token"), visible.tokens.formatted())
            metric(L("API 估算"), visible.costLabel(currency: currency, rate: rate))
            metric(L("调用"), visible.count.formatted())
            metric(L("会话"), visible.sessions.count.formatted())
            metric(L("有记录"), "\(recorded.count) / \(window.count) \(series.scale.unitName)")
            if let peak {
                Button { state.pinned = peak } label: {
                    metric(L("峰值 · \(TrendColumns.title(series.axis[peak].range, scale: series.scale))"),
                           PulseDateHelpers.formatCompactTokens(series.axis[peak].sample.tokens, unitStyle: appState.preferences.tokenUnitStyle))
                }
                .buttonStyle(.plain).help(L("在图中定位峰值"))
            }
            Spacer(minLength: 0)
        }

        StackedColumns(series: data.series, columns: data.columns, ticks: data.ticks, unit: appState.preferences.tokenUnitStyle,
                       isolated: state.isolated, pinned: state.pinned.map { $0 - window.lowerBound }, pickHint: L("固定时段"),
                       onPick: { i in
                           let index = window.lowerBound + i
                           state.pinned = state.pinned == index ? nil : index
                       },
                       onSelect: { zoom(to: $0.lowerBound + window.lowerBound..<$0.upperBound + window.lowerBound, in: series) },
                       onPan: { pan($0, in: series) })
            .frame(height: 208)

        if window.count < series.axis.count {
            HStack(spacing: 10) {
                TrendNavigator(series: series, window: window) { state.window = $0; state.pinned = nil; state.focus = nil }
                    .frame(height: 30).padding(.leading, PlotView.inset)
                Button(L("显示全部")) {
                    state.focus = nil
                    let fit = Self.defaultScale(appState.activeReport)
                    if fit == state.scale { state.window = series.axis.indices; state.pinned = nil } else { state.scale = fit }
                }
                .controlSize(.small)
            }
        }
        legend(data.series, visible)
        Divider()
        detail(series, visible, colors: Dictionary(uniqueKeysWithValues: data.series.compactMap { item in item.slot.map { (item.id, $0) } }))
    }

    private func legend(_ items: [ChartSeries], _ visible: TrendSample) -> some View {
        FlowRow(spacing: 6, lineSpacing: 4) {
            ForEach(items) { item in
                let active = state.isolated == item.id
                Button { state.isolated = active ? nil : item.id } label: {
                    HStack(spacing: 5) {
                        RoundedRectangle(cornerRadius: 2).fill(item.color).frame(width: 8, height: 8)
                        Text(item.name).lineLimit(1)
                    }
                    .padding(.horizontal, 7).padding(.vertical, 3)
                    .background(active ? AnyShapeStyle(PulseTheme.insetSurface) : AnyShapeStyle(.clear), in: Capsule())
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .foregroundStyle(state.isolated == nil || active ? .primary : .secondary)
                .help(active ? L("显示全部模型") : L("突出显示 \(item.name)"))
            }
        }
        .font(.caption)
        .padding(.leading, -7)
    }

    @ViewBuilder private func detail(_ series: TrendSeries, _ visible: TrendSample, colors: [String: Int]) -> some View {
        let pinned = state.pinned.flatMap { series.axis.indices.contains($0) ? series.axis[$0] : nil }
        let sample = pinned?.sample ?? visible
        let range = pinned?.range ?? visibleRange
        let currency = appState.preferences.currency
        HStack(alignment: .firstTextBaseline) {
            Text(pinned.map { TrendColumns.title($0.range, scale: series.scale) } ?? L("所选范围的模型构成")).font(.headline)
            if pinned != nil {
                Text(sample.count == 0 ? L("无记录") : L("\(sample.tokens.formatted()) Token · \(sample.count) 次调用 · \(sample.costLabel(currency: currency, rate: appState.exchangeRates[currency]))"))
                    .font(.callout).foregroundStyle(.secondary).monospacedDigit().lineLimit(1)
            }
            Spacer()
            if pinned != nil {
                Button(L("取消固定")) { state.pinned = nil }
                if state.scale != .halfHour, let range {
                    Button(L("放大此时段")) { state.focus = range; state.scale = .fitting(range, columns: 60) }
                }
            }
            if let range {
                Button(L("设为全局范围")) { appState.selectInterval(range) }
                    .help(L("总览、项目、会话与成本都只看这段时间"))
                Button(L("查看会话")) {
                    ui.showTrend = false
                    ui.openSessions()
                    appState.selectInterval(range)
                }
                .buttonStyle(.borderedProminent)
                .disabled(sample.count == 0)
            }
        }
        .controlSize(.small)
        ModelUseRows(appState: appState, use: sample.use, total: sample.tokens, shared: colors)
    }

    private func zoom(to columns: Range<Int>, in series: TrendSeries) {
        let range = DateInterval(start: series.axis[columns.lowerBound].range.start, end: series.axis[columns.upperBound - 1].range.end)
        let finer = TrendScale.fitting(range, columns: 96)
        state.pinned = nil
        state.focus = range
        // A handful of wide columns says little, so step down to a finer scale.
        if columns.count < 12, finer != state.scale { state.scale = finer } else { state.window = columns }
    }

    private func pan(_ delta: Int, in series: TrendSeries) {
        let count = state.window.count
        let start = min(series.axis.count - count, max(0, state.window.lowerBound + delta))
        guard start != state.window.lowerBound else { return }
        state.window = start..<start + count
        state.focus = nil
    }

    private func metric(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.title3.weight(.semibold)).monospacedDigit()
        }
        .lineLimit(1)
    }
}

/// The whole range in miniature. Drag the frame to move through it.
private struct TrendNavigator: View {
    let series: TrendSeries
    let window: Range<Int>
    let move: (Range<Int>) -> Void
    // Spelled out because the @State macro needs a plugin that the Command Line Tools do not include.
    private let _grabbed = State<Int?>(initialValue: nil)
    private var grabbed: Int? {
        get { _grabbed.wrappedValue }
        nonmutating set { _grabbed.wrappedValue = newValue }
    }

    var body: some View {
        GeometryReader { geo in
            let count = series.axis.count, pitch = geo.size.width / CGFloat(max(1, count))
            Canvas { context, size in
                let slots = min(count, max(1, Int(size.width / 2)))
                var sums = [Double](repeating: 0, count: slots)
                for (i, bin) in series.axis.enumerated() where bin.sample.tokens > 0 { sums[i * slots / count] += Double(bin.sample.tokens) }
                let high = max(1, sums.max() ?? 1), w = size.width / CGFloat(slots)
                for (i, value) in sums.enumerated() where value > 0 {
                    let h = max(1, (size.height - 6) * value / high)
                    context.fill(Path(CGRect(x: CGFloat(i) * w, y: size.height - 3 - h, width: max(1, w * 0.8), height: h)), with: .color(.secondary.opacity(0.55)))
                }
            }
            .background(PulseTheme.insetSurface, in: RoundedRectangle(cornerRadius: 5))
            RoundedRectangle(cornerRadius: 5)
                .fill(Color.accentColor.opacity(0.14))
                .strokeBorder(Color.accentColor.opacity(0.8), lineWidth: 1)
                .frame(width: max(10, pitch * CGFloat(window.count)))
                .offset(x: min(geo.size.width - 10, pitch * CGFloat(window.lowerBound)))
            Color.clear.contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                    let at = Int(drag.location.x / pitch)
                    let hold = grabbed ?? (window.contains(Int(drag.startLocation.x / pitch)) ? Int(drag.startLocation.x / pitch) - window.lowerBound : window.count / 2)
                    grabbed = hold
                    let start = min(count - window.count, max(0, at - hold))
                    if start != window.lowerBound { move(start..<start + window.count) }
                }.onEnded { _ in grabbed = nil })
        }
        .accessibilityLabel(L("全部时段缩略图"))
        .accessibilityAdjustableAction { direction in
            let step = max(1, window.count / 2) * (direction == .increment ? 1 : -1)
            let start = min(series.axis.count - window.count, max(0, window.lowerBound + step))
            move(start..<start + window.count)
        }
    }
}

/// Which models made up a period: tokens, share and estimated cost.
struct ModelUseRows: View {
    let appState: PulseAppState
    let use: [String: ModelUse]
    let total: Int64
    var limit: Int?
    /// Colours already used by a chart next to the list.
    var shared: [String: Int]?

    var body: some View {
        let ranked = use.sorted { $0.value.tokens == $1.value.tokens ? $0.key < $1.key : $0.value.tokens > $1.value.tokens }
        let slots = shared ?? appState.seriesSlots.assign(ranked.prefix(limit.map { min($0, 7) } ?? 7).map(\.key))
        let currency = appState.preferences.currency, rate = appState.exchangeRates[currency]
        let rows = LazyVStack(spacing: 8) {
            ForEach(ranked.prefix(limit ?? .max), id: \.key) { model, use in
                let share = total > 0 ? Double(use.tokens) / Double(total) : 0
                VStack(spacing: 4) {
                    HStack(spacing: 8) {
                        RoundedRectangle(cornerRadius: 2).fill(PulseTheme.seriesColor(slots[model])).frame(width: 8, height: 8)
                        Text(TrendColumns.name(model)).lineLimit(1).truncationMode(.middle).help(model)
                        Spacer(minLength: 8)
                        Text(PulseDateHelpers.formatCompactTokens(use.tokens, unitStyle: appState.preferences.tokenUnitStyle))
                            .help(L("\(use.tokens.formatted()) Token"))
                            .frame(minWidth: 62, alignment: .trailing)
                        Text(total > 0 ? share.formatted(.percent.precision(.fractionLength(1))) : "—")
                            .foregroundStyle(.secondary).frame(width: 52, alignment: .trailing)
                        EstimateLabel(text: use.costLabel(currency: currency, rate: rate))
                            .foregroundStyle(.secondary).frame(width: 78, alignment: .trailing)
                    }
                    GeometryReader { geo in
                        Capsule().fill(PulseTheme.insetSurface)
                        Capsule().fill(PulseTheme.seriesColor(slots[model])).frame(width: max(2, geo.size.width * share))
                    }
                    .frame(height: 3)
                }
            }
            if let limit, ranked.count > limit {
                let rest = ranked.dropFirst(limit).reduce(Int64(0)) { $0 + $1.value.tokens }
                Text(L("另有 \(ranked.count - limit) 个模型，共 \(PulseDateHelpers.formatCompactTokens(rest, unitStyle: appState.preferences.tokenUnitStyle)) Token"))
                    .foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .font(.callout).monospacedDigit()
        if limit == nil {
            ScrollView { rows.padding(.trailing, 12) }
        } else {
            rows
        }
    }
}
