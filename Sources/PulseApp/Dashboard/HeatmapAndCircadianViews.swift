import AppKit
import PulseCore
import SwiftUI

struct HeatmapAndCircadianView: View {
    @Bindable var appState: PulseAppState
    @Bindable var ui: DashboardUIState
    var embedsScrollView: Bool = true
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let dayKey = Calendar.current.startOfDay(for: ui.inspectDate)
        Group {
            if embedsScrollView {
                ScrollView {
                    content.padding(20)
                }
                .navigationTitle("时段与热力图")
            } else {
                content
            }
        }
        .task {
            if appState.heatmapCells.isEmpty {
                await appState.refreshHeatmap()
            }
        }
        .task(id: "\(dayKey.timeIntervalSince1970)-\(appState.selectedProviderFilter?.rawValue ?? "all")-\(appState.lastUpdatedAt?.timeIntervalSince1970 ?? 0)-\(appState.projectSearchQuery)-\(appState.selectedProject?.id ?? "")") {
            ui.hourlyEventsReport = nil
            ui.selectedHeatmapDay = appState.heatmapCells.first { Calendar.current.isDate($0.date, inSameDayAs: dayKey) }
            await loadDayHourly(for: dayKey)
        }
    }

    private var content: some View {
        let unit = appState.preferences.tokenUnitStyle
        let cur = appState.preferences.currency
        let rate = appState.exchangeRates[cur]
        let streak = PulseCalendarGrid.streak(appState.heatmapCells)
        let isToday = Calendar.current.isDateInToday(ui.inspectDate)

        return LazyVStack(alignment: .leading, spacing: 14) {
            // 53-week GitHub-style Contribution Heatmap
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    Label("53 周活跃热力图", systemImage: "square.grid.3x3.fill")
                        .font(.headline)
                    Text("按工具统计 · 点击一天查看小时分布")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                    Spacer()
                    HStack(spacing: 14) {
                        Label("活跃 \(appState.heatmapCells.count) 天", systemImage: "flame")
                        Label("连续 \(streak.current) 天", systemImage: "bolt.fill")
                        Label("最长 \(streak.longest) 天", systemImage: "trophy")
                    }
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                }

                PulseCalendarGrid(
                    cells: appState.heatmapCells,
                    selectedDay: $ui.selectedHeatmapDay,
                    unitStyle: unit, weeks: 53
                ) { pickedDate in
                    ui.inspectDate = pickedDate
                }

                if let cell = ui.selectedHeatmapDay {
                    PulseHairline()
                    HStack(spacing: 12) {
                        Text(cell.day)
                            .font(.subheadline.monospaced().weight(.semibold))
                        Text("\(PulseDateHelpers.formatCompactTokens(cell.totalTokens, unitStyle: unit)) Tokens")
                            .font(.subheadline.weight(.semibold))
                            .monospacedDigit()
                        Text("\(cell.eventCount) 条调用")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                        Spacer()
                        ForEach(cell.providerTotals.keys.sorted(by: { $0.rawValue < $1.rawValue }), id: \.self) { pid in
                            HStack(spacing: 4) {
                                ProviderIconView(provider: pid, size: 12, colored: true)
                                Text(PulseDateHelpers.formatCompactTokens(cell.providerTotals[pid] ?? 0, unitStyle: unit))
                                    .font(.caption.monospacedDigit())
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(PulseTheme.insetSurface(for: colorScheme), in: Capsule())
                        }
                    }
                }
            }
            .bentoCard()

            // Historical Single-Day 24h Hourly Inspector
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    Label("24 小时用量回溯", systemImage: "calendar.day.timeline.left")
                        .font(.headline)

                    if let r = ui.hourlyEventsReport, r.cost.totalTokens > 0 {
                        Text("\(PulseDateHelpers.formatCompactTokens(r.cost.totalTokens, unitStyle: unit)) · \(r.cost.estimateLabel(currency: cur, rate: rate))")
                            .font(.caption.monospacedDigit().weight(.medium))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 3)
                            .background(PulseTheme.insetSurface(for: colorScheme), in: Capsule())
                    }

                    Spacer()

                    HStack(spacing: 4) {
                        Button {
                            stepInspectDate(by: -1)
                        } label: {
                            Image(systemName: "chevron.left")
                        }
                        .help("前一天")

                        DatePicker("", selection: $ui.inspectDate, in: ...Date(), displayedComponents: .date)
                            .labelsHidden()
                            .datePickerStyle(.compact)

                        Button("今天") {
                            ui.inspectDate = Calendar.current.startOfDay(for: Date())
                        }
                        .disabled(isToday)

                        Button {
                            stepInspectDate(by: 1)
                        } label: {
                            Image(systemName: "chevron.right")
                        }
                        .disabled(isToday)
                        .help("后一天")
                    }
                    .controlSize(.small)
                }

                if let r = ui.hourlyEventsReport, !r.buckets.isEmpty {
                    UsageTrend(appState: appState, ui: ui, report: r, singleDay: true)
                } else {
                    ContentUnavailableView("当日暂无用量记录", systemImage: "clock", description: Text("点击上方热力图或切换日期查看小时级分布。"))
                        .frame(height: 140)
                }
            }
            .bentoCard()

            // 4 Circadian Period Cards + 24h Clock Distribution
            VStack(alignment: .leading, spacing: 14) {
                Text("昼夜活跃节律（当前筛选范围）")
                    .font(.headline)

                HStack(spacing: 0) {
                    ForEach(Array(appState.activeReport.circadianPeriods.enumerated()), id: \.element.id) { idx, p in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 6) {
                                Text(p.label)
                                    .font(.caption.weight(.semibold))
                                Text(p.rangeText)
                                    .font(.caption2)
                                    .foregroundStyle(.tertiary)
                            }
                            Text(String(format: "%.1f%%", p.share * 100))
                                .font(.system(size: 20, weight: .bold, design: .rounded).monospacedDigit())
                            Text(PulseDateHelpers.formatCompactTokens(p.tokens, unitStyle: unit))
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, idx == 0 ? 4 : 14)
                        .padding(.vertical, 4)
                        if idx < appState.activeReport.circadianPeriods.count - 1 {
                            Divider().opacity(0.4).frame(height: 44)
                        }
                    }
                }

                PulseBars(labels: (0..<24).map { String(format: "%02d:00",$0) },
                          values: appState.activeReport.hourly24.map { [$0] },
                          palette: [PulseTheme.sapphire], unit: unit)
                    .frame(height: 186)
            }
            .bentoCard()

            // Weekday Distribution
            VStack(alignment: .leading, spacing: 12) {
                let labels = ["周一", "周二", "周三", "周四", "周五", "周六", "周日"]
                HStack {
                    Text("星期分布（周一至周日）")
                        .font(.headline)
                    Spacer()
                    HStack(spacing: 12) {
                        HStack(spacing: 4) {
                            Circle().fill(PulseTheme.oceanTeal).frame(width: 6.5, height: 6.5)
                            Text("工作日")
                        }
                        HStack(spacing: 4) {
                            Circle().fill(PulseTheme.warmAmber).frame(width: 6.5, height: 6.5)
                            Text("周末")
                        }
                    }
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                }

                PulseBars(labels: labels, values: appState.activeReport.weekday7.enumerated().map { i, value in
                    i >= 5 ? [0,value] : [value,0]
                }, palette: [PulseTheme.oceanTeal, PulseTheme.warmAmber], unit: unit)
                    .frame(height: 164)
            }
            .bentoCard()
        }
    }

    private func stepInspectDate(by days: Int) {
        let cal = Calendar.current
        let today = cal.startOfDay(for: Date())
        let candidate = cal.date(byAdding: .day, value: days, to: cal.startOfDay(for: ui.inspectDate)) ?? ui.inspectDate
        ui.inspectDate = min(candidate, today)
        ui.hoveredHourlyLabel = nil
    }

    private func loadDayHourly(for date: Date) async {
        let cal = Calendar.current
        let start = cal.startOfDay(for: date)
        let end = cal.date(byAdding: .day, value: 1, to: start) ?? start.addingTimeInterval(86_400)
        let engine = AnalyticsEngine(pricing: appState.pricingEngine)
        let result = try? await engine.buildReport(
            store: appState.store,
            startDate: start,
            endDate: end,
            isHourly: true,
            projectGroups: appState.projectGroups,
            subscriptions: [],
            projectSearchQuery: appState.projectSearchQuery,
            projectID: appState.selectedProject?.id,
            providerFilter: appState.selectedProviderFilter,
            currencyRatesFromUSD: appState.exchangeRates
        )
        guard !Task.isCancelled else { return }
        ui.hourlyEventsReport = result
        ui.hoveredHourlyLabel = nil
    }
}


/// A calendar-aligned axis. Empty days count, and labels never serve as data keys.
struct UsageTrend: View {
    let appState: PulseAppState
    let ui: DashboardUIState
    let report: AnalyticsReport
    var compact = false
    var singleDay = false
    private var hover: Int? {
        get { singleDay ? ui.hourHover : ui.trendHover }
        nonmutating set { if singleDay { ui.hourHover = newValue } else { ui.trendHover = newValue } }
    }
    @Environment(\.colorScheme) var scheme
    private struct Bin {
        let start: Date
        let end: Date
        let label: String
        let key: String
        var values: [Int64]
        var total: Int64 { values.reduce(0, +) }
    }

    private func bins(_ series: [String]) -> [Bin] {
        let cal = Calendar.current
        let hourly = report.isHourly
        let first = appState.selectedRangePreset == .all && !singleDay ? report.buckets.first?.startDate ?? report.startDate : report.startDate
        var date = cal.dateInterval(of: hourly ? .hour : .day, for: first)?.start ?? first
        let span = cal.dateComponents([.day], from: date, to: report.endDate).day ?? 0
        let step = hourly ? 1 : max(1, Int(ceil(Double(span) / 90)))
        var data = [Bin]()
        let byKey = Dictionary(grouping: report.stackedByModel, by: \.bucketId)
        var seen = Set<String>()
        while date < report.endDate && data.count < 120 {
            let start = date
            let dayKey = PulseDateHelpers.localDayString(from: date)
            let key = hourly ? dayKey + String(format: " %02d:00", cal.component(.hour, from: date)) : dayKey
            let label = hourly ? String(key.suffix(5)) : String(key.suffix(5)).replacingOccurrences(of: "-", with: "/")
            var values = Array(repeating: Int64.zero, count: series.count)
            for _ in 0..<step where date < report.endDate {
                let lookup = hourly ? key : PulseDateHelpers.localDayString(from: date)
                if seen.insert(lookup).inserted {
                    for seg in byKey[lookup] ?? [] {
                        if let i = series.firstIndex(of: seg.seriesKey) { values[i] += seg.tokens }
                    }
                }
                date = cal.date(byAdding: hourly ? .hour : .day, value: 1, to: date) ?? report.endDate
            }
            data.append(Bin(start: start, end: min(report.endDate, date), label: label, key: key, values: values))
        }
        return data
    }

    private func color(_ i: Int) -> Color { PulseTheme.chartPalette[i % PulseTheme.chartPalette.count] }
    private func open(_ bin: Bin) {
        guard bin.total > 0 else { return }
        if singleDay {
            appState.customStartDate = bin.start
            appState.customEndDate = bin.start
            appState.selectedRangePreset = .custom
        }
        let last = bin.end.addingTimeInterval(-1)
        if !report.isHourly && !Calendar.current.isDate(last, inSameDayAs: bin.start) {
            appState.customStartDate = bin.start
            appState.customEndDate = last
            appState.selectedRangePreset = .custom
            appState.selectedBucketId = nil
        } else {
            appState.selectedBucketId = bin.key
        }
        ui.openSessions()
        Task { await appState.reloadReports(refreshData: false) }
    }

    var body: some View {
        let series = Array(Set(report.stackedByModel.map(\.seriesKey))).sorted {
            if $0 == "其他" { return false }
            if $1 == "其他" { return true }
            return $0 < $1
        }
        let data = bins(series)
        let maxY = Double(data.map(\.total).max() ?? 0)
        let hoverBin = hover.flatMap { data.indices.contains($0) ? data[$0] : nil }
        VStack(alignment: .leading, spacing: 8) {
            if data.isEmpty || maxY <= 0 {
                ContentUnavailableView("该时段暂无记录", systemImage: "chart.bar")
                    .frame(height: compact ? 160 : 198)
            } else {
                plot(data, high: maxY)
                    .frame(height: compact ? 177 : 198)
                if !compact && !singleDay {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 12) {
                            ForEach(series.indices, id: \.self) { idx in
                                HStack(spacing: 4) {
                                    Circle().fill(color(idx)).frame(width: 7, height: 7)
                                    Text(series[idx]).font(.caption.monospaced())
                                    if let bin = hoverBin {
                                        Text(PulseDateHelpers.formatCompactTokens(bin.values[idx])).font(.caption.monospacedDigit())
                                    }
                                }
                            }
                        }
                    }
                }
                HStack(spacing: 6) {
                    if let bin = hoverBin {
                        Text(bin.key).monospacedDigit()
                        if !report.isHourly && !Calendar.current.isDate(bin.start, inSameDayAs: bin.end.addingTimeInterval(-1)) {
                            Text("– " + PulseDateHelpers.localDayString(from: bin.end.addingTimeInterval(-1)))
                        }
                        Spacer()
                        Text(PulseDateHelpers.formatCompactTokens(bin.total, unitStyle: appState.preferences.tokenUnitStyle) + " Token").bold()
                    } else {
                        Text(report.isHourly ? "按小时" : "按日期")
                        Spacer()
                        Text("悬停看用量 · 点击柱形查看会话")
                    }
                }.font(.caption).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.75)
            }
        }
    }

    private func plot(_ data: [Bin], high: Double) -> some View {
        PulseBars(labels: data.map(\.label), values: data.map(\.values),
                  palette: PulseTheme.chartPalette, unit: appState.preferences.tokenUnitStyle,
                  detailKeys: data.map(\.key), onHighlight: { hover = $0 },
                  onPick: { i in if data.indices.contains(i) { open(data[i]) } })
        .onDisappear { hover = nil }
    }
}

private struct PulseBars: NSViewRepresentable {
    let labels: [String]
    let values: [[Int64]]
    let palette: [Color]
    let unit: TokenUnitStyle
    var detailKeys: [String] = []
    var onHighlight: ((Int?) -> Void)?
    var onPick: ((Int) -> Void)?
    func makeNSView(context: Context) -> PulseBarPlot { PulseBarPlot() }
    func updateNSView(_ view: PulseBarPlot, context: Context) {
        view.configure(self)
    }
    static func dismantleNSView(_ view: PulseBarPlot, coordinator: ()) {
        view.onHighlight = nil
        view.onPick = nil
    }
}

/// Bounded backing store, hit testing by bin index. No per-sample hosting view.
private final class PulseBarPlot: NSView {
    private var names = [String]()
    private var keys = [String]()
    private var values = [[Int64]]()
    private var colors = [NSColor]()
    private var unit: TokenUnitStyle = .english
    var onHighlight: ((Int?) -> Void)?
    var onPick: ((Int) -> Void)?
    private var index: Int?
    private var tracking: NSTrackingArea?
    private var inset: CGFloat { 51 }
    private var span: CGFloat { max(1, bounds.width - inset) }
    private var pitch: CGFloat { span / CGFloat(max(1, values.count)) }
    override var acceptsFirstResponder: Bool { true }
    override var isFlipped: Bool { true }
    func configure(_ data: PulseBars) {
        onHighlight = data.onHighlight
        onPick = data.onPick
        if names != data.labels || keys != data.detailKeys || values != data.values || unit != data.unit || colors.isEmpty {
            if keys != data.detailKeys || names != data.labels { index = nil }
            names = data.labels
            keys = data.detailKeys
            values = data.values
            unit = data.unit
            colors = data.palette.map { NSColor($0) }
            needsDisplay = true
            setAccessibilityElement(true)
            setAccessibilityRole(.group)
            setAccessibilityLabel("Token 趋势，方向键选择时段" + (onPick == nil ? "" : "，回车打开会话"))
        }
    }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let track = NSTrackingArea(rect: .zero, options: [.mouseMoved,.mouseEnteredAndExited,.activeInKeyWindow,.inVisibleRect], owner: self)
        addTrackingArea(track)
        tracking = track
    }
    private func at(_ event: NSEvent) -> Int? {
        let p = convert(event.locationInWindow, from: nil)
        let idx = Int((p.x-inset)/pitch)
        return p.x >= inset && values.indices.contains(idx) ? idx : nil
    }
    private func detail(_ i: Int) -> String {
        let label = keys.indices.contains(i) ? keys[i] : names[i]
        return label + "   " + PulseDateHelpers.formatCompactTokens(values[i].reduce(0,+), unitStyle: unit) + " Token"
    }
    private func highlight(_ idx: Int?) {
        guard idx != index else { return }
        index = idx
        needsDisplay = true
        setAccessibilityValue(idx.map { detail($0) })
        onHighlight?(idx)
    }
    override func mouseMoved(with event: NSEvent) { highlight(at(event)) }
    override func mouseExited(with event: NSEvent) { highlight(nil) }
    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        if let i = at(event) { highlight(i); onPick?(i) }
    }
    override func keyDown(with event: NSEvent) {
        guard !values.isEmpty else { return }
        switch event.keyCode {
        case 123: highlight(max(0, (index ?? values.count) - 1))
        case 124: highlight(min(values.count-1,(index ?? -1)+1))
        case 36,49: if let index { onPick?(index) }
        case 53: highlight(nil)
        default: super.keyDown(with: event)
        }
    }
    override func draw(_ dirtyRect: NSRect) {
        guard !values.isEmpty, values.count == names.count, !colors.isEmpty, bounds.width > 80 else { return }
        let attrs: [NSAttributedString.Key:Any] = [.font:NSFont.monospacedDigitSystemFont(ofSize:10, weight:.medium),.foregroundColor:NSColor.secondaryLabelColor]
        let high = Double(values.map { $0.reduce(0,+) }.max() ?? 0)
        let scale = pow(10.0, floor(log10(max(1, high / 3))))
        let tick = max(1, ceil(high / (3 * scale)) * scale)
        let h = max(1,bounds.height - 30)
        for row in 0...3 {
            let y = 8 + h * CGFloat(3 - row)/3
            let n = Int64(min(tick*Double(row),9e18))
            let label = PulseDateHelpers.formatCompactTokens(n, unitStyle:unit == .chinese ? .chinese : .english).replacingOccurrences(of:".00",with:"") as NSString
            label.draw(at: NSPoint(x:max(0,inset-6-label.size(withAttributes:attrs).width),y:y-6),withAttributes:attrs)
            let line = NSBezierPath()
            line.move(to:NSPoint(x:inset,y:y))
            line.line(to:NSPoint(x:bounds.width,y:y))
            line.lineWidth = 0.6
            line.setLineDash([3,3],count:2,phase:0)
            NSColor.secondaryLabelColor.withAlphaComponent(0.3).setStroke()
            line.stroke()
        }
        let bw = min(42, max(1,pitch*0.73))
        for (i, bins) in values.enumerated() {
            let x = inset + pitch * (CGFloat(i)+0.5) - bw/2
            let total = bins.reduce(0,+)
            guard total > 0 else { continue }
            let barHeight = max(1,h * CGFloat(Double(total)/(3*tick)))
            let box = NSRect(x:x,y:8+h-barHeight,width:bw,height:barHeight)
            NSGraphicsContext.saveGraphicsState()
            let radius = min(3, bw * 0.22, barHeight/2)
            NSBezierPath(roundedRect: NSRect(x:x,y:box.minY,width:bw,height:barHeight+radius),xRadius:radius,yRadius:radius).addClip()
            var y = h+8
            for (j,value) in bins.enumerated() where value > 0 {
                let height = barHeight * CGFloat(Double(value)/Double(total))
                colors[j % colors.count].withAlphaComponent(index == nil || index == i ? 0.97 : 0.44).setFill()
                NSRect(x:x,y:y-height,width:bw,height:height).fill()
                y -= height
            }
            NSGraphicsContext.restoreGraphicsState()
        }
        let count = min(names.count,max(2,Int(span/54)))
        for j in 0..<count {
            let i = Int((Double(j)/Double(max(1,count-1))*Double(names.count-1)).rounded())
            let label = names[i] as NSString
            let w = label.size(withAttributes:attrs).width
            let x = max(inset, min(bounds.width-w,inset+pitch*(CGFloat(i)+0.5)-w/2))
            label.draw(at:NSPoint(x:x,y:h+13),withAttributes:attrs)
        }
        if let index, onHighlight == nil, values.indices.contains(index) {
            let title = detail(index) as NSString
            let width = title.size(withAttributes:attrs).width + 16
            let left = min(bounds.width-width,max(0,inset+pitch*(CGFloat(index)+0.5)-width/2))
            NSColor.controlBackgroundColor.withAlphaComponent(0.96).setFill()
            NSBezierPath(roundedRect:NSRect(x:left,y:1,width:width,height:24),xRadius:6,yRadius:6).fill()
            title.draw(at:NSPoint(x:left+8,y:7),withAttributes:attrs)
        }
    }
}

struct PulseCalendarGrid: View {
    let cells: [DailyHeatmapCell]
    @Binding var selectedDay: DailyHeatmapCell?
    let unitStyle: TokenUnitStyle
    let weeks: Int
    let pickedDate: (Date) -> Void
    @Environment(\.colorScheme) var scheme

    static func streak(_ cells: [DailyHeatmapCell]) -> (current: Int, longest: Int) {
        var run = 0, best = 0
        let cal = Calendar.current
        var last: Date?
        for cell in cells where cell.totalTokens > 0 {
            run = last.flatMap { cal.dateComponents([.day], from: $0, to: cell.date).day } == 1 ? run + 1 : 1
            last = cell.date
            best = max(best, run)
        }
        if let last, !cal.isDateInToday(last) && !cal.isDateInYesterday(last) { run = 0 }
        return (run, best)
    }

    var body: some View {
        let selected = selectedDay?.day
        CalendarSurface(cells: cells, weeks: weeks, selected: selected, dark: scheme == .dark, unit: unitStyle) { cell in
            selectedDay = cell
            pickedDate(cell.date)
        }
        .frame(maxWidth: .infinity).frame(height: weeks == 15 ? 164 : 139)
        .accessibilityLabel("近 \(weeks) 周用量，左右键选周，上下键选日，回车查看")
    }
}

/// Single AppKit drawing surface for the entire grid. Reuse a single tracking
/// area, including while the pointer moves over 371 days of history.
private struct CalendarSurface: NSViewRepresentable {
    let cells: [DailyHeatmapCell]
    let weeks: Int
    let selected: String?
    let dark: Bool
    let unit: TokenUnitStyle
    let choose: (DailyHeatmapCell) -> Void
    func makeNSView(context: Context) -> CalendarDaysView { CalendarDaysView() }
    func updateNSView(_ view: CalendarDaysView, context: Context) {
        view.onChoose = choose
        view.configure(cells, weeks: weeks, selected: selected, dark: dark, unit: unit)
    }
    static func dismantleNSView(_ view: CalendarDaysView, coordinator: ()) { view.onChoose = nil }
}

private final class CalendarDaysView: NSView {
    var onChoose: ((DailyHeatmapCell) -> Void)?
    private var days: [DailyHeatmapCell] = []
    private var source: [DailyHeatmapCell] = []
    private var weeks = 0
    private var dayStart = Date.distantPast
    private var unit = TokenUnitStyle.english
    private var colors: [NSColor] = []
    private var dark = false
    private var selection: Int?
    private var hover: Int?
    private var tracking: NSTrackingArea?
    private var monthLabels: [(Int, String)] = []
    private let left: CGFloat = 19
    private let top: CGFloat = 17
    private let gap: CGFloat = 3
    private var h: CGFloat { (bounds.height - top - 18 + gap) / 7 }
    private var w: CGFloat { (bounds.width - left + gap) / CGFloat(max(1, weeks)) }
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    func configure(_ cells: [DailyHeatmapCell], weeks: Int, selected: String?, dark: Bool, unit: TokenUnitStyle) {
        let cal = Calendar.current
        let today = cal.startOfDay(for: Date())
        if colors.isEmpty || self.dark != dark {
            self.dark = dark
            colors = (0..<5).map { NSColor(PulseTheme.emeraldHeatmap(level: $0, scheme: dark ? .dark : .light)) }
            needsDisplay = true
        }
        if self.weeks != weeks || today != dayStart || source != cells {
            self.weeks = weeks
            dayStart = today
            source = cells
            let n = 7 * (weeks - 1) + (cal.component(.weekday, from: today) + 5) % 7
            let lookup = Dictionary(cells.map { ($0.day, $0) }, uniquingKeysWith: { a, _ in a })
            monthLabels.removeAll(keepingCapacity: true)
            days = (0...n).map { i in
                let d = cal.date(byAdding: .day, value: i - n, to: today) ?? today
                let key = PulseDateHelpers.localDayString(from: d)
                if i % 7 == 0 && cal.component(.day, from: d) <= 7 && i / 7 < weeks-1 {
                    monthLabels.append((i/7, "\(cal.component(.month, from: d))月"))
                }
                return lookup[key] ?? DailyHeatmapCell(day: key, date: d, totalTokens: 0)
            }
            hover = nil
            needsDisplay = true
        }
        let newSelection = selected.flatMap { key in days.firstIndex { $0.day == key } }
        if selection != newSelection || self.unit != unit {
            selection = newSelection
            self.unit = unit
            needsDisplay = true
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let track = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(track)
        tracking = track
    }

    private func index(_ event: NSEvent) -> Int? {
        let p = convert(event.locationInWindow, from: nil)
        guard p.x >= left, p.y >= top, p.x < bounds.maxX, p.y < top + h * 7, w > 0, h > 0 else { return nil }
        let idx = 7 * Int((p.x - left) / w) + Int((p.y - top) / h)
        return days.indices.contains(idx) ? idx : nil
    }

    private func highlight(_ index: Int?) {
        guard index != hover else { return }
        hover = index
        needsDisplay = true
        setAccessibilityValue(index.map { describe(days[$0]) })
    }
    private func describe(_ cell: DailyHeatmapCell) -> String {
        "\(cell.day)   \(PulseDateHelpers.formatCompactTokens(cell.totalTokens, unitStyle: unit)) Token"
    }
    override func mouseMoved(with event: NSEvent) { highlight(index(event)) }
    override func mouseExited(with event: NSEvent) { highlight(nil) }
    override func mouseDown(with event: NSEvent) {
        guard let i = index(event) else { return }
        window?.makeFirstResponder(self)
        onChoose?(days[i])
    }
    override func keyDown(with event: NSEvent) {
        guard !days.isEmpty else { return }
        let pos = hover ?? selection ?? days.count - 1
        switch event.keyCode {
        case 123,124,125,126:
            let delta = [123: -7,124: 7,125: 1,126: -1][Int(event.keyCode)] ?? 0
            highlight(min(days.count-1, max(0, pos + delta)))
        case 36,49: onChoose?(days[pos])
        case 53: highlight(nil)
        default: super.keyDown(with: event)
        }
    }
    override func draw(_ dirtyRect: NSRect) {
        guard w > gap, h > gap, colors.count == 5 else { return }
        let attrs: [NSAttributedString.Key:Any] = [.font: NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .medium),
                                                  .foregroundColor: NSColor.secondaryLabelColor]
        for (i, text) in monthLabels {
            (text as NSString).draw(at: NSPoint(x: min(bounds.width - 24, left + w * CGFloat(i)), y: 0), withAttributes: attrs)
        }
        for (i, text) in ["一","二","三","四","五","六","日"].enumerated() {
            (text as NSString).draw(at: NSPoint(x: 1, y: top + h * CGFloat(i) + (h-gap-12)/2), withAttributes: attrs)
        }
        for (i, day) in days.enumerated() {
            let box = NSRect(x: left + CGFloat(i/7)*w, y: top + CGFloat(i%7)*h, width: w-gap, height: h-gap)
            let rect = NSBezierPath(roundedRect: box, xRadius: 2.8, yRadius: 2.8)
            colors[min(4,max(0,day.level))].setFill()
            rect.fill()
            if selection == i || hover == i {
                (hover == i ? NSColor.controlAccentColor : NSColor.labelColor).setStroke()
                rect.lineWidth = 1.35
                rect.stroke()
            }
        }
        if let hover, days.indices.contains(hover) {
            (describe(days[hover]) as NSString).draw(at: NSPoint(x: left, y: bounds.height - 13), withAttributes: attrs)
        }
        let x = bounds.width - 90
        ("少" as NSString).draw(at: NSPoint(x: x, y: bounds.height - 13), withAttributes: attrs)
        for i in 0..<5 {
            colors[i].setFill()
            NSBezierPath(roundedRect: NSRect(x:x+15+CGFloat(i)*12,y:bounds.height-11,width:9,height:9), xRadius:2,yRadius:2).fill()
        }
        ("多" as NSString).draw(at: NSPoint(x: x+77, y: bounds.height - 13), withAttributes: attrs)
    }
}
