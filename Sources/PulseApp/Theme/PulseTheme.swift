import PulseCore
import SwiftUI

enum PulseTheme {
    // MARK: - Adaptive Elevation Surfaces

    static func canvasBackground(for scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 0.095, green: 0.098, blue: 0.108)
            : Color(nsColor: .underPageBackgroundColor)
    }

    static func cardSurface(for scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 0.145, green: 0.150, blue: 0.164)
            : Color(nsColor: .controlBackgroundColor)
    }

    static func insetSurface(for scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color.white.opacity(0.048)
            : Color.primary.opacity(0.038)
    }

    static func cardRimGradient(for scheme: ColorScheme) -> LinearGradient {
        if scheme == .dark {
            LinearGradient(
                colors: [
                    Color.white.opacity(0.14),
                    Color.white.opacity(0.045),
                    Color.white.opacity(0.025)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        } else {
            LinearGradient(
                colors: [
                    Color.black.opacity(0.085),
                    Color.black.opacity(0.05)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        }
    }

    static func hoverFill(for scheme: ColorScheme) -> Color {
        scheme == .dark ? Color.white.opacity(0.055) : Color.black.opacity(0.04)
    }

    // MARK: - Calibrated Perceptual Data Palette

    static let sapphire = Color(red: 0.298, green: 0.553, blue: 0.965)   // #4C8DF6
    static let oceanTeal = Color(red: 0.133, green: 0.722, blue: 0.651)  // #22B8A6
    static let irisIndigo = Color(red: 0.486, green: 0.435, blue: 0.965) // #7C6FF6
    static let warmAmber = Color(red: 0.961, green: 0.620, blue: 0.043)  // #F59E0B
    static let coralRose = Color(red: 0.925, green: 0.420, blue: 0.494)  // #EC6B7E
    static let emerald = Color(red: 0.133, green: 0.773, blue: 0.369)    // #22C55E
    static let softViolet = Color(red: 0.655, green: 0.545, blue: 0.980) // #A78BFA
    static let coolSlate = Color(red: 0.580, green: 0.639, blue: 0.722)  // #94A3B8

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

    static func barGradient(_ color: Color) -> LinearGradient {
        LinearGradient(
            colors: [color, color.opacity(0.72)],
            startPoint: .top,
            endPoint: .bottom
        )
    }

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

    static func emeraldHeatmap(level: Int, scheme: ColorScheme) -> Color {
        if scheme == .dark {
            switch level {
            case 1: Color(red: 0.08, green: 0.30, blue: 0.21)
            case 2: Color(red: 0.10, green: 0.48, blue: 0.31)
            case 3: Color(red: 0.12, green: 0.66, blue: 0.40)
            case 4: Color(red: 0.22, green: 0.85, blue: 0.51)
            default: Color.white.opacity(0.065)
            }
        } else {
            switch level {
            case 1: Color(red: 0.72, green: 0.91, blue: 0.80)
            case 2: Color(red: 0.42, green: 0.79, blue: 0.58)
            case 3: Color(red: 0.18, green: 0.64, blue: 0.40)
            case 4: Color(red: 0.09, green: 0.49, blue: 0.29)
            default: Color.black.opacity(0.06)
            }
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

// MARK: - Refined Adaptive Bento Card Modifier

struct PulseCardModifier: ViewModifier {
    var padding: CGFloat = 16
    var cornerRadius: CGFloat = 16
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        content
            .padding(padding)
            .background(
                PulseTheme.cardSurface(for: colorScheme),
                in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(PulseTheme.cardRimGradient(for: colorScheme), lineWidth: 0.75)
            )

    }
}

struct PulseHairline: View {
    var horizontalInset: CGFloat = 0

    var body: some View {
        Divider()
            .opacity(0.42)
            .padding(.horizontal, horizontalInset)
    }
}

struct ChartHoverCallout: View {
    let title: String
    let tokensText: String
    var costText: String? = nil
    var extraText: String? = nil
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.system(size: 10, weight: .semibold).monospacedDigit())
                .foregroundStyle(.secondary)
            HStack(spacing: 6) {
                Text(tokensText)
                    .font(.system(size: 11.5, weight: .bold, design: .rounded).monospacedDigit())
                if let costText {
                    Text(costText)
                        .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                        .foregroundStyle(PulseTheme.costGreen)
                }
            }
            if let extraText {
                Text(extraText)
                    .font(.system(size: 9.5).monospacedDigit())
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
        .background(
            colorScheme == .dark ? Color(red: 0.18, green: 0.19, blue: 0.21) : Color(nsColor: .windowBackgroundColor),
            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(PulseTheme.cardRimGradient(for: colorScheme), lineWidth: 0.75)
        )
        .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.35 : 0.12), radius: 8, x: 0, y: 3)
    }
}

extension View {
    func bentoCard(padding: CGFloat = 16, cornerRadius: CGFloat = 16) -> some View {
        modifier(PulseCardModifier(padding: padding, cornerRadius: cornerRadius))
    }
}

/// The pace indicator is a non-sizing overlay. A missing reset cannot shrink the track.
struct QuotaProgressTrack: View {
    let fraction: Double
    let target: Double?
    let tint: Color
    private let height: CGFloat = 8

    var body: some View {
        Capsule()
            .fill(Color.primary.opacity(0.09))
            .frame(height: height)
            .overlay(alignment: .leading) {
                GeometryReader { geo in
                    let width = geo.size.width
                    let filled = width * CGFloat(min(1, max(0, fraction)))
                    if filled > 0 {
                        Capsule()
                            .fill(PulseTheme.barGradient(tint))
                            .frame(width: filled, height: height)
                    }
                    if let target {
                        Rectangle()
                            .fill(Color.primary.opacity(0.40))
                            .frame(width: 1.5, height: height)
                            .offset(x: max(0, min(width - 1.5, width * CGFloat(target) - 0.75)))
                    }
                }
                .clipShape(Capsule())
            }
            .accessibilityHidden(true)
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
