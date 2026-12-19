import Foundation
import CryptoKit

// MARK: - Providers

public enum ProviderID: String, CaseIterable, Codable, Identifiable, Sendable {
    case codex
    case antigravity
    case commandCode
    case tokenHarbor
    case deepseek
    case customCredits
    case claude
    case muse
    case gemini
    case doubao

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .codex: "Codex"
        case .antigravity: "Antigravity"
        case .commandCode: "Command Code"
        case .tokenHarbor: "Token Harbor"
        case .deepseek: "DeepSeek"
        case .customCredits: "自定义积分网关"
        case .claude: "Claude Code"
        case .muse: "Muse"
        case .gemini: "Gemini CLI"
        case .doubao: "豆包"
        }
    }

    public var menuBarAbbreviation: String {
        switch self {
        case .codex: "C"
        case .antigravity: "A"
        case .commandCode: "CC"
        case .tokenHarbor: "TH"
        case .deepseek: "DS"
        case .customCredits: "G"
        case .claude: "CL"
        case .muse: "M"
        case .gemini: "GM"
        case .doubao: "DB"
        }
    }

    public var symbolName: String {
        switch self {
        case .codex: "terminal"
        case .antigravity: "sparkles"
        case .commandCode: "chevron.left.forwardslash.chevron.right"
        case .tokenHarbor: "shippingbox"
        case .deepseek: "waveform.path.ecg"
        case .customCredits: "network"
        case .claude: "bubble.left.and.text.bubble.right"
        case .muse: "wand.and.stars"
        case .gemini: "diamond"
        case .doubao: "nosign"
        }
    }

    public var reasoningIncludedInOutput: Bool {
        switch self {
        case .codex, .muse:
            true
        default:
            false
        }
    }

    public var isCoreDefaultTracked: Bool {
        self == .codex || self == .antigravity
    }
}

public enum ProviderHealthStatus: String, Codable, Sendable {
    case normal
    case stale
    case disconnected
    case permissionDenied
    case unsupported

    public var localizedLabel: String {
        switch self {
        case .normal: "正常"
        case .stale: "过期"
        case .disconnected: "未连接"
        case .permissionDenied: "权限不足"
        case .unsupported: "暂不支持"
        }
    }

    public var symbolName: String {
        switch self {
        case .normal: "checkmark.circle.fill"
        case .stale: "exclamationmark.triangle.fill"
        case .disconnected: "link.badge.plus"
        case .permissionDenied: "lock.fill"
        case .unsupported: "slash.circle"
        }
    }
}

// MARK: - Quota Models (strictly separate from usage events)

public struct QuotaWindowSnapshot: Codable, Equatable, Identifiable, Sendable {
    public var id: String { "\(provider.rawValue):\(accountHash):\(poolId):\(windowId)" }

    public let provider: ProviderID
    public let accountHash: String
    public let poolId: String
    public let poolName: String
    public let windowId: String
    public let windowLabel: String
    public let windowMinutes: Int?
    public let remainingPercent: Double?
    public let usedPercent: Double?
    public let resetsAt: Date?
    public let planName: String?
    public let creditsRemaining: Double?
    public let creditsUSD: Double?
    public let resetsAvailableCount: Int?
    public let nextResetExpiry: Date?
    public let sourceKind: String
    public let capturedAt: Date

    public init(
        provider: ProviderID,
        accountHash: String,
        poolId: String,
        poolName: String,
        windowId: String,
        windowLabel: String,
        windowMinutes: Int? = nil,
        remainingPercent: Double? = nil,
        usedPercent: Double? = nil,
        resetsAt: Date? = nil,
        planName: String? = nil,
        creditsRemaining: Double? = nil,
        creditsUSD: Double? = nil,
        resetsAvailableCount: Int? = nil,
        nextResetExpiry: Date? = nil,
        sourceKind: String,
        capturedAt: Date
    ) {
        self.provider = provider
        self.accountHash = accountHash
        self.poolId = poolId
        self.poolName = poolName
        self.windowId = windowId
        self.windowLabel = windowLabel
        self.windowMinutes = windowMinutes
        if let remainingPercent {
            self.remainingPercent = min(max(remainingPercent, 0), 100)
            self.usedPercent = usedPercent.map { min(max($0, 0), 100) } ?? (100 - self.remainingPercent!)
        } else if let usedPercent {
            self.usedPercent = min(max(usedPercent, 0), 100)
            self.remainingPercent = 100 - self.usedPercent!
        } else {
            self.remainingPercent = nil
            self.usedPercent = nil
        }
        self.resetsAt = resetsAt
        self.planName = planName
        self.creditsRemaining = creditsRemaining
        self.creditsUSD = creditsUSD
        self.resetsAvailableCount = resetsAvailableCount
        self.nextResetExpiry = nextResetExpiry
        self.sourceKind = sourceKind
        self.capturedAt = capturedAt
    }

    public var isEmptyPool: Bool {
        remainingPercent == nil && usedPercent == nil && creditsRemaining == nil && creditsUSD == nil
    }
}

public struct ProviderHealthRecord: Codable, Equatable, Sendable {
    public let provider: ProviderID
    public var status: ProviderHealthStatus
    public var sourceLabel: String
    public var lastAttemptAt: Date?
    public var lastSuccessAt: Date?
    public var missedRefreshes: Int
    public var retryAfter: Date?
    public var errorMessage: String?
    public var diagnosticsDetail: String?

    public init(
        provider: ProviderID,
        status: ProviderHealthStatus,
        sourceLabel: String,
        lastAttemptAt: Date? = nil,
        lastSuccessAt: Date? = nil,
        missedRefreshes: Int = 0,
        retryAfter: Date? = nil,
        errorMessage: String? = nil,
        diagnosticsDetail: String? = nil
    ) {
        self.provider = provider
        self.status = status
        self.sourceLabel = sourceLabel
        self.lastAttemptAt = lastAttemptAt
        self.lastSuccessAt = lastSuccessAt
        self.missedRefreshes = missedRefreshes
        self.retryAfter = retryAfter
        self.errorMessage = errorMessage
        self.diagnosticsDetail = diagnosticsDetail
    }
}

public struct ProviderQuotaState: Equatable, Identifiable, Sendable {
    public var id: ProviderID { provider }
    public let provider: ProviderID
    public var health: ProviderHealthRecord
    public var windows: [QuotaWindowSnapshot]

    public init(provider: ProviderID, health: ProviderHealthRecord, windows: [QuotaWindowSnapshot]) {
        self.provider = provider
        self.health = health
        self.windows = windows
    }
}

// MARK: - Usage Events & Aggregation

public struct UsageEvent: Codable, Equatable, Identifiable, Sendable {
    public var id: String { eventId }

    public let eventId: String
    public let provider: ProviderID
    public let accountHash: String
    public let sourceKind: String
    public let sessionId: String
    public let turnId: String?
    public let projectPath: String?
    public let modelId: String
    public let timestamp: Date
    public let localDay: String   // YYYY-MM-DD in local calendar
    public let localHour: Int     // 0...23 in local calendar
    public let inputTokens: Int64
    public let cachedInputTokens: Int64
    public let cacheWriteTokens: Int64
    public let outputTokens: Int64
    public let reasoningOutputTokens: Int64
    public let totalTokens: Int64
    public let reasoningIncludedInOutput: Bool
    public let actualCostUSD: Double?
    public let isAPIBilled: Bool

    public var freshInputTokens: Int64 {
        max(0, inputTokens - cachedInputTokens)
    }

    public init(
        eventId: String,
        provider: ProviderID,
        accountHash: String,
        sourceKind: String,
        sessionId: String,
        turnId: String? = nil,
        projectPath: String? = nil,
        modelId: String,
        timestamp: Date,
        localDay: String,
        localHour: Int,
        inputTokens: Int64,
        cachedInputTokens: Int64,
        cacheWriteTokens: Int64 = 0,
        outputTokens: Int64,
        reasoningOutputTokens: Int64 = 0,
        totalTokens: Int64,
        reasoningIncludedInOutput: Bool = true,
        actualCostUSD: Double? = nil,
        isAPIBilled: Bool = false
    ) {
        self.eventId = eventId
        self.provider = provider
        self.accountHash = accountHash
        self.sourceKind = sourceKind
        self.sessionId = sessionId
        self.turnId = turnId
        self.projectPath = projectPath
        self.modelId = modelId
        self.timestamp = timestamp
        self.localDay = localDay
        self.localHour = localHour
        self.inputTokens = inputTokens
        self.cachedInputTokens = cachedInputTokens
        self.cacheWriteTokens = cacheWriteTokens
        self.outputTokens = outputTokens
        self.reasoningOutputTokens = reasoningOutputTokens
        self.totalTokens = totalTokens
        self.reasoningIncludedInOutput = reasoningIncludedInOutput
        self.actualCostUSD = actualCostUSD
        self.isAPIBilled = isAPIBilled
    }
}

public struct FileCursor: Codable, Equatable, Sendable {
    public let filePath: String
    public let provider: ProviderID
    public let dev: Int64
    public let ino: Int64
    public let byteOffset: Int64
    public let fileSize: Int64
    public let mtimeNs: Int64
    public let hasTUR: Bool
    public let lastTotalIn: Int64
    public let lastTotalCached: Int64
    public let lastTotalOut: Int64
    public let lastTotalReasoning: Int64
    public let lastTotalAll: Int64
    public let lastModel: String?
    public let lastCwd: String?
    public let lastAccountHash: String?
    public let updatedAt: Date

    public init(
        filePath: String,
        provider: ProviderID,
        dev: Int64,
        ino: Int64,
        byteOffset: Int64,
        fileSize: Int64,
        mtimeNs: Int64,
        hasTUR: Bool,
        lastTotalIn: Int64 = 0,
        lastTotalCached: Int64 = 0,
        lastTotalOut: Int64 = 0,
        lastTotalReasoning: Int64 = 0,
        lastTotalAll: Int64 = 0,
        lastModel: String? = nil,
        lastCwd: String? = nil,
        lastAccountHash: String? = nil,
        updatedAt: Date = Date()
    ) {
        self.filePath = filePath
        self.provider = provider
        self.dev = dev
        self.ino = ino
        self.byteOffset = byteOffset
        self.fileSize = fileSize
        self.mtimeNs = mtimeNs
        self.hasTUR = hasTUR
        self.lastTotalIn = lastTotalIn
        self.lastTotalCached = lastTotalCached
        self.lastTotalOut = lastTotalOut
        self.lastTotalReasoning = lastTotalReasoning
        self.lastTotalAll = lastTotalAll
        self.lastModel = lastModel
        self.lastCwd = lastCwd
        self.lastAccountHash = lastAccountHash
        self.updatedAt = updatedAt
    }
}

// MARK: - Pricing & Cost Separation

public struct PricingRule: Codable, Equatable, Identifiable, Sendable {
    public var id: String { "\(isCustom ? "custom:" : "builtin:")\(model):\(effectiveDate)" }
    public let model: String
    public let aliases: [String]
    public let inputPerMTok: Double
    public let outputPerMTok: Double
    public let cacheReadPerMTok: Double
    public let cacheWritePerMTok: Double
    public let longContextThresholdInputTokens: Int64?
    public let longContextInputMultiplier: Double?
    public let longContextOutputMultiplier: Double?
    public let deepSeekPeakOffPeak: Bool?
    public let effectiveDate: String      // YYYY-MM-DD
    public let endDate: String?           // YYYY-MM-DD inclusive
    public let source: String
    public var isCustom: Bool
    public var providerFilter: ProviderID?
    public var customRuleId: String?

    public init(
        model: String,
        aliases: [String] = [],
        inputPerMTok: Double,
        outputPerMTok: Double,
        cacheReadPerMTok: Double,
        cacheWritePerMTok: Double = 0,
        longContextThresholdInputTokens: Int64? = nil,
        longContextInputMultiplier: Double? = nil,
        longContextOutputMultiplier: Double? = nil,
        deepSeekPeakOffPeak: Bool? = nil,
        effectiveDate: String,
        endDate: String? = nil,
        source: String,
        isCustom: Bool = false,
        providerFilter: ProviderID? = nil,
        customRuleId: String? = nil
    ) {
        self.model = model
        self.aliases = aliases
        self.inputPerMTok = inputPerMTok
        self.outputPerMTok = outputPerMTok
        self.cacheReadPerMTok = cacheReadPerMTok
        self.cacheWritePerMTok = cacheWritePerMTok
        self.longContextThresholdInputTokens = longContextThresholdInputTokens
        self.longContextInputMultiplier = longContextInputMultiplier
        self.longContextOutputMultiplier = longContextOutputMultiplier
        self.deepSeekPeakOffPeak = deepSeekPeakOffPeak
        self.effectiveDate = effectiveDate
        self.endDate = endDate
        self.source = source
        self.isCustom = isCustom
        self.providerFilter = providerFilter
        self.customRuleId = customRuleId
    }

    private enum CodingKeys: String, CodingKey {
        case model, aliases, inputPerMTok, outputPerMTok, cacheReadPerMTok, cacheWritePerMTok
        case longContextThresholdInputTokens, longContextInputMultiplier, longContextOutputMultiplier
        case deepSeekPeakOffPeak, effectiveDate, endDate, source
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.model = try c.decode(String.self, forKey: .model)
        self.aliases = try c.decodeIfPresent([String].self, forKey: .aliases) ?? []
        self.inputPerMTok = try c.decode(Double.self, forKey: .inputPerMTok)
        self.outputPerMTok = try c.decode(Double.self, forKey: .outputPerMTok)
        self.cacheReadPerMTok = try c.decode(Double.self, forKey: .cacheReadPerMTok)
        self.cacheWritePerMTok = try c.decodeIfPresent(Double.self, forKey: .cacheWritePerMTok) ?? 0
        self.longContextThresholdInputTokens = try c.decodeIfPresent(Int64.self, forKey: .longContextThresholdInputTokens)
        self.longContextInputMultiplier = try c.decodeIfPresent(Double.self, forKey: .longContextInputMultiplier)
        self.longContextOutputMultiplier = try c.decodeIfPresent(Double.self, forKey: .longContextOutputMultiplier)
        self.deepSeekPeakOffPeak = try c.decodeIfPresent(Bool.self, forKey: .deepSeekPeakOffPeak)
        self.effectiveDate = try c.decode(String.self, forKey: .effectiveDate)
        self.endDate = try c.decodeIfPresent(String.self, forKey: .endDate)
        self.source = try c.decode(String.self, forKey: .source)
        self.isCustom = false
        self.providerFilter = nil
        self.customRuleId = nil
    }
}

public struct CustomPricingRecord: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let provider: ProviderID?
    public let modelPattern: String
    public let inputPerMTok: Double
    public let outputPerMTok: Double
    public let cacheReadPerMTok: Double
    public let cacheWritePerMTok: Double
    public let effectiveDate: String
    public let sourceNote: String
    public let updatedAt: Date

    public init(
        id: String = UUID().uuidString,
        provider: ProviderID? = nil,
        modelPattern: String,
        inputPerMTok: Double,
        outputPerMTok: Double,
        cacheReadPerMTok: Double,
        cacheWritePerMTok: Double = 0,
        effectiveDate: String,
        sourceNote: String,
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.provider = provider
        self.modelPattern = modelPattern
        self.inputPerMTok = max(0, inputPerMTok)
        self.outputPerMTok = max(0, outputPerMTok)
        self.cacheReadPerMTok = max(0, cacheReadPerMTok)
        self.cacheWritePerMTok = max(0, cacheWritePerMTok)
        self.effectiveDate = effectiveDate
        self.sourceNote = sourceNote
        self.updatedAt = updatedAt
    }
}

public struct CostBreakdown: Equatable, Sendable {
    /// Actual billed API spend reported directly by an API provider or imported bill. NEVER includes API-equivalent estimates.
    public let actualAPIBillUSD: Double
    /// Estimated API-equivalent value computed from token counts × list rates (for subscription/local usage comparison).
    public let estimatedAPIEquivalentUSD: Double
    /// Fixed recurring subscription fees in USD equivalent (separate from per-token usage).
    public let fixedSubscriptionMonthlyUSD: Double
    public let totalTokens: Int64
    public let pricedTokens: Int64
    public let unpricedTokens: Int64
    public let unpricedModels: [String]

    public var coverageRatio: Double {
        guard totalTokens > 0 else { return 1.0 }
        return Double(pricedTokens) / Double(totalTokens)
    }

    public var hasUnpricedUsage: Bool {
        unpricedTokens > 0
    }

    public init(
        actualAPIBillUSD: Double,
        estimatedAPIEquivalentUSD: Double,
        fixedSubscriptionMonthlyUSD: Double,
        totalTokens: Int64,
        pricedTokens: Int64,
        unpricedTokens: Int64,
        unpricedModels: [String]
    ) {
        self.actualAPIBillUSD = actualAPIBillUSD
        self.estimatedAPIEquivalentUSD = estimatedAPIEquivalentUSD
        self.fixedSubscriptionMonthlyUSD = fixedSubscriptionMonthlyUSD
        self.totalTokens = totalTokens
        self.pricedTokens = pricedTokens
        self.unpricedTokens = unpricedTokens
        self.unpricedModels = unpricedModels
    }

    public static let empty = CostBreakdown(
        actualAPIBillUSD: 0,
        estimatedAPIEquivalentUSD: 0,
        fixedSubscriptionMonthlyUSD: 0,
        totalTokens: 0,
        pricedTokens: 0,
        unpricedTokens: 0,
        unpricedModels: []
    )
}

// MARK: - Analytics & Grouping

public enum TimeRangePreset: String, CaseIterable, Identifiable, Codable, Sendable {
    case today
    case days7
    case days30
    case custom

    public var id: String { rawValue }

    public var localizedLabel: String {
        switch self {
        case .today: "今日"
        case .days7: "7 天"
        case .days30: "30 天"
        case .custom: "自定义"
        }
    }
}

public enum CurrencyCode: String, CaseIterable, Identifiable, Codable, Sendable {
    case USD, CNY, EUR, GBP, JPY, HKD

    public var id: String { rawValue }

    public var symbol: String {
        switch self {
        case .USD: "$"
        case .CNY: "¥"
        case .EUR: "€"
        case .GBP: "£"
        case .JPY: "JP¥"
        case .HKD: "HK$"
        }
    }

    public var defaultRateFromUSD: Double {
        switch self {
        case .USD: 1.0
        case .CNY: 7.2
        case .EUR: 0.92
        case .GBP: 0.79
        case .JPY: 155.0
        case .HKD: 7.8
        }
    }
}

public struct ProjectGroup: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public var displayName: String
    public var paths: [String]
    public let createdAt: Date

    public init(id: String = UUID().uuidString, displayName: String, paths: [String], createdAt: Date = Date()) {
        self.id = id
        self.displayName = displayName
        self.paths = paths
        self.createdAt = createdAt
    }
}

public struct SubscriptionConfig: Codable, Equatable, Identifiable, Sendable {
    public var id: ProviderID { provider }
    public let provider: ProviderID
    public var planName: String
    public var monthlyAmount: Double
    public var currency: CurrencyCode
    public var billingDay: Int
    public var enabled: Bool

    public init(
        provider: ProviderID,
        planName: String,
        monthlyAmount: Double,
        currency: CurrencyCode = .USD,
        billingDay: Int = 1,
        enabled: Bool = false
    ) {
        self.provider = provider
        self.planName = planName
        self.monthlyAmount = max(0, monthlyAmount)
        self.currency = currency
        self.billingDay = min(max(billingDay, 1), 31)
        self.enabled = enabled
    }
}

public struct TimeBucketSummary: Equatable, Identifiable, Sendable {
    public let id: String        // "YYYY-MM-DD" or "YYYY-MM-DD HH:00"
    public let label: String
    public let startDate: Date
    public let totalTokens: Int64
    public let inputTokens: Int64
    public let cachedInputTokens: Int64
    public let outputTokens: Int64
    public let estimatedAPIEquivalentUSD: Double
    public let unpricedTokens: Int64
    public let eventCount: Int
    public let isHourly: Bool
}

public struct ModelSummary: Equatable, Identifiable, Sendable {
    public var id: String { "\(provider.rawValue):\(modelId)" }
    public let provider: ProviderID
    public let modelId: String
    public let totalTokens: Int64
    public let inputTokens: Int64
    public let cachedInputTokens: Int64
    public let outputTokens: Int64
    public let reasoningTokens: Int64
    public let eventCount: Int
    public let isPriced: Bool
    public let estimatedAPIEquivalentUSD: Double
    public let priceSource: String?
}

public struct ProjectSummary: Equatable, Identifiable, Sendable {
    public let id: String
    public let displayName: String
    public let paths: [String]
    public let isUnclassified: Bool
    public let isGrouped: Bool
    public let totalTokens: Int64
    public let cachedInputTokens: Int64
    public let outputTokens: Int64
    public let eventCount: Int
    public let estimatedAPIEquivalentUSD: Double
}

public struct SessionSummary: Equatable, Identifiable, Sendable {
    public var id: String { "\(provider.rawValue):\(sessionId)" }
    public let provider: ProviderID
    public let sessionId: String
    public let projectDisplayName: String
    public let projectPath: String?
    public let primaryModel: String
    public let lastActive: Date
    public let totalTokens: Int64
    public let eventCount: Int
    public let estimatedAPIEquivalentUSD: Double
}

public struct TodayMenuSummary: Equatable, Sendable {
    public let totalTokens: Int64
    public let estimatedAPIEquivalentUSD: Double
    public let hasUnpricedUsage: Bool
    public let unpricedModels: [String]
    public let eventCount: Int

    public init(
        totalTokens: Int64,
        estimatedAPIEquivalentUSD: Double,
        hasUnpricedUsage: Bool,
        unpricedModels: [String],
        eventCount: Int
    ) {
        self.totalTokens = totalTokens
        self.estimatedAPIEquivalentUSD = estimatedAPIEquivalentUSD
        self.hasUnpricedUsage = hasUnpricedUsage
        self.unpricedModels = unpricedModels
        self.eventCount = eventCount
    }

    public static let empty = TodayMenuSummary(
        totalTokens: 0,
        estimatedAPIEquivalentUSD: 0,
        hasUnpricedUsage: false,
        unpricedModels: [],
        eventCount: 0
    )
}

public struct AnalyticsReport: Equatable, Sendable {
    public let startDate: Date
    public let endDate: Date
    public let isHourly: Bool
    public let buckets: [TimeBucketSummary]
    public let models: [ModelSummary]
    public let projects: [ProjectSummary]
    public let sessions: [SessionSummary]
    public let cost: CostBreakdown
    public let inputTokens: Int64
    public let cachedInputTokens: Int64
    public let outputTokens: Int64
    public let reasoningTokens: Int64
    public let eventCount: Int

    public var cacheHitRate: Double {
        guard inputTokens > 0 else { return 0 }
        return Double(cachedInputTokens) / Double(inputTokens)
    }

    public static let empty = AnalyticsReport(
        startDate: Date(),
        endDate: Date(),
        isHourly: false,
        buckets: [],
        models: [],
        projects: [],
        sessions: [],
        cost: .empty,
        inputTokens: 0,
        cachedInputTokens: 0,
        outputTokens: 0,
        reasoningTokens: 0,
        eventCount: 0
    )
}

// MARK: - Alerts & Network Transparency

public struct AlertsConfig: Codable, Equatable, Sendable {
    public var enabled: Bool
    public var low20Enabled: Bool
    public var low5Enabled: Bool
    public var resetRecoveryEnabled: Bool

    public init(
        enabled: Bool = false,
        low20Enabled: Bool = false,
        low5Enabled: Bool = false,
        resetRecoveryEnabled: Bool = false
    ) {
        self.enabled = enabled
        self.low20Enabled = low20Enabled
        self.low5Enabled = low5Enabled
        self.resetRecoveryEnabled = resetRecoveryEnabled
    }

    public static let defaultOff = AlertsConfig()
}

public struct AlertNotificationPayload: Equatable, Identifiable, Sendable {
    public let id: String
    public let provider: ProviderID
    public let accountHash: String
    public let poolId: String
    public let windowId: String
    public let kind: String
    public let title: String
    public let body: String
}

public struct NetworkEndpointDisclosure: Equatable, Identifiable, Sendable {
    public var id: String { "\(provider.rawValue):\(endpoint)" }
    public let provider: ProviderID
    public let endpoint: String
    public let purpose: String
    public let nature: String     // "官方公开 API" / "内部端点（可选授权）" / "仅本地"
    public let requiresOptIn: Bool

    public init(provider: ProviderID, endpoint: String, purpose: String, nature: String, requiresOptIn: Bool = false) {
        self.provider = provider
        self.endpoint = endpoint
        self.purpose = purpose
        self.nature = nature
        self.requiresOptIn = requiresOptIn
    }
}

// MARK: - Helpers

public enum PulseCrypto {
    public static func anonymousHash(_ raw: String?) -> String {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return "default"
        }
        let digest = SHA256.hash(data: Data(raw.utf8))
        return digest.prefix(8).map { String(format: "%02x", $0) }.joined()
    }
}

public enum PulseDateHelpers {
    public static func localDayString(from date: Date, calendar: Calendar = .current) -> String {
        let comps = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", comps.year ?? 0, comps.month ?? 0, comps.day ?? 0)
    }

    public static func localHour(from date: Date, calendar: Calendar = .current) -> Int {
        calendar.component(.hour, from: date)
    }

    public static func parseISO8601(_ string: String?) -> Date? {
        guard let string else { return nil }
        let bytes = Array(string.utf8)
        guard bytes.count >= 20 else { return nil }
        func digit(_ idx: Int) -> Int? {
            let b = bytes[idx]
            guard b >= 48 && b <= 57 else { return nil }
            return Int(b - 48)
        }
        // Fast zero-allocation parser for "YYYY-MM-DDTHH:MM:SS(.fff)?(Z|±HH:MM)"
        if bytes[4] == 45 && bytes[7] == 45 && (bytes[10] == 84 || bytes[10] == 32) && bytes[13] == 58 && bytes[16] == 58,
           let y1 = digit(0), let y2 = digit(1), let y3 = digit(2), let y4 = digit(3),
           let m1 = digit(5), let m2 = digit(6),
           let d1 = digit(8), let d2 = digit(9),
           let h1 = digit(11), let h2 = digit(12),
           let n1 = digit(14), let n2 = digit(15),
           let s1 = digit(17), let s2 = digit(18) {
            let year = y1 * 1000 + y2 * 100 + y3 * 10 + y4
            let month = m1 * 10 + m2
            let day = d1 * 10 + d2
            let hour = h1 * 10 + h2
            let minute = n1 * 10 + n2
            let second = s1 * 10 + s2
            var idx = 19
            var fracSeconds = 0.0
            if idx < bytes.count && bytes[idx] == 46 { // '.'
                idx += 1
                var place = 0.1
                while idx < bytes.count, let f = digit(idx) {
                    fracSeconds += Double(f) * place
                    place *= 0.1
                    idx += 1
                }
            }
            var tzOffset = 0.0
            if idx < bytes.count {
                if bytes[idx] == 90 || bytes[idx] == 122 { // 'Z' / 'z'
                    tzOffset = 0
                } else if (bytes[idx] == 43 || bytes[idx] == 45) && idx + 5 < bytes.count,
                          let oh1 = digit(idx + 1), let oh2 = digit(idx + 2) {
                    let sign = bytes[idx] == 43 ? 1.0 : -1.0
                    let offH = oh1 * 10 + oh2
                    let offM: Int
                    if bytes[idx + 3] == 58, let om1 = digit(idx + 4), let om2 = digit(idx + 5) {
                        offM = om1 * 10 + om2
                    } else if let om1 = digit(idx + 3), let om2 = digit(idx + 4) {
                        offM = om1 * 10 + om2
                    } else {
                        offM = 0
                    }
                    tzOffset = sign * Double(offH * 3600 + offM * 60)
                }
            }
            // Howard Hinnant days_from_civil (exact UTC epoch days)
            let yAdj = year - (month <= 2 ? 1 : 0)
            let era = (yAdj >= 0 ? yAdj : yAdj - 399) / 400
            let yoe = yAdj - era * 400
            let mp = month + (month > 2 ? -3 : 9)
            let doy = (153 * mp + 2) / 5 + day - 1
            let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
            let days = era * 146_097 + doe - 719_468
            let epoch = Double(days) * 86_400.0 + Double(hour * 3600 + minute * 60 + second) + fracSeconds - tzOffset
            return Date(timeIntervalSince1970: epoch)
        }
        return nil
    }

    public static func dateRange(
        for preset: TimeRangePreset,
        customStart: Date? = nil,
        customEnd: Date? = nil,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> (start: Date, end: Date, isHourly: Bool) {
        let startOfToday = calendar.startOfDay(for: now)
        let endOfToday = calendar.date(byAdding: .day, value: 1, to: startOfToday) ?? now
        switch preset {
        case .today:
            return (startOfToday, endOfToday, true)
        case .days7:
            let start = calendar.date(byAdding: .day, value: -6, to: startOfToday) ?? startOfToday
            return (start, endOfToday, false)
        case .days30:
            let start = calendar.date(byAdding: .day, value: -29, to: startOfToday) ?? startOfToday
            return (start, endOfToday, false)
        case .custom:
            let s = calendar.startOfDay(for: customStart ?? startOfToday)
            let rawEnd = calendar.startOfDay(for: customEnd ?? startOfToday)
            let e = calendar.date(byAdding: .day, value: 1, to: max(s, rawEnd)) ?? endOfToday
            let days = calendar.dateComponents([.day], from: s, to: e).day ?? 1
            return (s, e, days <= 2)
        }
    }

    public static func formatCompactTokens(_ tokens: Int64) -> String {
        let absVal = Double(abs(tokens))
        let sign = tokens < 0 ? "-" : ""
        if absVal >= 1_000_000_000 {
            return String(format: "%@%.2fB", sign, absVal / 1_000_000_000)
        } else if absVal >= 1_000_000 {
            return String(format: "%@%.2fM", sign, absVal / 1_000_000)
        } else if absVal >= 1_000 {
            return String(format: "%@%.1fK", sign, absVal / 1_000)
        }
        return "\(tokens)"
    }

    public static func formatCurrency(_ usd: Double, currency: CurrencyCode = .USD, rateFromUSD: Double? = nil) -> String {
        let rate = rateFromUSD ?? currency.defaultRateFromUSD
        let converted = usd * rate
        if converted > 0 && converted < 0.01 {
            return "<\(currency.symbol)0.01"
        }
        return String(format: "%@%.2f", currency.symbol, converted)
    }

    public static func formatCountdown(until date: Date?, now: Date = Date()) -> String {
        guard let date else { return "未知" }
        let remaining = Int(date.timeIntervalSince(now))
        if remaining <= 0 { return "等待确认" }
        let days = remaining / 86_400
        let hours = (remaining % 86_400) / 3_600
        let minutes = (remaining % 3_600) / 60
        if days > 0 {
            return "\(days)天 \(hours)小时"
        }
        if hours > 0 {
            return "\(hours)小时 \(minutes)分"
        }
        return "\(max(1, minutes))分"
    }

    public static func formatLocalClock(_ date: Date?, now: Date = Date(), calendar: Calendar = .current) -> String {
        guard let date else { return "未知" }
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "zh_Hans_CN")
        fmt.calendar = calendar
        if calendar.isDate(date, inSameDayAs: now) {
            fmt.dateFormat = "HH:mm"
        } else {
            fmt.dateFormat = "MM-dd HH:mm"
        }
        return fmt.string(from: date)
    }
}
