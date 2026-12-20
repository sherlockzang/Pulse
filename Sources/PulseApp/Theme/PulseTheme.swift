import PulseCore
import SwiftUI

enum PulseTheme {
    // MARK: - Semantic Surfaces & Geometry

    static let insetSurface = Color(nsColor: .quaternarySystemFill)
    static let concentricShape = ConcentricRectangle(corners: .concentric(minimum: .fixed(8)), isUniform: true)

    // MARK: - Adaptive Semantic Data Palette

    static let sapphire = Color(nsColor: .systemBlue)
    static let oceanTeal = Color(nsColor: .systemTeal)
    static let irisIndigo = Color(nsColor: .systemIndigo)
    static let warmAmber = Color(nsColor: .systemOrange)
    static let coralRose = Color(nsColor: .systemRed)
    static let emerald = Color(nsColor: .systemGreen)
    static let softViolet = Color(nsColor: .systemPurple)
    static let coolSlate = Color.secondary

    static let costGreen = emerald
    static let cacheTeal = oceanTeal

    static let chartPalette: [Color] = [
        sapphire,
        oceanTeal,
        irisIndigo,
        warmAmber,
        coralRose,
        emerald,
        softViolet,
        coolSlate
    ]

    static func providerColor(_ pid: ProviderID) -> Color {
        switch pid {
        case .codex: sapphire
        case .antigravity: oceanTeal
        case .deepseek: irisIndigo
        case .claude: warmAmber
        case .gemini: softViolet
        case .opencode: emerald
        default: coolSlate
        }
    }

    static func companyColor(_ company: ModelCompany) -> Color {
        switch company {
        case .openai: sapphire
        case .google: oceanTeal
        case .anthropic: warmAmber
        case .deepseek: irisIndigo
        case .xai: coolSlate
        case .meta: Color.cyan
        case .zai: Color.mint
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
        if lower == "antigravity_official_cli" { return "官方 agy" }
        if lower == "antigravity_cloudcode" { return "Google Cloud Code" }
        if lower.contains("wham") || lower.contains("online") || lower.contains("api") || lower.contains("oauth") {
            return "在线实时接口"
        }
        if lower.contains("rollout") || lower.contains("local") {
            return "本地会话日志"
        }
        if lower.contains("statusline") || lower.contains("hook") {
            return "状态栏 Hook"
        }
        if lower.contains("manual") || lower.contains("import") {
            return "手动导入"
        }
        return raw.replacingOccurrences(of: "_", with: " ")
    }

    static func localizedEffort(_ raw: String) -> String {
        switch raw.lowercased() {
        case "default", "": "标准"
        case "minimal": "极简"
        case "low": "低"
        case "medium": "中"
        case "high": "高"
        case "xhigh", "max": "极高"
        default: raw
        }
    }

    static func effortTint(_ raw: String) -> Color {
        switch raw.lowercased() {
        case "xhigh", "max": irisIndigo
        case "high": sapphire
        case "medium": oceanTeal
        case "low": emerald
        case "minimal": coolSlate
        default: Color.secondary
        }
    }

    static func quotaStatusBadge(remainingPercent: Double, isAtRisk: Bool) -> (text: String, color: Color) {
        if remainingPercent <= 0 {
            return ("已耗尽", coralRose)
        }
        if remainingPercent <= 15 {
            return ("告急", coralRose)
        }
        if remainingPercent <= 30 || isAtRisk {
            return ("注意", warmAmber)
        }
        return ("充裕", emerald)
    }
}

struct QuotaProgressTrack: View {
    let fraction: Double
    let target: Double?
    let tint: Color

    var body: some View {
        ProgressView(value: min(1, max(0, fraction)))
            .progressViewStyle(.linear)
            .tint(tint)
            .help(target.map { "均匀消耗参考值 " + quotaPercentage($0 * 100) } ?? "暂无周期参考值")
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
