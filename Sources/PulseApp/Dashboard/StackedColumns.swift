import AppKit
import PulseCore
import SwiftUI

struct ChartSeries: Equatable, Identifiable {
    let id: String
    let name: String
    /// Place in the palette. Nil draws in neutral grey.
    let slot: Int?
    var color: Color { PulseTheme.seriesColor(slot) }
}

struct ChartColumn: Equatable {
    let label: String
    let title: String
    let values: [Int64]
    /// False when nothing was recorded, which is not the same as zero usage.
    var recorded = true
    var note = ""
    var total: Int64 { values.reduce(0, +) }
}

/// Stacked columns with a tooltip, keyboard selection, and drag to select a stretch.
struct StackedColumns: View {
    let series: [ChartSeries]
    let columns: [ChartColumn]
    /// Columns that may carry an axis label, from coarse to fine. The finest set that fits is used.
    var ticks: [[Int]] = []
    let unit: TokenUnitStyle
    var isolated: String?
    var pinned: Int?
    var pickHint = L("查看")
    var onPick: ((Int) -> Void)?
    var onSelect: ((Range<Int>) -> Void)?
    var onPan: ((Int) -> Void)?
    // Spelled out because the @State macro needs a plugin that the Command Line Tools do not include.
    private let _hover = State<Int?>(initialValue: nil)
    private var hover: Int? {
        get { _hover.wrappedValue }
        nonmutating set { _hover.wrappedValue = newValue }
    }

    var body: some View {
        PlotSurface(chart: self) { hover = $0 }
            .overlay(alignment: .topLeading) {
                GeometryReader { geo in
                    if let hover, columns.indices.contains(hover) {
                        tooltip(columns[hover])
                            .offset(x: tooltipX(hover, width: geo.size.width))
                    }
                }
                .allowsHitTesting(false)
            }
    }

    private static let tooltipWidth: CGFloat = 236

    private func tooltipX(_ index: Int, width: CGFloat) -> CGFloat {
        let pitch = (width - PlotView.inset) / CGFloat(max(1, columns.count))
        let middle = PlotView.inset + pitch * (CGFloat(index) + 0.5)
        let gap = pitch / 2 + 8
        return middle + gap + Self.tooltipWidth <= width ? middle + gap : max(0, middle - gap - Self.tooltipWidth)
    }

    private func tooltip(_ column: ChartColumn) -> some View {
        let rows = column.values.indices.filter { column.values[$0] > 0 }.sorted { column.values[$0] > column.values[$1] }
        return VStack(alignment: .leading, spacing: 4) {
            Text(column.title).foregroundStyle(.secondary)
            if column.recorded {
                Text(L("\(PulseDateHelpers.formatCompactTokens(column.total, unitStyle: unit)) Token")).font(.callout.weight(.semibold))
                if !column.note.isEmpty { Text(column.note).foregroundStyle(.secondary) }
                if series.count > 1 {
                    ForEach(rows.prefix(7), id: \.self) { i in
                        HStack(spacing: 6) {
                            Capsule().fill(series[i].color).frame(width: 3, height: 11)
                            Text(series[i].name).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                            Spacer(minLength: 6)
                            Text(PulseDateHelpers.formatCompactTokens(column.values[i], unitStyle: unit))
                        }
                    }
                }
            } else {
                Text(L("无记录")).font(.callout.weight(.semibold))
            }
        }
        .font(.caption)
        .monospacedDigit()
        .chartTooltip(width: Self.tooltipWidth)
    }
}

extension View {
    func chartTooltip(width: CGFloat) -> some View {
        padding(10)
            .frame(width: width, alignment: .leading)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 9))
            .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(.separator, lineWidth: 0.5))
            .shadow(color: .black.opacity(0.12), radius: 8, y: 3)
            .fixedSize(horizontal: false, vertical: true)
    }
}

private struct PlotSurface: NSViewRepresentable {
    let chart: StackedColumns
    let onHover: (Int?) -> Void
    func makeNSView(context: Context) -> PlotView { PlotView() }
    func updateNSView(_ view: PlotView, context: Context) { view.configure(chart, onHover: onHover) }
    static func dismantleNSView(_ view: PlotView, coordinator: ()) { view.release() }
}

/// One drawing surface for all columns, so a long range costs no more views than a short one.
final class PlotView: NSView {
    static let inset: CGFloat = 46
    private static let axisHeight: CGFloat = 22
    private static let top: CGFloat = 8

    private var chart: StackedColumns?
    private var onHover: ((Int?) -> Void)?
    private var index: Int?
    private var drag: (from: Int, to: Int)?
    private var panRest: CGFloat = 0

    private var count: Int { chart?.columns.count ?? 0 }
    private var pitch: CGFloat { max(1, bounds.width - Self.inset) / CGFloat(max(1, count)) }
    override var acceptsFirstResponder: Bool { onHover != nil }
    override var isFlipped: Bool { true }

    func configure(_ next: StackedColumns, onHover: @escaping (Int?) -> Void) {
        self.onHover = onHover
        let old = chart
        chart = next
        if old?.columns != next.columns || old?.series != next.series || old?.isolated != next.isolated
            || old?.pinned != next.pinned || old?.unit != next.unit {
            if old?.columns.count != next.columns.count || old?.columns.first != next.columns.first { setIndex(nil) }
            needsDisplay = true
        }
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(next.onPick == nil ? L("Token 柱形图，左右方向键选择时段") : L("Token 柱形图，左右方向键选择时段，回车\(next.pickHint)"))
    }

    func release() {
        chart = nil
        onHover = nil
    }

    // MARK: Input

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    private func column(at event: NSEvent, clamped: Bool = false) -> Int? {
        let x = convert(event.locationInWindow, from: nil).x - Self.inset
        guard count > 0, clamped || (x >= 0 && x < bounds.width - Self.inset) else { return nil }
        return min(count - 1, max(0, Int(x / pitch)))
    }

    private func setIndex(_ next: Int?) {
        guard next != index else { return }
        index = next
        needsDisplay = true
        if let next, let column = chart?.columns[next], let unit = chart?.unit {
            setAccessibilityValue(column.title + ", " + (column.recorded ? L("\(PulseDateHelpers.formatCompactTokens(column.total, unitStyle: unit)) Token") : L("无记录")))
        }
        // Not during a SwiftUI update, which can also land here.
        DispatchQueue.main.async { [weak self] in self?.onHover?(self?.drag == nil ? next : nil) }
    }

    override func mouseMoved(with event: NSEvent) { setIndex(column(at: event)) }
    override func mouseExited(with event: NSEvent) { if drag == nil { setIndex(nil) } }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        guard let i = column(at: event) else { return }
        drag = (i, i)
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard chart?.onSelect != nil, let from = drag?.from, let to = column(at: event, clamped: true) else { return }
        drag = (from, to)
        if from != to { onHover?(nil) }
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        guard let (from, to) = drag else { return }
        drag = nil
        needsDisplay = true
        if from == to {
            setIndex(from)
            chart?.onPick?(from)
        } else {
            chart?.onSelect?(min(from, to)..<max(from, to) + 1)
        }
    }

    override func scrollWheel(with event: NSEvent) {
        guard let onPan = chart?.onPan, abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) else { return super.scrollWheel(with: event) }
        panRest -= event.scrollingDeltaX / pitch
        let whole = panRest.rounded(.towardZero)
        guard whole != 0 else { return }
        panRest -= whole
        onPan(Int(whole))
    }

    override func keyDown(with event: NSEvent) {
        guard count > 0 else { return }
        switch event.keyCode {
        case 123: setIndex(max(0, (index ?? count) - 1))
        case 124: setIndex(min(count - 1, (index ?? -1) + 1))
        case 36, 49: if let index { chart?.onPick?(index) }
        case 53 where index != nil: setIndex(nil)
        default: super.keyDown(with: event)
        }
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let chart, count > 0, bounds.width > Self.inset + 30 else { return }
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .regular),
                                                    .foregroundColor: NSColor.secondaryLabelColor]
        let columns = chart.columns
        let base = bounds.height - Self.axisHeight, height = max(1, base - Self.top)
        let high = Double(columns.map(\.total).max() ?? 0)
        let step = Self.niceStep(high)
        let ceiling = max(1, step * 3)

        for row in 0...3 {
            let y = (base - height * CGFloat(row) / 3).rounded() + 0.5
            let label = Self.axisLabel(Int64(min(step * Double(row), 9e18)), unit: chart.unit) as NSString
            let size = label.size(withAttributes: attrs)
            label.draw(at: NSPoint(x: Self.inset - 8 - size.width, y: y - size.height / 2), withAttributes: attrs)
            let line = NSBezierPath()
            line.move(to: NSPoint(x: Self.inset, y: y))
            line.line(to: NSPoint(x: bounds.width, y: y))
            line.lineWidth = 0.5
            (row == 0 ? NSColor.tertiaryLabelColor : NSColor.separatorColor).setStroke()
            line.stroke()
        }

        func band(_ from: Int, _ to: Int, _ color: NSColor) {
            color.setFill()
            NSRect(x: Self.inset + pitch * CGFloat(from), y: Self.top, width: pitch * CGFloat(to - from + 1), height: height).fill()
        }
        if let drag, drag.from != drag.to {
            band(min(drag.from, drag.to), max(drag.from, drag.to), .controlAccentColor.withAlphaComponent(0.16))
        } else {
            if let pinned = chart.pinned, columns.indices.contains(pinned) { band(pinned, pinned, .controlAccentColor.withAlphaComponent(0.16)) }
            if let index, columns.indices.contains(index) { band(index, index, .labelColor.withAlphaComponent(0.07)) }
        }

        let width = min(34, max(1, pitch * (pitch > 5 ? 0.74 : 0.86)))
        let colors = chart.series.map { series in
            NSColor(series.color).withAlphaComponent(chart.isolated == nil || chart.isolated == series.id ? 1 : 0.18)
        }
        for (i, column) in columns.enumerated() where column.total > 0 {
            let x = Self.inset + pitch * (CGFloat(i) + 0.5) - width / 2
            let full = max(1.5, height * CGFloat(Double(column.total) / ceiling))
            let radius = min(3, width * 0.25, full / 2)
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(roundedRect: NSRect(x: x, y: base - full, width: width, height: full + radius), xRadius: radius, yRadius: radius).addClip()
            NSBezierPath(rect: NSRect(x: x, y: base - full, width: width, height: full)).addClip()
            var y = base
            for (j, value) in column.values.enumerated() where value > 0 && j < colors.count {
                let part = full * CGFloat(Double(value) / Double(column.total))
                let gap: CGFloat = width >= 5 && part > 4 && y < base ? 1 : 0
                colors[j].setFill()
                NSRect(x: x, y: y - part, width: width, height: part - gap).fill()
                y -= part
            }
            NSGraphicsContext.restoreGraphicsState()
        }

        for i in tickIndexes(attrs) {
            let label = columns[i].label as NSString
            let w = label.size(withAttributes: attrs).width
            let x = min(bounds.width - w, max(Self.inset, Self.inset + pitch * (CGFloat(i) + 0.5) - w / 2))
            label.draw(at: NSPoint(x: x, y: base + 6), withAttributes: attrs)
        }
    }

    private func tickIndexes(_ attrs: [NSAttributedString.Key: Any]) -> [Int] {
        guard let chart else { return [] }
        func width(_ i: Int) -> CGFloat { (chart.columns[i].label as NSString).size(withAttributes: attrs).width }
        for level in (chart.ticks + [Array(0..<count)]).reversed() {
            let level = level.filter { $0 < count }
            guard level.count >= 2 || count == 1 else { continue }
            if zip(level, level.dropFirst()).allSatisfy({ CGFloat($1 - $0) * pitch >= (width($0) + width($1)) / 2 + 10 }) { return level }
        }
        let room = max(2, Int((bounds.width - Self.inset) / 64))
        return Array(Set((0..<min(count, room)).map { Int((Double($0) / Double(max(1, min(count, room) - 1)) * Double(count - 1)).rounded()) })).sorted()
    }

    private static func niceStep(_ high: Double) -> Double {
        let raw = max(1, high / 3), power = pow(10, floor(log10(raw)))
        return ([1, 1.5, 2, 2.5, 3, 4, 5, 6, 8, 10].first { $0 * power >= raw } ?? 10) * power
    }

    /// "1.50B" reads as "1.5B" and "500.0M" as "500M".
    static func axisLabel(_ value: Int64, unit: TokenUnitStyle) -> String {
        let text = PulseDateHelpers.formatCompactTokens(value, unitStyle: unit == .chinese ? .chinese : .english)
        guard let dot = text.firstIndex(of: ".") else { return text }
        let end = text[dot...].firstIndex { !$0.isNumber && $0 != "." } ?? text.endIndex
        var number = String(text[..<end])
        while number.hasSuffix("0") { number.removeLast() }
        if number.hasSuffix(".") { number.removeLast() }
        return number + text[end...]
    }
}
