import Darwin
import Foundation

public struct UsageShareDocument: Codable, Sendable {
    public struct SharedWindow: Codable, Sendable {
        public let poolId: String
        public let poolName: String
        public let windowId: String
        public let windowLabel: String
        public let remainingPercent: Double?
        public let usedPercent: Double?
        public let resetsAt: Date?
        public let runsOutAt: Date?
        public let creditsRemaining: Double?
        public let creditsUSD: Double?
        public let resetsAvailableCount: Int?
        /// When the reading was taken, so readers can tell an old value from a live one.
        public let capturedAt: Date?

        public init(
            poolId: String,
            poolName: String,
            windowId: String,
            windowLabel: String,
            remainingPercent: Double?,
            usedPercent: Double?,
            resetsAt: Date?,
            runsOutAt: Date?,
            creditsRemaining: Double?,
            creditsUSD: Double?,
            resetsAvailableCount: Int?,
            capturedAt: Date? = nil
        ) {
            self.capturedAt = capturedAt
            self.poolId = poolId
            self.poolName = poolName
            self.windowId = windowId
            self.windowLabel = windowLabel
            self.remainingPercent = remainingPercent
            self.usedPercent = usedPercent
            self.resetsAt = resetsAt
            self.runsOutAt = runsOutAt
            self.creditsRemaining = creditsRemaining
            self.creditsUSD = creditsUSD
            self.resetsAvailableCount = resetsAvailableCount
        }
    }

    public struct SharedProvider: Codable, Sendable {
        public let id: String
        public let displayName: String
        public let status: String
        public let planName: String?
        public let sourceLabel: String
        public let windows: [SharedWindow]
        public let error: String?

        public init(
            id: String,
            displayName: String,
            status: String,
            planName: String?,
            sourceLabel: String,
            windows: [SharedWindow],
            error: String?
        ) {
            self.id = id
            self.displayName = displayName
            self.status = status
            self.planName = planName
            self.sourceLabel = sourceLabel
            self.windows = windows
            self.error = error
        }
    }

    public let schemaVersion: Int
    public let updatedAt: Date
    public let todayTotalTokens: Int64
    public let todayEstimatedAPIEquivalentUSD: Double
    public let todayCacheSavingsUSD: Double
    /// True when the estimate above leaves out models without a price.
    public let todayHasUnpricedUsage: Bool?
    public let providers: [SharedProvider]

    public init(
        schemaVersion: Int,
        updatedAt: Date,
        todayTotalTokens: Int64,
        todayEstimatedAPIEquivalentUSD: Double,
        todayCacheSavingsUSD: Double,
        todayHasUnpricedUsage: Bool? = nil,
        providers: [SharedProvider]
    ) {
        self.todayHasUnpricedUsage = todayHasUnpricedUsage
        self.schemaVersion = schemaVersion
        self.updatedAt = updatedAt
        self.todayTotalTokens = todayTotalTokens
        self.todayEstimatedAPIEquivalentUSD = todayEstimatedAPIEquivalentUSD
        self.todayCacheSavingsUSD = todayCacheSavingsUSD
        self.providers = providers
    }
}

public enum UsageSharingExporter {
    public static func defaultURL() -> URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return appSupport.appendingPathComponent("Pulse/Shared/usage.json")
    }

    /// Writes `usage.json` atomically with `0600` POSIX permissions (never contains credentials or prompts).
    public static func write(_ document: UsageShareDocument, to url: URL = defaultURL()) throws {
        let dir = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(document)

        let tempURL = dir.appendingPathComponent(".usage-\(UUID().uuidString).tmp")
        let fd = open(tempURL.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else {
            try data.write(to: url, options: .atomic)
            chmod(url.path, 0o600)
            return
        }
        fchmod(fd, 0o600)
        let complete = data.withUnsafeBytes { raw -> Bool in
            guard let base = raw.baseAddress else { return true }
            var written = 0
            while written < raw.count {
                let n = Darwin.write(fd, base.advanced(by: written), raw.count - written)
                if n < 0 && errno == EINTR { continue }
                if n <= 0 { return false }
                written += n
            }
            return fsync(fd) == 0
        }
        close(fd)
        // A full disk must leave the previous file in place, not a truncated one.
        guard complete else {
            unlink(tempURL.path)
            throw CocoaError(.fileWriteOutOfSpace)
        }
        if rename(tempURL.path, url.path) != 0 {
            unlink(tempURL.path)
            throw CocoaError(.fileWriteUnknown)
        }
    }

    public static func remove(at url: URL = defaultURL()) {
        try? FileManager.default.removeItem(at: url)
    }
}
