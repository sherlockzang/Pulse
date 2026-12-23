import Foundation

/// Shared contract for Pulse's native macOS WidgetKit extension (`com.pulse.menubar.widget`).
/// Deliberately zero dependencies (`Foundation` only) so both `PulseApp` (SwiftPM) and
/// `PulseWidget.appex` (compiled directly with `swiftc`) can share it cleanly.

public struct PulseWidgetQuotaEntry: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let providerId: String
    public let providerName: String
    public let abbreviation: String
    public let poolName: String
    public let windowLabel: String
    public let remainingPercent: Double
    public let usedPercent: Double
    public let resetsAt: Date?
    public let isStale: Bool
    public let isAtRisk: Bool
    /// When the reading was taken. Missing in snapshots written by older versions.
    public let capturedAt: Date?

    public init(
        id: String,
        providerId: String,
        providerName: String,
        abbreviation: String,
        poolName: String,
        windowLabel: String,
        remainingPercent: Double,
        usedPercent: Double,
        resetsAt: Date?,
        isStale: Bool,
        isAtRisk: Bool = false,
        capturedAt: Date? = nil
    ) {
        self.id = id
        self.providerId = providerId
        self.providerName = providerName
        self.abbreviation = abbreviation
        self.poolName = poolName
        self.windowLabel = windowLabel
        self.remainingPercent = remainingPercent
        self.usedPercent = usedPercent
        self.resetsAt = resetsAt
        self.isStale = isStale
        self.isAtRisk = isAtRisk
        self.capturedAt = capturedAt
    }
}

public struct PulseWidgetDailyPoint: Codable, Equatable, Identifiable, Sendable {
    public var id: String { day }
    public let day: String
    public let tokens: Int64

    public init(day: String, tokens: Int64) {
        self.day = day
        self.tokens = tokens
    }
}

public struct PulseWidgetModelEntry: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let name: String
    public let providerId: String
    public let tokens: Int64
    public let sharePercent: Double
    /// The model's place in the shared chart palette. Missing in snapshots written by older versions.
    public let colorSlot: Int?

    public init(
        id: String,
        name: String,
        providerId: String,
        tokens: Int64,
        sharePercent: Double,
        colorSlot: Int? = nil
    ) {
        self.colorSlot = colorSlot
        self.id = id
        self.name = name
        self.providerId = providerId
        self.tokens = tokens
        self.sharePercent = sharePercent
    }
}

public struct PulseWidgetProviderEntry: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let name: String
    public let tokens: Int64
    public let sharePercent: Double

    public init(id: String, name: String, tokens: Int64, sharePercent: Double) {
        self.id = id
        self.name = name
        self.tokens = tokens
        self.sharePercent = sharePercent
    }
}

public struct PulseWidgetHeatmap: Codable, Equatable, Sendable {
    /// Chronological week columns (oldest -> newest); each column has 7 levels (0...4) for Sun..Sat.
    public let weeks: [[Int]]
    public let activeDays: Int
    public let streakDays: Int

    public init(weeks: [[Int]], activeDays: Int, streakDays: Int) {
        self.weeks = weeks
        self.activeDays = activeDays
        self.streakDays = streakDays
    }

    public static let empty = PulseWidgetHeatmap(weeks: [], activeDays: 0, streakDays: 0)
}

public struct PulseWidgetSnapshot: Codable, Equatable, Sendable {
    public static let schemaVersion = 2
    public static let widgetBundleIdentifier = "com.pulse.menubar.widget"
    public static let recommendedAppGroup = "group.com.pulse.menubar"
    public static let fileName = "pulse-widget-snapshot.json"
    /// Period names are part of the file, so they stay Chinese and are translated where they are shown.
    public static let last7DaysLabel = "近 7 天"
    public static let last30DaysLabel = "近 30 天"

    public let version: Int
    public let updatedAt: Date
    public let currencySymbol: String
    public let currencyRate: Double
    public let tokenUnitStyle: String // "english" | "chinese"
    public let showRemainingMode: Bool

    public let todayTotalTokens: Int64
    public let yesterdayTotalTokens: Int64
    public let todayDeltaPercent: Double?
    public let todayEstimatedAPIEquivalentUSD: Double
    public let todayCacheSavingsUSD: Double
    public let todayHasUnpricedUsage: Bool

    public let last7dTokens: Int64
    public let last7dEstimatedUSD: Double
    public let last30dTokens: Int64
    public let last30dEstimatedUSD: Double
    public let last7dHasUnpricedUsage: Bool?
    public let last30dHasUnpricedUsage: Bool?
    public let allTimeTokens: Int64

    public let dailyTrend: [PulseWidgetDailyPoint]
    public let todayProviders: [PulseWidgetProviderEntry]
    public let todayModels: [PulseWidgetModelEntry]?
    public let topModelsPeriodLabel: String
    public let topModels: [PulseWidgetModelEntry]
    public let quotas: [PulseWidgetQuotaEntry]
    public let heatmap: PulseWidgetHeatmap
    /// "zh-Hans" or "en". Missing in snapshots written by older versions.
    public let language: String?

    public init(
        updatedAt: Date,
        currencySymbol: String = "$",
        currencyRate: Double = 1.0,
        tokenUnitStyle: String = "english",
        showRemainingMode: Bool = true,
        todayTotalTokens: Int64,
        yesterdayTotalTokens: Int64 = 0,
        todayDeltaPercent: Double? = nil,
        todayEstimatedAPIEquivalentUSD: Double,
        todayCacheSavingsUSD: Double = 0,
        todayHasUnpricedUsage: Bool = false,
        last7dTokens: Int64 = 0,
        last7dEstimatedUSD: Double = 0,
        last30dTokens: Int64 = 0,
        last30dEstimatedUSD: Double = 0,
        last7dHasUnpricedUsage: Bool? = nil,
        last30dHasUnpricedUsage: Bool? = nil,
        allTimeTokens: Int64 = 0,
        dailyTrend: [PulseWidgetDailyPoint] = [],
        todayProviders: [PulseWidgetProviderEntry] = [],
        todayModels: [PulseWidgetModelEntry]? = nil,
        topModelsPeriodLabel: String = Self.last7DaysLabel,
        topModels: [PulseWidgetModelEntry] = [],
        quotas: [PulseWidgetQuotaEntry] = [],
        heatmap: PulseWidgetHeatmap = .empty,
        language: String? = nil
    ) {
        self.version = Self.schemaVersion
        self.updatedAt = updatedAt
        self.currencySymbol = currencySymbol
        self.currencyRate = currencyRate
        self.tokenUnitStyle = tokenUnitStyle
        self.showRemainingMode = showRemainingMode
        self.todayTotalTokens = todayTotalTokens
        self.yesterdayTotalTokens = yesterdayTotalTokens
        self.todayDeltaPercent = todayDeltaPercent
        self.todayEstimatedAPIEquivalentUSD = todayEstimatedAPIEquivalentUSD
        self.todayCacheSavingsUSD = todayCacheSavingsUSD
        self.todayHasUnpricedUsage = todayHasUnpricedUsage
        self.last7dTokens = last7dTokens
        self.last7dEstimatedUSD = last7dEstimatedUSD
        self.last30dTokens = last30dTokens
        self.last30dEstimatedUSD = last30dEstimatedUSD
        self.last7dHasUnpricedUsage = last7dHasUnpricedUsage
        self.last30dHasUnpricedUsage = last30dHasUnpricedUsage
        self.allTimeTokens = allTimeTokens
        self.dailyTrend = dailyTrend
        self.todayProviders = todayProviders
        self.todayModels = todayModels
        self.topModelsPeriodLabel = topModelsPeriodLabel
        self.topModels = topModels
        self.quotas = quotas
        self.heatmap = heatmap
        self.language = language
    }

    public static let empty = PulseWidgetSnapshot(
        updatedAt: Date.distantPast,
        todayTotalTokens: 0,
        todayEstimatedAPIEquivalentUSD: 0
    )

    /// Realistic preview sample strictly for WidgetKit gallery previews and `.placeholder(in:)`.
    public static let previewPlaceholder: PulseWidgetSnapshot = {
        let now = Date()
        let trendValues: [Int64] = [
            84_000_000, 121_000_000, 62_000_000, 198_000_000, 245_000_000,
            133_000_000, 96_000_000, 178_000_000, 264_000_000, 154_000_000,
            210_000_000, 312_000_000, 83_200_000, 398_700_000
        ]
        let trend = trendValues.enumerated().map { idx, tok in
            PulseWidgetDailyPoint(day: String(format: "2026-12-%02d", idx + 6), tokens: tok)
        }
        let sampleWeeks: [[Int]] = (0..<28).map { w in
            (0..<7).map { d in
                let v = (w * 7 + d * 3 + (w % 4)) % 11
                if v < 3 { return 0 }
                if v < 5 { return 1 }
                if v < 7 { return 2 }
                if v < 9 { return 3 }
                return 4
            }
        }
        return PulseWidgetSnapshot(
            updatedAt: now,
            currencySymbol: "$",
            currencyRate: 1.0,
            tokenUnitStyle: "english",
            showRemainingMode: true,
            todayTotalTokens: 398_700_000,
            yesterdayTotalTokens: 83_200_000,
            todayDeltaPercent: 379.2,
            todayEstimatedAPIEquivalentUSD: 142.80,
            todayCacheSavingsUSD: 98.40,
            todayHasUnpricedUsage: false,
            last7dTokens: 1_595_000_000,
            last7dEstimatedUSD: 618.40,
            last30dTokens: 3_320_000_000,
            last30dEstimatedUSD: 1_245.00,
            allTimeTokens: 5_440_000_000,
            dailyTrend: trend,
            todayProviders: [
                PulseWidgetProviderEntry(id: "codex", name: "Codex", tokens: 239_000_000, sharePercent: 59.9),
                PulseWidgetProviderEntry(id: "antigravity", name: "Antigravity", tokens: 105_000_000, sharePercent: 26.3),
                PulseWidgetProviderEntry(id: "deepseek", name: "DeepSeek", tokens: 54_700_000, sharePercent: 13.8)
            ],
            todayModels: [
                PulseWidgetModelEntry(id: "a", name: "Gemini", providerId: "antigravity", tokens: 105000, sharePercent: 53),
                PulseWidgetModelEntry(id: "b", name: "Codex", providerId: "codex", tokens: 77000, sharePercent: 39),
                PulseWidgetModelEntry(id: "c", name: "DeepSeek", providerId: "deepseek", tokens: 16000, sharePercent: 8)
            ],
            topModelsPeriodLabel: last7DaysLabel,
            topModels: [
                PulseWidgetModelEntry(id: "codex:gpt-6.3-astra", name: "gpt-6.3-astra", providerId: "codex", tokens: 889_000_000, sharePercent: 55.7),
                PulseWidgetModelEntry(id: "deepseek:deepseek-flash", name: "deepseek-flash", providerId: "deepseek", tokens: 218_500_000, sharePercent: 13.7),
                PulseWidgetModelEntry(id: "antigravity:gemini-4-hydrogen", name: "gemini-4-hydrogen", providerId: "antigravity", tokens: 156_300_000, sharePercent: 9.8),
                PulseWidgetModelEntry(id: "codex:gpt-6.2-sol", name: "gpt-6.2-sol", providerId: "codex", tokens: 124_000_000, sharePercent: 7.8)
            ],
            quotas: [
                PulseWidgetQuotaEntry(
                    id: "codex-session",
                    providerId: "codex",
                    providerName: "Codex",
                    abbreviation: "CX",
                    poolName: "Codex",
                    windowLabel: "5h 会话",
                    remainingPercent: 84,
                    usedPercent: 16,
                    resetsAt: now.addingTimeInterval(2 * 3600 + 18 * 60),
                    isStale: false,
                    isAtRisk: false
                ),
                PulseWidgetQuotaEntry(
                    id: "codex-weekly",
                    providerId: "codex",
                    providerName: "Codex",
                    abbreviation: "CX",
                    poolName: "Codex",
                    windowLabel: "7d 周额度",
                    remainingPercent: 62,
                    usedPercent: 38,
                    resetsAt: now.addingTimeInterval(3 * 86400 + 5 * 3600),
                    isStale: false,
                    isAtRisk: false
                ),
                PulseWidgetQuotaEntry(id: "antigravity:gemini:session", providerId: "antigravity",
                    providerName: "Antigravity", abbreviation: "AG", poolName: "Gemini", windowLabel: "5 小时",
                    remainingPercent: 92, usedPercent: 8, resetsAt: now.addingTimeInterval(12_100),
                    isStale: false, isAtRisk: false),
                PulseWidgetQuotaEntry(id: "antigravity:gemini:weekly", providerId: "antigravity",
                    providerName: "Antigravity", abbreviation: "AG", poolName: "Gemini", windowLabel: "周额度",
                    remainingPercent: 18, usedPercent: 82, resetsAt: now.addingTimeInterval(144_000),
                    isStale: false, isAtRisk: false)
            ],
            heatmap: PulseWidgetHeatmap(weeks: sampleWeeks, activeDays: 81, streakDays: 14)
        )
    }()
}

public enum PulseWidgetSnapshotStore {
    public static func appGroupURL() -> URL? {
        FileManager.default.containerURL(
            forSecurityApplicationGroupIdentifier: PulseWidgetSnapshot.recommendedAppGroup
        )?.appendingPathComponent(PulseWidgetSnapshot.fileName)
    }

    /// Resolves to `~/Library/Application Support/Pulse/` on the unsandboxed host app,
    /// and inside the widget's own sandbox container when called from `PulseWidget.appex`.
    public static func fallbackURL() -> URL? {
        let fm = FileManager.default
        guard let support = try? fm.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        ) else { return nil }
        let dir = support.appendingPathComponent("Pulse", isDirectory: true)
        if !fm.fileExists(atPath: dir.path) {
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir.appendingPathComponent(PulseWidgetSnapshot.fileName)
    }

    /// Direct path inside the sandboxed widget extension's container so ad-hoc local builds
    /// work without paid Developer ID / App Groups entitlements. Returns `nil` inside a sandbox.
    public static func widgetContainerURL() -> URL? {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser
        if home.path.contains("/Library/Containers/") { return nil }
        let dir = home
            .appendingPathComponent("Library/Containers", isDirectory: true)
            .appendingPathComponent(PulseWidgetSnapshot.widgetBundleIdentifier, isDirectory: true)
            .appendingPathComponent("Data/Library/Application Support/Pulse", isDirectory: true)
        if !fm.fileExists(atPath: dir.path) {
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir.appendingPathComponent(PulseWidgetSnapshot.fileName)
    }

    private static func makeEncoder() -> JSONEncoder {
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        enc.outputFormatting = [.withoutEscapingSlashes]
        return enc
    }

    private static func makeDecoder() -> JSONDecoder {
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        return dec
    }

    @discardableResult
    public static func write(_ snapshot: PulseWidgetSnapshot, to explicitURLs: [URL]? = nil) -> Bool {
        let urls = explicitURLs ?? [appGroupURL(), fallbackURL(), widgetContainerURL()].compactMap { $0 }
        guard !urls.isEmpty, let data = try? makeEncoder().encode(snapshot) else { return false }
        let fm = FileManager.default
        var anySuccess = false
        for url in urls {
            do {
                let dir = url.deletingLastPathComponent()
                if !fm.fileExists(atPath: dir.path) {
                    try fm.createDirectory(at: dir, withIntermediateDirectories: true)
                }
                try data.write(to: url, options: [.atomic])
                anySuccess = true
            } catch {
                // Best-effort across fallback destinations.
            }
        }
        return anySuccess
    }

    public static func read(from explicitURLs: [URL]? = nil) -> PulseWidgetSnapshot? {
        let candidates = explicitURLs ?? [appGroupURL(), fallbackURL()].compactMap { $0 }
        let decoder = makeDecoder()
        var newest: PulseWidgetSnapshot?
        for url in candidates {
            guard let data = try? Data(contentsOf: url),
                  let snapshot = try? decoder.decode(PulseWidgetSnapshot.self, from: data),
                  snapshot.version == PulseWidgetSnapshot.schemaVersion
            else { continue }
            if newest == nil || snapshot.updatedAt > (newest?.updatedAt ?? .distantPast) { newest = snapshot }
        }
        return newest
    }
}
