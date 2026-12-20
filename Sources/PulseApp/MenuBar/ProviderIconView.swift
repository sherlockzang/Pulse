import AppKit
import PulseCore
import SwiftUI

@MainActor
enum ProviderIconLoader {
    private static var templateCache: [String: NSImage] = [:]
    private static var colorCache: [String: (NSImage, Bool)] = [:]

    static func templateImage(for provider: ProviderID, size: CGFloat) -> NSImage {
        templateImage(named: provider.iconAssetName, fallbackSymbol: provider.symbolName, size: size)
    }

    static func templateImage(named assetName: String, fallbackSymbol: String, size: CGFloat) -> NSImage {
        let key = "\(assetName)@\(Int(size * 2))"
        if let cached = templateCache[key] {
            return cached
        }
        let image = loadSourceImage(named: assetName, folder: "ProviderIcons")
            ?? NSImage(systemSymbolName: fallbackSymbol, accessibilityDescription: assetName)
            ?? NSImage(size: NSSize(width: size, height: size))

        let copy = (image.copy() as? NSImage) ?? image
        copy.size = NSSize(width: size, height: size)
        copy.isTemplate = true
        templateCache[key] = copy
        return copy
    }

    static func brandImage(for provider: ProviderID, size: CGFloat) -> (image: NSImage, isTemplate: Bool) {
        let key = "\(provider.iconAssetName)@\(Int(size * 2))"
        if let cached = colorCache[key] {
            return cached
        }
        if let colorImg = loadSourceImage(named: provider.iconAssetName, folder: "ProviderIconsColor") {
            let copy = (colorImg.copy() as? NSImage) ?? colorImg
            copy.size = NSSize(width: size, height: size)
            copy.isTemplate = false
            colorCache[key] = (copy, false)
            return (copy, false)
        }
        let fallback = templateImage(for: provider, size: size)
        colorCache[key] = (fallback, true)
        return (fallback, true)
    }

    private static func loadSourceImage(named assetName: String, folder: String) -> NSImage? {
        var candidates: [URL] = []
        if let res = Bundle.main.resourceURL {
            candidates.append(res.appendingPathComponent("\(folder)/\(assetName).svg"))
        }
        let cwd = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        candidates.append(cwd.appendingPathComponent("Resources/\(folder)/\(assetName).svg"))
        #if DEBUG
        let devFallback = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // MenuBar
            .deletingLastPathComponent() // PulseApp
            .deletingLastPathComponent() // Sources
            .deletingLastPathComponent() // Pulse
            .appendingPathComponent("Resources/\(folder)/\(assetName).svg")
        candidates.append(devFallback)
        #endif

        for url in candidates where FileManager.default.fileExists(atPath: url.path) {
            if let img = NSImage(contentsOf: url) {
                return img
            }
        }
        return nil
    }
}

struct ProviderIconView: View {
    let provider: ProviderID
    var size: CGFloat = 16
    var colored: Bool = false

    var body: some View {
        if colored {
            let pair = ProviderIconLoader.brandImage(for: provider, size: size)
            Image(nsImage: pair.image)
                .renderingMode(pair.isTemplate ? .template : .original)
                .interpolation(.high)
                .antialiased(true)
                .frame(width: size, height: size)
                .accessibilityHidden(true)
        } else {
            Image(nsImage: ProviderIconLoader.templateImage(for: provider, size: size))
                .renderingMode(.template)
                .interpolation(.high)
                .antialiased(true)
                .frame(width: size, height: size)
                .accessibilityHidden(true)
        }
    }
}

struct CompanyIconView: View {
    let company: ModelCompany
    var size: CGFloat = 16

    var body: some View {
        switch company {
        case .openai:
            Image(nsImage: ProviderIconLoader.templateImage(named: "provider-codex", fallbackSymbol: "terminal", size: size))
                .renderingMode(.template)
                .interpolation(.high)
                .antialiased(true)
                .foregroundStyle(.primary)
                .frame(width: size, height: size)
                .accessibilityHidden(true)
        case .google:
            ProviderIconView(provider: .gemini, size: size, colored: true)
        case .anthropic:
            ProviderIconView(provider: .claude, size: size, colored: true)
        case .deepseek:
            ProviderIconView(provider: .deepseek, size: size, colored: true)
        case .xai:
            Image(nsImage: ProviderIconLoader.templateImage(named: "provider-grok", fallbackSymbol: "bolt", size: size))
                .renderingMode(.template)
                .interpolation(.high)
                .antialiased(true)
                .foregroundStyle(.primary)
                .frame(width: size, height: size)
                .accessibilityHidden(true)
        case .meta:
            ProviderIconView(provider: .muse, size: size, colored: true)
        case .zai:
            Image(nsImage: ProviderIconLoader.templateImage(named: "provider-zai", fallbackSymbol: "z.square", size: size))
                .renderingMode(.template)
                .interpolation(.high)
                .antialiased(true)
                .foregroundStyle(.primary)
                .frame(width: size, height: size)
                .accessibilityHidden(true)
        case .other:
            Image(systemName: "cpu")
                .font(.system(size: size * 0.8))
                .foregroundStyle(.secondary)
                .frame(width: size, height: size)
                .accessibilityHidden(true)
        }
    }
}
