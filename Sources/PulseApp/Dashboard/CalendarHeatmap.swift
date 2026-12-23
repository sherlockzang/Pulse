import AppKit
import PulseCore
import SwiftUI

/// Daily usage as a calendar, one column per week, Monday first.
struct PulseCalendarGrid: View {
    let cells: [DailyHeatmapCell]
    @Binding var selectedDay: DailyHeatmapCell?
    let unitStyle: TokenUnitStyle
    let weeks: Int
    let anchor: Date
    /// Days outside this range are context: drawn faintly and left out of every total.
    var range: DateInterval?
    var open: ((Date) -> Void)?
    let pickedDate: (Date) -> Void
    // Spelled out because the @State macro needs a plugin that the Command Line Tools do not include.
    private let _hover = State<(cell: DailyHeatmapCell, frame: CGRect)?>(initialValue: nil)
    private var hover: (cell: DailyHeatmapCell, frame: CGRect)? {
        get { _hover.wrappedValue }
        nonmutating set { _hover.wrappedValue = newValue }
    }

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
        VStack(alignment: .leading, spacing: 6) {
            CalendarSurface(cells: cells, weeks: weeks, anchor: anchor, selected: selectedDay?.day, range: range,
                            choose: { selectedDay = $0; pickedDate($0.date) }, open: open.map { action in { action($0.date) } },
                            hover: { hover = $0 })
                .frame(maxWidth: .infinity)
                .frame(height: 142)
                .overlay(alignment: .topLeading) {
                    GeometryReader { geo in
                        if let hover { tooltip(hover.cell).offset(position(hover.frame, in: geo.size)) }
                    }
                    .allowsHitTesting(false)
                }
                .accessibilityLabel(L("近 \(weeks) 周每日用量，左右键选周，上下键选日，回车查看"))
            legend
        }
        .zIndex(hover == nil ? 0 : 1)
    }

    private var legend: some View {
        let scale = HeatScale(cells.map(\.totalTokens))
        func amount(_ value: Int64) -> String { PulseDateHelpers.formatCompactTokens(value, unitStyle: unitStyle) }
        let labels = scale.steps.count == 3
            ? [L("无记录"), L("少于 \(amount(scale.steps[0]))"), "\(amount(scale.steps[0])) – \(amount(scale.steps[1]))",
               "\(amount(scale.steps[1])) – \(amount(scale.steps[2]))", L("\(amount(scale.steps[2])) 以上")] : []
        return HStack(spacing: 4) {
            Spacer()
            Text(L("少"))
            ForEach(0..<5, id: \.self) { level in
                RoundedRectangle(cornerRadius: 2).fill(PulseTheme.emeraldHeatmap(level: level)).frame(width: 10, height: 10)
                    .help(labels.indices.contains(level) ? labels[level] : "")
            }
            Text(L("多"))
        }
        .font(.caption2).foregroundStyle(.secondary)
        .help(L("每级约占有用量日子的四分之一") + (labels.isEmpty ? "" : "\n" + labels.dropFirst().joined(separator: "\n")))
    }

    private static let tooltipWidth: CGFloat = 196
    private func position(_ frame: CGRect, in size: CGSize) -> CGSize {
        let right = frame.maxX + 8
        let x = right + Self.tooltipWidth <= size.width ? right : max(0, frame.minX - 8 - Self.tooltipWidth)
        return CGSize(width: x, height: min(frame.minY, size.height * 0.45))
    }

    private func tooltip(_ cell: DailyHeatmapCell) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(TrendColumns.title(DateInterval(start: cell.date, duration: 86_400), scale: .day)).foregroundStyle(.secondary)
            if cell.eventCount == 0 {
                Text(L("无记录")).font(.callout.weight(.semibold))
            } else {
                Text(L("\(PulseDateHelpers.formatCompactTokens(cell.totalTokens, unitStyle: unitStyle)) Token")).font(.callout.weight(.semibold))
                ForEach(cell.providerTotals.sorted { $0.value > $1.value }, id: \.key) { provider, tokens in
                    HStack(spacing: 6) {
                        Capsule().fill(PulseTheme.providerColor(provider)).frame(width: 3, height: 11)
                        Text(provider.displayName).foregroundStyle(.secondary).lineLimit(1)
                        Spacer(minLength: 6)
                        Text(PulseDateHelpers.formatCompactTokens(tokens, unitStyle: unitStyle))
                    }
                }
                Text(L("\(cell.eventCount.formatted()) 次调用")).foregroundStyle(.secondary)
            }
            if let range, cell.date < Calendar.current.startOfDay(for: range.start) || cell.date >= range.end {
                Text(L("在当前时段以外，未计入统计")).foregroundStyle(.secondary)
            }
        }
        .font(.caption)
        .monospacedDigit()
        .chartTooltip(width: Self.tooltipWidth)
    }
}

/// One AppKit surface for the whole grid, with one tracking area for a full year of days.
private struct CalendarSurface: NSViewRepresentable {
    let cells: [DailyHeatmapCell]
    let weeks: Int
    let anchor: Date
    let selected: String?
    let range: DateInterval?
    let choose: (DailyHeatmapCell) -> Void
    let open: ((DailyHeatmapCell) -> Void)?
    let hover: ((DailyHeatmapCell, CGRect)?) -> Void
    func makeNSView(context: Context) -> CalendarDaysView { CalendarDaysView() }
    func updateNSView(_ view: CalendarDaysView, context: Context) {
        view.onChoose = choose
        view.onOpen = open
        view.onHover = hover
        view.configure(cells, weeks: weeks, anchor: anchor, selected: selected, range: range)
    }
    static func dismantleNSView(_ view: CalendarDaysView, coordinator: ()) {
        view.onChoose = nil
        view.onOpen = nil
        view.onHover = nil
    }
}

private final class CalendarDaysView: NSView {
    var onChoose: ((DailyHeatmapCell) -> Void)?
    var onOpen: ((DailyHeatmapCell) -> Void)?
    var onHover: (((DailyHeatmapCell, CGRect)?) -> Void)?
    private var days: [DailyHeatmapCell] = []
    private var source: [DailyHeatmapCell] = []
    private var weeks = 0
    private var dayStart = Date.distantPast
    private var range: DateInterval?
    private var selection: Int?
    private var hover: Int?
    private var monthLabels: [(Int, String)] = []
    private static let colors = (0..<5).map { NSColor(PulseTheme.emeraldHeatmap(level: $0)) }
    private let left: CGFloat = 19
    private let top: CGFloat = 17
    private let gap: CGFloat = 3
    private var h: CGFloat { (bounds.height - top + gap) / 7 }
    private var w: CGFloat { (bounds.width - left + gap) / CGFloat(max(1, weeks)) }
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    func configure(_ cells: [DailyHeatmapCell], weeks: Int, anchor: Date, selected: String?, range: DateInterval?) {
        let cal = Calendar.current
        let today = cal.startOfDay(for: anchor)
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
                if i % 7 == 0 && cal.component(.day, from: d) <= 7 && i / 7 < weeks - 1 {
                    let month = cal.component(.month, from: d)
                    monthLabels.append((i / 7, month == 1 ? "\(cal.component(.year, from: d))" : Localization.month(month)))
                }
                return lookup[key] ?? DailyHeatmapCell(day: key, date: d, totalTokens: 0)
            }
            highlight(nil)
            needsDisplay = true
        }
        let newSelection = selected.flatMap { key in days.firstIndex { $0.day == key } }
        if selection != newSelection || self.range != range {
            selection = newSelection
            self.range = range
            needsDisplay = true
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    private func box(_ i: Int) -> NSRect {
        NSRect(x: left + CGFloat(i / 7) * w, y: top + CGFloat(i % 7) * h, width: w - gap, height: h - gap)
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
        setAccessibilityValue(index.map { days[$0] }.map {
            $0.eventCount == 0 ? L("\($0.day)，无记录") : L("\($0.day)，\(PulseDateHelpers.formatCompactTokens($0.totalTokens)) Token")
        })
        let shown = index.map { (days[$0], box($0) as CGRect) }
        DispatchQueue.main.async { [weak self] in self?.onHover?(shown) }
    }

    override func mouseMoved(with event: NSEvent) { highlight(index(event)) }
    override func mouseExited(with event: NSEvent) { highlight(nil) }
    override func mouseDown(with event: NSEvent) {
        guard let i = index(event) else { return }
        window?.makeFirstResponder(self)
        if event.clickCount == 2, let onOpen { onOpen(days[i]) } else { onChoose?(days[i]) }
    }
    override func keyDown(with event: NSEvent) {
        guard !days.isEmpty else { return }
        let pos = hover ?? selection ?? days.count - 1
        switch event.keyCode {
        case 123, 124, 125, 126:
            let delta = [123: -7, 124: 7, 125: 1, 126: -1][Int(event.keyCode)] ?? 0
            highlight(min(days.count - 1, max(0, pos + delta)))
        case 36, 49: onChoose?(days[pos])
        case 53 where hover != nil: highlight(nil)
        default: super.keyDown(with: event)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard w > gap, h > gap else { return }
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .regular),
                                                    .foregroundColor: NSColor.secondaryLabelColor]
        var free: CGFloat = 0
        for (i, text) in monthLabels {
            let x = left + w * CGFloat(i), size = (text as NSString).size(withAttributes: attrs)
            guard x >= free, x + size.width <= bounds.width else { continue }
            (text as NSString).draw(at: NSPoint(x: x, y: 0), withAttributes: attrs)
            free = x + size.width + 6
        }
        for (i, text) in [L("一"), L("二"), L("三"), L("四"), L("五"), L("六"), L("日")].enumerated() where h >= 13 || i % 2 == 0 {
            (text as NSString).draw(at: NSPoint(x: 1, y: top + h * CGFloat(i) + (h - gap - 13) / 2), withAttributes: attrs)
        }
        let firstDay = range.map { Calendar.current.startOfDay(for: $0.start) }
        let radius = min(3, (min(w, h) - gap) * 0.25)
        for (i, day) in days.enumerated() {
            let shape = NSBezierPath(roundedRect: box(i), xRadius: radius, yRadius: radius)
            let outside = range.map { day.date >= $0.end || day.date < firstDay! } ?? false
            let color = Self.colors[min(4, max(0, day.level))]
            (outside && day.level > 0 ? color.withAlphaComponent(color.alphaComponent * 0.3) : color).setFill()
            shape.fill()
            if selection == i || hover == i {
                (selection == i ? NSColor.labelColor : NSColor.secondaryLabelColor).setStroke()
                shape.lineWidth = selection == i ? 1.5 : 1
                shape.stroke()
            }
        }
    }
}
