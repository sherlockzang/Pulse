import AppKit
import SwiftUI
import WidgetKit
#if canImport(PulseWidgetShared)
import PulseWidgetShared
#endif

// Self-contained palette matching PulseTheme, calibrated for macOS Liquid Glass & desktop tint modes.
enum PulseWidgetTheme {
    static let sapphire = Color.blue
    static let warmAmber = Color.orange
    static let coralRose = Color.red
    static let emerald = Color.green
    static let coolSlate = Color.secondary

    static let trackFill = Color.secondary.opacity(0.18)

    /// The same hues, in the same order, as the main window.
    private static let seriesHues: [Color] = [
        adaptive(0x257DE0, 0x338CED), adaptive(0xF47230, 0xE76624), adaptive(0x00B894, 0x00A888), adaptive(0xF2A600, 0xD28E05),
        adaptive(0xEE7FAC, 0xE24D8B), adaptive(0x008A17, 0x0AAC23), adaptive(0x6A4CE2, 0x9887EF), adaptive(0xEC4647, 0xEB6263)
    ]

    private static func adaptive(_ light: Int, _ dark: Int) -> Color {
        func color(_ hex: Int) -> NSColor {
            NSColor(srgbRed: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: 1)
        }
        let (day, night) = (color(light), color(dark))
        return Color(nsColor: NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? night : day })
    }

    static func providerColor(_ providerId: String) -> Color {
        switch providerId.lowercased() {
        case "codex": seriesHues[0]
        case "claude": seriesHues[1]
        case "antigravity": seriesHues[2]
        case "gemini": seriesHues[4]
        case "opencode": seriesHues[5]
        case "deepseek": seriesHues[6]
        default: coolSlate
        }
    }

    /// A model keeps the colour it has in the main window. Older snapshots carry no colour and use the rank.
    static func modelColor(_ model: PulseWidgetModelEntry, rank: Int) -> Color {
        seriesHues[(model.colorSlot ?? rank) % seriesHues.count]
    }

    /// Same steps as the main window: calm above 40 % left, orange to 15 %, then red.
    static func quotaStatusColor(remainingPercent: Double, isAtRisk: Bool, isStale: Bool) -> Color {
        if isStale { return coolSlate }
        if remainingPercent <= 15 || isAtRisk { return coralRose }
        return remainingPercent <= 40 ? warmAmber : .teal
    }

    static func heatmapColor(level: Int, scheme: ColorScheme) -> Color {
        switch max(0, min(4, level)) {
        case 0:
            Color.secondary.opacity(0.14)
        case 1:
            emerald.opacity(0.25)
        case 2:
            emerald.opacity(0.50)
        case 3:
            emerald.opacity(0.75)
        default:
            emerald
        }
    }
}

enum PulseWidgetFormat {
    static func tokens(_ value: Int64, unitStyle: String) -> String {
        let absVal = abs(Double(value))
        let sign = value < 0 ? "-" : ""
        if unitStyle == "full" { return value.formatted(.number.grouping(.automatic)) }
        if unitStyle == "chinese" {
            if absVal >= 100_000_000 {
                return "\(sign)\(String(format: "%.2f", absVal / 100_000_000))亿"
            } else if absVal >= 10_000 {
                let wan = absVal / 10_000
                let fmt = wan >= 100 ? "%.0f" : "%.1f"
                return "\(sign)\(String(format: fmt, wan))万"
            } else {
                return "\(value)"
            }
        }
        if absVal >= 1_000_000_000 {
            return "\(sign)\(String(format: "%.2f", absVal / 1_000_000_000))B"
        } else if absVal >= 1_000_000 {
            let m = absVal / 1_000_000
            let fmt = m >= 100 ? "%.1f" : (m >= 10 ? "%.1f" : "%.2f")
            return "\(sign)\(String(format: fmt, m))M"
        } else if absVal >= 1_000 {
            return "\(sign)\(String(format: "%.1f", absVal / 1_000))K"
        } else {
            return "\(value)"
        }
    }

    static func cost(_ usd: Double, symbol: String, rate: Double) -> String {
        let converted = usd * (rate > 0 ? rate : 1.0)
        if converted >= 1000 {
            return "\(symbol)\(withThousands(Int64(converted.rounded())))"
        }
        return "\(symbol)\(String(format: "%.2f", converted))"
    }

    private static func withThousands(_ value: Int64) -> String {
        let s = String(abs(value))
        var out = ""
        for (idx, ch) in s.reversed().enumerated() {
            if idx > 0 && idx % 3 == 0 { out.append(",") }
            out.append(ch)
        }
        return (value < 0 ? "-" : "") + String(out.reversed())
    }

    static func share(_ percent: Double) -> String {
        percent > 0 && percent < 0.5 ? "<1%" : "\(Int(min(100, max(0, percent)).rounded()))%"
    }

    static func delta(_ percent: Double?) -> String {
        guard let p = percent else { return "—" }
        let rounded = Int(p.rounded())
        if rounded == 0 { return L("持平") }
        let arrow = rounded > 0 ? "▲" : "▼"
        return "\(arrow) \(abs(rounded))%"
    }

    /// "刚刚", "12 分钟前", "3 小时前", "2 天前".
    static func age(_ date: Date, now: Date) -> String {
        let minutes = Int(now.timeIntervalSince(date) / 60)
        switch minutes {
        case ..<1: return L("刚刚")
        case ..<60: return L("\(minutes) 分钟前")
        case ..<1440: return L("\(minutes / 60) 小时前")
        default: return L("\(minutes / 1440) 天前")
        }
    }

    static func resetCountdown(_ date: Date?, from now: Date = .now) -> String? {
        guard let date else { return nil }
        let interval = date.timeIntervalSince(now)
        if interval <= 0 { return L("即将重置") }
        let totalMinutes = Int(ceil(interval / 60))
        if totalMinutes < 60 {
            return "\(max(1, totalMinutes))m"
        }
        let totalHours = totalMinutes / 60
        let remMin = totalMinutes % 60
        if totalHours < 24 {
            return remMin > 0 ? "\(totalHours)h \(remMin)m" : "\(totalHours)h"
        }
        let days = totalHours / 24
        let remHours = totalHours % 24
        return remHours > 0 ? "\(days)d \(remHours)h" : "\(days)d"
    }
}

// MARK: - Reusable Vector Views

struct PulseSparklineView: View {
    let values: [Double]
    var color: Color = PulseWidgetTheme.sapphire

    var body: some View {
        GeometryReader { geo in
            if values.count < 2 || (values.max() ?? 0) <= 0 {
                Capsule()
                    .fill(PulseWidgetTheme.trackFill)
                    .frame(height: 2)
                    .frame(maxHeight: .infinity, alignment: .bottom)
            } else {
                let maxV = max(values.max() ?? 1, 1)
                let minV = min(values.min() ?? 0, maxV)
                let span = max(maxV - minV, maxV * 0.15, 1)
                let insetTop: CGFloat = 2
                let usableH = max(geo.size.height - insetTop, 4)
                let stepX = geo.size.width / CGFloat(max(values.count - 1, 1))
                let pts = values.enumerated().map { idx, val in
                    CGPoint(
                        x: CGFloat(idx) * stepX,
                        y: insetTop + usableH - CGFloat((val - minV) / span) * usableH
                    )
                }

                ZStack(alignment: .bottomLeading) {
                    Path { p in
                        guard let first = pts.first, let last = pts.last else { return }
                        p.move(to: CGPoint(x: first.x, y: geo.size.height))
                        p.addLine(to: first)
                        appendMonotoneCubic(to: &p, points: pts)
                        p.addLine(to: CGPoint(x: last.x, y: geo.size.height))
                        p.closeSubpath()
                    }
                    .fill(
                        LinearGradient(
                            colors: [color.opacity(0.32), color.opacity(0.02)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )

                    Path { p in
                        guard let first = pts.first else { return }
                        p.move(to: first)
                        appendMonotoneCubic(to: &p, points: pts)
                    }
                    .stroke(color, style: StrokeStyle(lineWidth: 1.75, lineCap: .round, lineJoin: .round))
                    .widgetAccentable()
                }
            }
        }
    }
}

private func appendMonotoneCubic(to path: inout Path, points: [CGPoint]) {
    let n = points.count
    guard n >= 2 else { return }
    if n == 2 {
        path.addLine(to: points[1])
        return
    }
    var dx = [CGFloat](repeating: 0, count: n - 1)
    var slopes = [CGFloat](repeating: 0, count: n - 1)
    for i in 0..<(n - 1) {
        dx[i] = points[i + 1].x - points[i].x
        slopes[i] = dx[i] == 0 ? 0 : (points[i + 1].y - points[i].y) / dx[i]
    }
    var tangents = [CGFloat](repeating: 0, count: n)
    tangents[0] = slopes[0]
    tangents[n - 1] = slopes[n - 2]
    for i in 1..<(n - 1) {
        if slopes[i - 1] * slopes[i] <= 0 {
            tangents[i] = 0
        } else {
            tangents[i] = (slopes[i - 1] + slopes[i]) / 2
        }
    }
    for i in 0..<(n - 1) {
        if slopes[i] == 0 {
            tangents[i] = 0
            tangents[i + 1] = 0
            continue
        }
        let a = tangents[i] / slopes[i]
        let b = tangents[i + 1] / slopes[i]
        let h = hypot(a, b)
        if h > 3 {
            let t = 3 / h
            tangents[i] = t * a * slopes[i]
            tangents[i + 1] = t * b * slopes[i]
        }
    }
    for i in 0..<(n - 1) {
        let p0 = points[i]
        let p1 = points[i + 1]
        let h = dx[i]
        let c1 = CGPoint(x: p0.x + h / 3, y: p0.y + tangents[i] * h / 3)
        let c2 = CGPoint(x: p1.x - h / 3, y: p1.y - tangents[i + 1] * h / 3)
        path.addCurve(to: p1, control1: c1, control2: c2)
    }
}

struct PulseMiniBarChartView: View {
    let values: [Double]
    var color: Color = PulseWidgetTheme.sapphire

    var body: some View {
        GeometryReader { geo in
            let maxV = max(values.max() ?? 1, 1)
            let count = max(values.count, 1)
            let spacing: CGFloat = 3
            let barW = max((geo.size.width - spacing * CGFloat(count - 1)) / CGFloat(count), 2)

            HStack(alignment: .bottom, spacing: spacing) {
                ForEach(Array(values.enumerated()), id: \.offset) { idx, val in
                    let isLast = idx == values.count - 1
                    let ratio = val > 0 ? CGFloat(val / maxV) : 0
                    let barH = val > 0 ? max(ratio * geo.size.height, 4) : 2
                    RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                        .fill(
                            val > 0
                                ? AnyShapeStyle(isLast ? color : color.opacity(0.65))
                                : AnyShapeStyle(PulseWidgetTheme.trackFill)
                        )
                        .frame(width: barW, height: barH)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            .widgetAccentable()
        }
    }
}

struct PulseHeatmapGridView: View {
    @Environment(\.colorScheme) private var colorScheme
    let weeks: [[Int]]
    let maxWeeks: Int

    var body: some View {
        GeometryReader { geo in
            let visible = Array(weeks.suffix(maxWeeks))
            let rows = 7
            let cols = max(visible.count, 1)
            let spacing: CGFloat = 2.5
            let cell = max(
                1,
                min(
                    (geo.size.width - spacing * CGFloat(cols - 1)) / CGFloat(cols),
                    (geo.size.height - spacing * CGFloat(rows - 1)) / CGFloat(rows)
                )
            )
            let totalW = cell * CGFloat(cols) + spacing * CGFloat(cols - 1)
            let totalH = cell * CGFloat(rows) + spacing * CGFloat(rows - 1)

            VStack(spacing: spacing) {
                ForEach(0..<rows, id: \.self) { row in
                    HStack(spacing: spacing) {
                        ForEach(0..<cols, id: \.self) { col in
                            let level = (col < visible.count && row < visible[col].count) ? visible[col][row] : 0
                            RoundedRectangle(cornerRadius: max(cell * 0.22, 1.5), style: .continuous)
                                .fill(PulseWidgetTheme.heatmapColor(level: level, scheme: colorScheme))
                                .frame(width: cell, height: cell)
                        }
                    }
                }
            }
            .frame(width: totalW, height: totalH)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
        }
    }
}

struct PulseWidgetEmptyView: View {
    let symbol: String
    let message: String

    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: symbol)
                .font(.system(size: 20, weight: .regular))
                .foregroundStyle(.secondary)
            Text(message)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
