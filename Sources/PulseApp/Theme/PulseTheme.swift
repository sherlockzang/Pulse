import PulseCore
import SwiftUI

enum PulseTheme {
    // MARK: - Semantic Surfaces & Geometry

    static let insetSurface = Color(nsColor: .quaternarySystemFill)
    static let concentricShape = ConcentricRectangle(corners: .concentric(minimum: .fixed(8)), isUniform: true)

    // MARK: - Adaptive Semantic Data Palette

    static let sapphire = Color(nsColor: .systemBlue)
    static let oceanTeal = Color(nsColor: .systemTeal)
    static let warmAmber = Color(nsColor: .systemOrange)
    static let coralRose = Color(nsColor: .systemRed)
    static let emerald = Color(nsColor: .systemGreen)
    static let coolSlate = Color.secondary

    static let costGreen = emerald
    static let cacheTeal = oceanTeal

    // MARK: - Chart Series

    /// Hues for categories, in an order whose neighbours stay apart for colour-blind readers. Light and dark
    /// steps were each checked for contrast. Semantic colours above are not used to tell categories apart.
    private static let seriesHues: [Color] = [
        adaptive(0x257DE0, 0x338CED), // blue
        adaptive(0xF47230, 0xE76624), // orange
        adaptive(0x00B894, 0x00A888), // aqua
        adaptive(0xF2A600, 0xD28E05), // yellow
        adaptive(0xEE7FAC, 0xE24D8B), // magenta
        adaptive(0x008A17, 0x0AAC23), // green
        adaptive(0x6A4CE2, 0x9887EF), // violet
        adaptive(0xEC4647, 0xEB6263)  // red
    ]
    static let seriesCount = 8

    static func seriesColor(_ slot: Int?) -> Color {
        slot.map { seriesHues[$0 % seriesHues.count] } ?? Color(nsColor: .systemGray)
    }

    private static func adaptive(_ light: Int, _ dark: Int) -> Color {
        func color(_ hex: Int) -> NSColor {
            NSColor(srgbRed: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: 1)
        }
        let (day, night) = (color(light), color(dark))
        return Color(nsColor: NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? night : day })
    }

    static func providerColor(_ pid: ProviderID) -> Color {
        switch pid {
        case .codex: seriesColor(0)
        case .antigravity: seriesColor(2)
        case .deepseek: seriesColor(6)
        case .claude: seriesColor(1)
        case .gemini: seriesColor(4)
        case .opencode: seriesColor(5)
        default: coolSlate
        }
    }

    static func companyColor(_ company: ModelCompany) -> Color {
        switch company {
        case .openai: seriesColor(0)
        case .google: seriesColor(2)
        case .anthropic: seriesColor(1)
        case .deepseek: seriesColor(6)
        case .xai: seriesColor(7)
        case .meta: seriesColor(4)
        case .zai: seriesColor(5)
        case .other: Color.secondary
        }
    }

    static func emeraldHeatmap(level: Int) -> Color {
        switch level {
        case 1: Color(nsColor: .systemGreen).opacity(0.25)
        case 2: Color(nsColor: .systemGreen).opacity(0.50)
        case 3: Color(nsColor: .systemGreen).opacity(0.75)
        case 4: Color(nsColor: .systemGreen)
        default: Color(nsColor: .quaternarySystemFill)
        }
    }

    // MARK: - Human-Readable Localized Labels

    static func localizedQuotaSource(_ raw: String) -> String {
        let lower = raw.lowercased()
        if lower == "antigravity_official_cli" { return L("官方 agy") }
        if lower == "antigravity_cloudcode" { return "Google Cloud Code" }
        if lower == "claude_desktop_history" { return L("Claude Desktop 本地记录") }
        if lower == "claude_usage_cache" { return L("Claude Code 本地缓存") }
        if lower.contains("wham") || lower.contains("online") || lower.contains("api") || lower.contains("oauth") {
            return L("在线实时接口")
        }
        if lower.contains("rollout") || lower.contains("local") {
            return L("本地会话日志")
        }
        if lower.contains("statusline") || lower.contains("hook") {
            return L("状态栏 Hook")
        }
        if lower.contains("manual") || lower.contains("import") {
            return L("手动导入")
        }
        return raw.replacingOccurrences(of: "_", with: " ")
    }

    static func localizedEffort(_ raw: String) -> String {
        switch raw.lowercased() {
        case "default", "": L("标准")
        case "minimal": L("极简")
        case "low": L("低")
        case "medium": L("中")
        case "high": L("高")
        case "xhigh", "max": L("极高")
        default: raw
        }
    }

    /// A table exactly as tall as its rows, up to a limit after which it scrolls.
    static func tableHeight(rows: Int, limit: CGFloat) -> CGFloat {
        min(limit, CGFloat(max(rows, 2)) * 24 + 40)
    }

    static func quotaStatusBadge(remainingPercent: Double, isAtRisk: Bool) -> (text: String, color: Color) {
        if remainingPercent <= 0 {
            return (L("已耗尽"), coralRose)
        }
        if remainingPercent <= 15 {
            return (L("告急"), coralRose)
        }
        if remainingPercent <= 30 || isAtRisk {
            return (L("注意"), warmAmber)
        }
        return (L("充裕"), emerald)
    }
}

/// The sentence below or above the quotas of a tool. Hovering shows the pace of each quota.
struct QuotaOutlookLine: View {
    let appState: PulseAppState
    let state: ProviderQuotaState

    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { clock in
            if let outlook = appState.outlook(state, now: clock.date) {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Image(systemName: symbol(outlook.kind)).frame(width: 14).accessibilityHidden(true)
                    ViewThatFits(in: .horizontal) {
                        Text(outlook.text).lineLimit(1)
                        Text(outlook.twoLines)
                        Text(outlook.text).fixedSize(horizontal: false, vertical: true)
                    }
                    .monospacedDigit()
                }
                .foregroundStyle(outlook.kind == .runsOut || outlook.kind == .usedUp ? UsagePalette.warning : Color.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .help(outlook.details)
            }
        }
    }

    private func symbol(_ kind: QuotaOutlook.Kind) -> String {
        switch kind {
        case .usedUp: "exclamationmark.circle"
        case .runsOut: "hourglass"
        case .lasts: "checkmark.circle"
        case .unknown: "ellipsis.circle"
        }
    }
}

struct QuotaProgressTrack: View {
    let fraction: Double
    let target: Double?
    let tint: Color

    var body: some View {
        let value = min(1, max(0, fraction))
        GeometryReader { geo in
            Capsule().fill(.quaternary)
            Capsule().fill(tint).frame(width: value > 0 ? max(geo.size.height, geo.size.width * value) : 0)
            if let target, target > 0.01, target < 0.99 {
                RoundedRectangle(cornerRadius: 1).fill(.primary.opacity(0.55))
                    .frame(width: 2, height: geo.size.height + 4)
                    .offset(x: geo.size.width * target - 1, y: -2)
            }
        }
        .frame(height: 6)
        .padding(.vertical, 2)
        .contentShape(Rectangle())
        .help(target.map { L("竖线：按时间均匀使用时应在 \(quotaPercentage($0 * 100))") } ?? L("没有重置时间，无法给出均匀使用的参考位置"))
        .accessibilityElement()
        .accessibilityLabel(L("额度进度"))
        .accessibilityValue(quotaPercentage(value * 100))
    }
}

func quotaPercentage(_ raw: Double) -> String {
    guard raw.isFinite else { return "—" }
    let value = min(100, max(0, raw))
    if value > 0 && value < 0.1 { return "<0.1%" }
    if value < 100 && value > 99.9 { return ">99.9%" }
    return value.formatted(.number.precision(.fractionLength(0...1))) + "%"
}

extension Array where Element == QuotaWindowSnapshot {
    var quotaRows: [[QuotaWindowSnapshot]] {
        var result: [[QuotaWindowSnapshot]] = []
        for item in self {
            if let last = result.last, last.count == 1, last.first?.poolId == item.poolId {
                result[result.count - 1].append(item)
            } else {
                result.append([item])
            }
        }
        return result
    }
}
