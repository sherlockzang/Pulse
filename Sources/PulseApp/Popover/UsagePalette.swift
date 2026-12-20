import AppKit
import SwiftUI

enum UsagePalette {
    static let accent = Color(nsColor: .systemBlue)
    static let normalUsage = Color(nsColor: .systemTeal)
    static let success = Color(nsColor: .systemGreen)
    static let warning = Color(nsColor: .systemOrange)
    static let critical = Color(nsColor: .systemRed)

    static func valueTint(usedPercent: Double) -> Color {
        switch usedPercent {
        case 85...: critical
        case 60..<85: warning
        default: Color(nsColor: .labelColor)
        }
    }

    static func progressTint(usedPercent: Double) -> Color {
        switch usedPercent {
        case 85...: critical
        case 60..<85: warning
        default: normalUsage
        }
    }
}
