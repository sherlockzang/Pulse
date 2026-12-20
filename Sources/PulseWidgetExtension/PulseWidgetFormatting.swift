import SwiftUI
import WidgetKit

// Self-contained palette matching PulseTheme, calibrated for macOS Liquid Glass & desktop tint modes.
enum PulseWidgetTheme {
    static let sapphire = Color(red: 0.298, green: 0.553, blue: 0.965)
    static let oceanTeal = Color(red: 0.133, green: 0.722, blue: 0.651)
    static let irisIndigo = Color(red: 0.486, green: 0.435, blue: 0.965)
    static let warmAmber = Color(red: 0.961, green: 0.620, blue: 0.043)
    static let coralRose = Color(red: 0.925, green: 0.420, blue: 0.494)
    static let emerald = Color(red: 0.133, green: 0.773, blue: 0.369)
    static let softViolet = Color(red: 0.655, green: 0.545, blue: 0.980)
    static let coolSlate = Color(red: 0.580, green: 0.639, blue: 0.722)

    static let trackFill = Color.primary.opacity(0.10)

    static func providerColor(_ providerId: String) -> Color {
        switch providerId.lowercased() {
        case "codex": sapphire
        case "antigravity": oceanTeal
        case "deepseek": irisIndigo
        case "claude": warmAmber
        case "gemini": softViolet
        case "opencode": emerald
        default: coolSlate
        }
    }

    static func modelColor(index: Int) -> Color {
        let palette: [Color] = [sapphire, oceanTeal, irisIndigo, warmAmber, coralRose, softViolet]
        return palette[index % palette.count]
    }

    static func quotaStatusColor(remainingPercent: Double, isAtRisk: Bool, isStale: Bool) -> Color {
        if isStale { return coolSlate }
        if remainingPercent <= 10 || isAtRisk { return coralRose }
        if remainingPercent <= 25 { return warmAmber }
        return emerald
    }

    static func heatmapColor(level: Int, scheme: ColorScheme) -> Color {
        switch max(0, min(4, level)) {
        case 0:
            scheme == .dark ? Color.white.opacity(0.065) : Color.black.opacity(0.055)
        case 1:
            emerald.opacity(scheme == .dark ? 0.28 : 0.24)
        case 2:
            emerald.opacity(scheme == .dark ? 0.50 : 0.46)
        case 3:
            emerald.opacity(scheme == .dark ? 0.74 : 0.72)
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

    static func delta(_ percent: Double?) -> String {
        guard let p = percent else { return "—" }
        let rounded = Int(p.rounded())
        if rounded == 0 { return "持平" }
        let arrow = rounded > 0 ? "▲" : "▼"
        return "\(arrow) \(abs(rounded))%"
    }

    static func deltaColor(_ percent: Double?) -> Color {
        guard let p = percent, Int(p.rounded()) != 0 else { return .secondary }
        return p > 0 ? PulseWidgetTheme.emerald : .secondary
    }

    static func resetCountdown(_ date: Date?, from now: Date = .now) -> String? {
        guard let date else { return nil }
        let interval = date.timeIntervalSince(now)
        if interval <= 0 { return "即将重置" }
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
                                ? AnyShapeStyle(LinearGradient(
                                    colors: isLast ? [color, color.opacity(0.75)] : [color.opacity(0.72), color.opacity(0.42)],
                                    startPoint: .top,
                                    endPoint: .bottom
                                ))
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
