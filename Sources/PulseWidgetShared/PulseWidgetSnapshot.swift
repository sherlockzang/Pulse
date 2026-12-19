import Foundation

/// Shared contract for a future macOS WidgetKit extension (`PulseWidgetExtension`) via App Group container.
/// Deliberately zero dependencies so both PulseApp and WidgetKit can import it cleanly.
public struct PulseWidgetQuotaEntry: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let providerName: String
    public let abbreviation: String
    public let poolName: String
    public let windowLabel: String
    public let remainingPercent: Double?
    public let resetsAt: Date?
    public let isStale: Bool

    public init(
        id: String,
        providerName: String,
        abbreviation: String,
        poolName: String,
        windowLabel: String,
        remainingPercent: Double?,
        resetsAt: Date?,
        isStale: Bool
    ) {
        self.id = id
        self.providerName = providerName
        self.abbreviation = abbreviation
        self.poolName = poolName
        self.windowLabel = windowLabel
        self.remainingPercent = remainingPercent
        self.resetsAt = resetsAt
        self.isStale = isStale
    }
}

public struct PulseWidgetSnapshot: Codable, Equatable, Sendable {
    public static let schemaVersion = 1
    public static let recommendedAppGroup = "group.com.pulse.menubar"
    public static let fileName = "pulse-widget-snapshot.json"

    public let version: Int
    public let updatedAt: Date
    public let todayTotalTokens: Int64
    public let todayEstimatedAPIEquivalentUSD: Double
    public let todayHasUnpricedUsage: Bool
    public let quotas: [PulseWidgetQuotaEntry]

    public init(
        updatedAt: Date,
        todayTotalTokens: Int64,
        todayEstimatedAPIEquivalentUSD: Double,
        todayHasUnpricedUsage: Bool,
        quotas: [PulseWidgetQuotaEntry]
    ) {
        self.version = Self.schemaVersion
        self.updatedAt = updatedAt
        self.todayTotalTokens = todayTotalTokens
        self.todayEstimatedAPIEquivalentUSD = todayEstimatedAPIEquivalentUSD
        self.todayHasUnpricedUsage = todayHasUnpricedUsage
        self.quotas = quotas
    }

    public static func defaultURL() -> URL {
        if let groupURL = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: recommendedAppGroup) {
            return groupURL.appendingPathComponent(fileName)
        }
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return appSupport.appendingPathComponent("Pulse/\(fileName)")
    }

    public func writeAtomically(to url: URL = PulseWidgetSnapshot.defaultURL()) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        let data = try enc.encode(self)
        try data.write(to: url, options: .atomic)
    }
}
