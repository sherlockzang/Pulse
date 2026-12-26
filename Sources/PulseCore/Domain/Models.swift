import Foundation
import CryptoKit

// MARK: - Providers

public enum ProviderID: String, CaseIterable, Codable, Identifiable, Sendable {
    case codex
    case antigravity
    case deepseek
    case claude
    case gemini
    case opencode
    case commandCode
    case tokenHarbor
    case cursor
    case copilot
    case customCredits
    case muse
    case doubao

    public var id: String { rawValue }

    /// Pay-as-you-go usage still belongs in reports and the Today tab.
    public var showsQuota: Bool { self != .deepseek && self != .doubao }

    /// Whether the tool's logs say when a conversation was compacted, and how many turns it had.
    /// For the others a count of zero means "not recorded".
    public var recordsCompaction: Bool { self == .codex }
    public var recordsTurns: Bool { self == .codex || self == .antigravity || self == .deepseek }

    public var displayName: String {
        switch self {
        case .codex: "Codex"
        case .antigravity: "Antigravity"
        case .deepseek: "DeepSeek"
        case .claude: "Claude Code"
        case .gemini: "Gemini CLI"
        case .opencode: "OpenCode"
        case .commandCode: "Command Code"
        case .tokenHarbor: "Token Harbor"
        case .cursor: "Cursor"
        case .copilot: "GitHub Copilot"
        case .customCredits: L("自定义积分网关")
        case .muse: "Muse"
        case .doubao: L("豆包")
        }
    }

    public var menuBarAbbreviation: String {
        switch self {
        case .codex: "C"
        case .antigravity: "A"
        case .deepseek: "DS"
        case .claude: "CL"
        case .gemini: "GM"
        case .opencode: "OC"
        case .commandCode: "CC"
        case .tokenHarbor: "TH"
        case .cursor: "CR"
        case .copilot: "CP"
        case .customCredits: "G"
        case .muse: "M"
        case .doubao: "DB"
        }
    }

    public var symbolName: String {
        switch self {
        case .codex: "terminal"
        case .antigravity: "sparkles"
        case .deepseek: "waveform.path.ecg"
        case .claude: "bubble.left.and.text.bubble.right"
        case .gemini: "diamond"
        case .opencode: "chevron.left.forwardslash.chevron.right"
        case .commandCode: "apple.terminal"
        case .tokenHarbor: "shippingbox"
        case .cursor: "cursorarrow.rays"
        case .copilot: "person.badge.shield.checkmark"
        case .customCredits: "network"
        case .muse: "wand.and.stars"
        case .doubao: "nosign"
        }
    }

    public var iconAssetName: String {
        switch self {
        case .codex: "provider-codex"
        case .antigravity: "provider-antigravity"
        case .deepseek: "provider-deepseek"
        case .claude: "provider-claude"
        case .gemini: "provider-gemini"
        case .opencode: "provider-opencode"
        case .commandCode: "provider-commandcode"
        case .tokenHarbor: "provider-tokenharbor"
        case .cursor: "provider-cursor"
        case .copilot: "provider-copilot"
        case .customCredits: "provider-custom"
        case .muse: "provider-muse"
        case .doubao: "provider-custom"
        }
    }

    public var reasoningIncludedInOutput: Bool {
        switch self {
        case .codex, .muse, .antigravity:
            true
        default:
            false
        }
    }

    public var isCoreDefaultTracked: Bool {
        self == .codex || self == .antigravity || self == .deepseek
    }
}

public enum MenuBarMetricID: String, CaseIterable, Codable, Identifiable, Sendable {
    case session
    case weekly
    case claudePool
    case claudePoolWeekly
    case argonWeekly
    case sparkSession
    case sparkWeekly
    case sonnet
    case fable
    case credits
    case extraUsage
    case resets
    case todayTokens
    case balance

    public var id: String { rawValue }

    public var compactLabel: String {
        switch self {
        case .session: "S"
        case .weekly: "W"
        case .claudePool: "Cl"
        case .claudePoolWeekly: "ClW"
        case .argonWeekly: "ArW"
        case .sparkSession: "Sp"
        case .sparkWeekly: "SpW"
        case .sonnet: "So"
        case .fable: "F"
        case .credits: "C"
        case .extraUsage: "E"
        case .resets: "R"
        case .todayTokens: "Tok"
        case .balance: "¥/$"
        }
    }

    public var localizedTitle: String {
        switch self {
        case .session: L("5 小时会话")
        case .weekly: L("周额度")
        case .claudePool: L("Claude / GPT 5 小时")
        case .claudePoolWeekly: L("Claude / GPT 周")
        case .argonWeekly: L("Argon 周")
        case .sparkSession: "Spark 5h"
        case .sparkWeekly: L("Spark 周")
        case .sonnet: L("Sonnet 周")
        case .fable: L("Fable 周")
        case .credits: L("积分")
        case .extraUsage: L("超额消费")
        case .resets: L("重置卡")
        case .todayTokens: L("今日 Token")
        case .balance: L("余额")
        }
    }

    public static func selectableMetrics(for provider: ProviderID) -> [MenuBarMetricID] {
        switch provider {
        case .codex: [.session, .weekly, .sparkSession, .sparkWeekly, .credits, .resets, .todayTokens]
        case .antigravity: [.session, .weekly, .claudePool, .claudePoolWeekly, .argonWeekly, .todayTokens]
        case .deepseek: [.todayTokens]
        case .claude: [.session, .weekly, .sonnet, .fable, .extraUsage, .resets, .todayTokens]
        case .gemini: [.session, .weekly, .todayTokens]
        case .opencode: [.todayTokens]
        case .commandCode: [.session, .weekly, .credits, .todayTokens]
        case .tokenHarbor: [.weekly, .session, .credits]
        case .cursor: [.session, .weekly, .extraUsage]
        case .copilot: [.session, .weekly]
        case .customCredits: [.credits, .balance]
        case .muse: [.session, .weekly, .todayTokens]
        case .doubao: []
        }
    }
}

public enum TokenUnitStyle: String, CaseIterable, Identifiable, Codable, Sendable {
    case english = "english"   // K / M / B
    case chinese = "chinese"   // 万 / 亿
    case full = "full"         // 1,234,567

    public var id: String { rawValue }
    public var localizedLabel: String {
        switch self {
        case .english: L("英文 (K/M/B)")
        case .chinese: L("中文 (万/亿)")
        case .full: L("完整数字")
        }
    }
}

public enum AppAppearanceMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case system
    case light
    case dark

    public var id: String { rawValue }
    public var localizedLabel: String {
        switch self {
        case .system: L("跟随系统")
        case .light: L("浅色")
        case .dark: L("深色")
        }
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
        case .normal: L("正常")
        case .stale: L("过期")
        case .disconnected: L("未连接")
        case .permissionDenied: L("权限不足")
        case .unsupported: L("暂不支持")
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

public struct QuotaPace: Equatable, Sendable {
    /// How much of its cycle a quota of more than a day has to show before its pace says anything.
    public static let longMinimum: TimeInterval = 12 * 3600

    public let window: QuotaWindowSnapshot
    public let samples: Int
    public let span: TimeInterval
    public let change: Double
    public var pointsPerHour: Double { change * 3600 / span }
    public func isFresh(at now: Date) -> Bool { window.isCurrent(at: now) }
    /// When the quota runs out if it does so before its reset. This can already have passed since the reading.
    public func exhaustion(at now: Date) -> Date? {
        guard isFresh(at: now), let remaining = window.remainingPercent, let reset = window.resetsAt,
              remaining > 0, pointsPerHour.isFinite, pointsPerHour > 0 else { return nil }
        let end = window.capturedAt.addingTimeInterval(remaining * 3600 / pointsPerHour)
        return end < reset ? end : nil
    }
}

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
    public let startsAt: Date?
    public let billingKind: String?      // "bounded_spend" | "unbounded_spend" | "flex_credit" | "balance"
    public let billingUsed: Double?
    public let billingLimit: Double?
    public let billingCurrency: String?
    public let resetExpirations: [Date]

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
        capturedAt: Date,
        startsAt: Date? = nil,
        billingKind: String? = nil,
        billingUsed: Double? = nil,
        billingLimit: Double? = nil,
        billingCurrency: String? = nil,
        resetExpirations: [Date] = []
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
        if let startsAt {
            self.startsAt = startsAt
        } else if let resetsAt, let windowMinutes, windowMinutes > 0 {
            self.startsAt = resetsAt.addingTimeInterval(-Double(windowMinutes) * 60.0)
        } else {
            self.startsAt = nil
        }
        self.billingKind = billingKind
        self.billingUsed = billingUsed
        self.billingLimit = billingLimit
        self.billingCurrency = billingCurrency
        self.resetExpirations = resetExpirations
    }

    /// Older snapshots store the provider's original pool name. Keep their IDs intact.
    public var displayPoolName: String {
        guard provider == .antigravity else { return poolName }
        switch poolId {
        case "3p": return "Claude / GPT"
        case "gemini": return "Gemini"
        default: return poolName
        }
    }

    fileprivate var presentationOrder: (Int, String, Int, String) {
        let pool: Int = switch (provider, poolId) {
        case (.antigravity, "gemini"), (.codex, "codex"), (.claude, "claude"): 0
        case (.antigravity, "argon"), (.codex, "spark"), (.claude, "sonnet"): 1
        case (.antigravity, "3p"), (.claude, "fable"): 2
        default: 3
        }
        let period: Int = switch windowId {
        case "session": 0
        case "weekly": 1
        default: 2
        }
        return (pool, poolId, period, windowId)
    }

    public var isEmptyPool: Bool {
        !(provider == .customCredits && billingCurrency == "Credit") && remainingPercent == nil && usedPercent == nil && creditsRemaining == nil && creditsUSD == nil && billingUsed == nil
    }

    /// Read within the last 15 minutes, in a cycle that has not ended.
    public func isCurrent(at now: Date) -> Bool {
        let age = now.timeIntervalSince(capturedAt)
        return age >= 0 && age <= 900 && (resetsAt ?? .distantPast) > now
    }

    /// A weekly or monthly quota, as opposed to one of a few hours.
    var lastsOverADay: Bool {
        guard let startsAt, let resetsAt else { return false }
        return resetsAt.timeIntervalSince(startsAt) > 86_400
    }

    /// Even-pace expected fraction used (0...1) at the given moment.
    public func expectedUsedFraction(at now: Date) -> Double? {
        guard let start = startsAt, let end = resetsAt else { return nil }
        let length = end.timeIntervalSince(start)
        guard length > 0 else { return nil }
        let elapsed = now.timeIntervalSince(start)
        return min(max(elapsed / length, 0), 1)
    }

    /// Projected exhaustion time matching `ai-usage-menubar`:
    /// only for windows <= 24h, once >= 10% elapsed, and 0 < usedPercent < 100.
    /// Returns nil when quota lasts past reset.
    public func projectedExhaustion(measuredAt: Date? = nil) -> Date? {
        guard provider != .customCredits else { return nil }
        let measured = measuredAt ?? capturedAt
        guard let start = startsAt,
              let reset = resetsAt,
              let used = usedPercent,
              used > 0, used < 100 else {
            return nil
        }
        let length = reset.timeIntervalSince(start)
        guard length > 0, length <= 86_400 else { return nil }
        let elapsed = measured.timeIntervalSince(start)
        guard elapsed >= length * 0.1 else { return nil }
        let remainingSeconds = ((100.0 - used) * elapsed) / used
        let exhaustion = measured.addingTimeInterval(remainingSeconds)
        return exhaustion < reset ? exhaustion : nil
    }

    public func isAtRisk(measuredAt: Date? = nil, now: Date = Date()) -> Bool {
        guard let reset = resetsAt, now < reset else { return false }
        return projectedExhaustion(measuredAt: measuredAt) != nil
    }

    /// Active banked reset grants filtered against `now`.
    public func activeResets(at now: Date) -> (availableCount: Int, expirations: [Date], nextExpiration: Date?) {
        let base = resetsAvailableCount ?? 0
        guard base > 0 else { return (0, [], nil) }
        if resetExpirations.count > base { return (base, [], nil) }
        if resetExpirations.isEmpty {
            if let exp = nextResetExpiry, exp <= now {
                return (max(0, base - 1), [], nil)
            }
            return (base, nextResetExpiry.map { [$0] } ?? [], nextResetExpiry)
        }
        let activeExps = resetExpirations.filter { $0 > now }.sorted()
        let expiredCount = resetExpirations.count - activeExps.count
        let remaining = max(0, base - expiredCount)
        return (remaining, activeExps, activeExps.first)
    }

    /// Which `MenuBarMetricID` best represents this window.
    public var metricID: MenuBarMetricID {
        let pid = poolId.lowercased()
        let wid = windowId.lowercased()
        if pid.contains("spark") {
            return wid == "weekly" ? .sparkWeekly : .sparkSession
        }
        if provider == .antigravity && (pid == "3p" || pid.contains("claude")) {
            return wid == "weekly" ? .claudePoolWeekly : .claudePool
        }
        if pid.contains("argon") {
            return .argonWeekly
        }
        if pid.contains("sonnet") {
            return .sonnet
        }
        if pid.contains("fable") {
            return .fable
        }
        if wid == "balance" {
            return .balance
        }
        if wid == "weekly" {
            return .weekly
        }
        return .session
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

/// The 5-hour and weekly windows of a tool's main quota, for places with room for one line per tool.
public struct QuotaSummary: Equatable, Sendable {
    public let session: QuotaWindowSnapshot?
    public let weekly: QuotaWindowSnapshot?
}

public struct ProviderQuotaState: Equatable, Identifiable, Sendable {
    public var id: ProviderID { provider }
    public let provider: ProviderID
    public var health: ProviderHealthRecord
    public var windows: [QuotaWindowSnapshot]

    /// Independent of capture order and of the lexical order of IDs such as "3p".
    public var displayWindows: [QuotaWindowSnapshot] {
        guard provider.showsQuota else { return [] }
        return windows.filter { !$0.isEmptyPool }.sorted { $0.presentationOrder < $1.presentationOrder }
    }

    /// The main quota in one line, or `nil` when neither percentage is known. The limit of a single model,
    /// such as Sonnet or Spark, never stands in for the tool's own.
    public func summaryWindows(antigravityPool: String) -> QuotaSummary? {
        let known = displayWindows.filter { $0.remainingPercent != nil }
        let pool = switch provider {
        case .codex: "codex"
        case .claude: "claude"
        case .antigravity: antigravityPool
        default: known.first?.poolId
        }
        // A credit gateway calls its daily budget "session".
        let session = provider == .customCredits ? nil : known.first { $0.poolId == pool && $0.windowId == "session" }
        let weekly = known.first { $0.poolId == pool && $0.windowId == "weekly" }
        return session == nil && weekly == nil ? nil : QuotaSummary(session: session, weekly: weekly)
    }

    /// A single account-level balance; never add the same cards across two periods.
    public var resetCardWindow: QuotaWindowSnapshot? {
        windows.first { ($0.provider != .codex || $0.poolId == "codex") && $0.resetsAvailableCount != nil }
    }

    public init(provider: ProviderID, health: ProviderHealthRecord, windows: [QuotaWindowSnapshot]) {
        self.provider = provider
        self.health = health
        // Keep history on disk, but never combine the session from one login with
        // another login's weekly limit, plan, or reset. Make ties deterministic.
        let eligible = windows.filter { $0.provider == provider }.sorted {
            if $0.capturedAt != $1.capturedAt { return $0.capturedAt > $1.capturedAt }
            return $0.id < $1.id
        }
        let account = (eligible.first { !$0.isEmptyPool } ?? eligible.first)?.accountHash
        var seen = Set<String>()
        self.windows = eligible.filter { $0.accountHash == account && seen.insert($0.id).inserted }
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
    public internal(set) var localDay: String   // YYYY-MM-DD in local calendar
    public internal(set) var localHour: Int     // 0...23 in local calendar
    public let inputTokens: Int64
    public let cachedInputTokens: Int64
    public let cacheWriteTokens: Int64
    public let outputTokens: Int64
    public let reasoningOutputTokens: Int64
    public let totalTokens: Int64
    public let reasoningIncludedInOutput: Bool
    /// Everything the model produced. Tools differ on whether their output figure already holds the reasoning.
    public var generatedTokens: Int64 { reasoningIncludedInOutput ? outputTokens : outputTokens + reasoningOutputTokens }
    public let actualCostUSD: Double?
    public let isAPIBilled: Bool
    public let cacheWrite1hTokens: Int64
    public let reasoningEffort: String?
    public let serviceTier: String?
    public let compactionCount: Int
    public let turnCount: Int
    public let ttftMs: Int?
    public let generationMs: Int?

    /// Uncached (fresh) input tokens.
    /// Invariant: `inputTokens = fresh + cachedInputTokens + cacheWriteTokens` (fixes prior cacheWrite double-billing).
    public var freshInputTokens: Int64 {
        max(0, inputTokens - cachedInputTokens - cacheWriteTokens)
    }

    public var cacheWrite5mTokens: Int64 {
        max(0, cacheWriteTokens - cacheWrite1hTokens)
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
        isAPIBilled: Bool = false,
        cacheWrite1hTokens: Int64 = 0,
        reasoningEffort: String? = nil,
        serviceTier: String? = nil,
        compactionCount: Int = 0,
        turnCount: Int = 0,
        ttftMs: Int? = nil,
        generationMs: Int? = nil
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
        self.cacheWrite1hTokens = cacheWrite1hTokens
        self.reasoningEffort = reasoningEffort
        self.serviceTier = serviceTier
        self.compactionCount = compactionCount
        self.turnCount = turnCount
        self.ttftMs = ttftMs
        self.generationMs = generationMs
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
    /// Opaque parser context, so an appended log continues exactly where the last read stopped.
    public let resumeState: String?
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
        resumeState: String? = nil,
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
        self.resumeState = resumeState
        self.updatedAt = updatedAt
    }
}

// MARK: - Pricing & Cost Separation

/// The one place that turns an estimate into text. An amount that leaves usage out is a lower bound ("≥"),
/// and usage without any known price has no amount at all.
public enum EstimateText {
    public static var unpriced: String { L("未定价") }
    public static func label(usd: Double, unpricedTokens: Int64, totalTokens: Int64,
                             currency: CurrencyCode, rate: Double?) -> String {
        if unpricedTokens > 0 && unpricedTokens >= totalTokens { return unpriced }
        return (unpricedTokens > 0 ? "≥" : "") + PulseDateHelpers.formatCurrency(usd, currency: currency, rateFromUSD: rate)
    }
}

public struct PricingRule: Codable, Equatable, Identifiable, Sendable {
    public var id: String { "\(isCustom ? "custom:" : "builtin:")\(model):\(effectiveDate)" }
    public let model: String
    public let aliases: [String]
    public let inputPerMTok: Double
    public let outputPerMTok: Double
    public let cacheReadPerMTok: Double
    public let cacheWritePerMTok: Double
    public let cacheWrite5mPerMTok: Double?
    public let cacheWrite1hPerMTok: Double?
    public internal(set) var longContextThresholdInputTokens: Int64?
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
        cacheWrite5mPerMTok: Double? = nil,
        cacheWrite1hPerMTok: Double? = nil,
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
        self.cacheWrite5mPerMTok = cacheWrite5mPerMTok
        self.cacheWrite1hPerMTok = cacheWrite1hPerMTok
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
        case cacheWrite5mPerMTok, cacheWrite1hPerMTok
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
        self.cacheWrite5mPerMTok = try c.decodeIfPresent(Double.self, forKey: .cacheWrite5mPerMTok)
        self.cacheWrite1hPerMTok = try c.decodeIfPresent(Double.self, forKey: .cacheWrite1hPerMTok)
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
    /// Estimated USD saved thanks to prompt caching (`cached * (inputRate - cacheReadRate) / 1M`).
    public let cacheSavingsUSD: Double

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
        unpricedModels: [String],
        cacheSavingsUSD: Double = 0
    ) {
        self.actualAPIBillUSD = actualAPIBillUSD
        self.estimatedAPIEquivalentUSD = estimatedAPIEquivalentUSD
        self.fixedSubscriptionMonthlyUSD = fixedSubscriptionMonthlyUSD
        self.totalTokens = totalTokens
        self.pricedTokens = pricedTokens
        self.unpricedTokens = unpricedTokens
        self.unpricedModels = unpricedModels
        self.cacheSavingsUSD = cacheSavingsUSD
    }

    public static let empty = CostBreakdown(
        actualAPIBillUSD: 0,
        estimatedAPIEquivalentUSD: 0,
        fixedSubscriptionMonthlyUSD: 0,
        totalTokens: 0,
        pricedTokens: 0,
        unpricedTokens: 0,
        unpricedModels: [],
        cacheSavingsUSD: 0
    )
}

// MARK: - Analytics & Grouping

public enum TimeRangePreset: String, CaseIterable, Identifiable, Codable, Sendable {
    case today
    case hours24
    case days7
    case days30
    case days90
    case all
    case custom

    public var id: String { rawValue }

    public var localizedLabel: String {
        switch self {
        case .today: L("今日")
        case .hours24: "24h"
        case .days7: L("7 天")
        case .days30: L("30 天")
        case .days90: L("90 天")
        case .all: L("全部")
        case .custom: L("自定义")
        }
    }
}

public enum CurrencyCode: String, CaseIterable, Identifiable, Codable, Sendable {
    case USD, CNY, EUR, GBP, JPY, HKD, TWD, KRW, SGD

    public var id: String { rawValue }

    public var symbol: String {
        switch self {
        case .USD: "$"
        case .CNY: "¥"
        case .EUR: "€"
        case .GBP: "£"
        case .JPY: "JP¥"
        case .HKD: "HK$"
        case .TWD: "NT$"
        case .KRW: "₩"
        case .SGD: "S$"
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
        case .TWD: 32.0
        case .KRW: 1380.0
        case .SGD: 1.34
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

public struct StackedBucketSegment: Equatable, Identifiable, Sendable {
    public var id: String { "\(bucketId):\(seriesKey)" }
    public let bucketId: String
    public let bucketLabel: String
    public let seriesKey: String
    public let tokens: Int64

    public init(bucketId: String, bucketLabel: String, seriesKey: String, tokens: Int64) {
        self.bucketId = bucketId
        self.bucketLabel = bucketLabel
        self.seriesKey = seriesKey
        self.tokens = tokens
    }
}

public struct DailyHeatmapCell: Equatable, Identifiable, Sendable {
    public var id: String { day }
    public let day: String // YYYY-MM-DD
    public let date: Date
    public let totalTokens: Int64
    public let estimatedUSD: Double
    public let eventCount: Int
    public let providerTotals: [ProviderID: Int64]
    public let level: Int // 0..4

    public init(day: String, date: Date, totalTokens: Int64, estimatedUSD: Double = 0, eventCount: Int = 0, providerTotals: [ProviderID: Int64] = [:], level: Int = 0) {
        self.day = day
        self.date = date
        self.totalTokens = totalTokens
        self.estimatedUSD = estimatedUSD
        self.eventCount = eventCount
        self.providerTotals = providerTotals
        self.level = level
    }
}

public enum ModelCompany: String, CaseIterable, Identifiable, Sendable, Hashable {
    case openai
    case google
    case anthropic
    case deepseek
    case xai
    case meta
    case zai
    case other

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .openai: "OpenAI"
        case .google: "Google"
        case .anthropic: "Anthropic"
        case .deepseek: "DeepSeek"
        case .xai: "xAI"
        case .meta: "Meta"
        case .zai: "Z.ai"
        case .other: L("其他")
        }
    }

    public static func resolve(modelId: String, fallbackProvider: ProviderID) -> ModelCompany {
        let m = modelId.lowercased()
        if m.contains("claude") || m.contains("opus") || m.contains("sonnet") || m.contains("haiku") || m.contains("anthropic") {
            return .anthropic
        }
        if m.contains("gemini") || m.contains("helium") || m.contains("neon") || m.contains("hydrogen") || m.contains("carbon") || m.contains("argon") || m.contains("gemma") || m.contains("google") {
            return .google
        }
        if m.contains("gpt") || m.contains("o1-") || m.contains("o3") || m.contains("o4") || m.contains("codex") || m.contains("chatgpt") || m.contains("openai") {
            return .openai
        }
        if m.contains("deepseek") || m.contains("dsh") {
            return .deepseek
        }
        if m.contains("grok") || m.contains("xai") {
            return .xai
        }
        if m.contains("llama") || m.contains("meta") || m.contains("muse") {
            return .meta
        }
        if m.contains("glm") || m.contains("zai") || m.contains("zhipu") {
            return .zai
        }
        switch fallbackProvider {
        case .codex: return .openai
        case .gemini, .antigravity: return .google
        case .claude: return .anthropic
        case .deepseek: return .deepseek
        case .muse: return .meta
        default: return .other
        }
    }
}

public struct CompanyShareSummary: Equatable, Identifiable, Sendable {
    public var id: ModelCompany { company }
    public let company: ModelCompany
    public let totalTokens: Int64
    public let freshInputTokens: Int64
    public let cachedInputTokens: Int64
    public let cacheWriteTokens: Int64
    public let outputTokens: Int64
    public let reasoningTokens: Int64
    public let estimatedUSD: Double
    public let cacheSavingsUSD: Double
    public let eventCount: Int
    public let share: Double
    public let models: [ModelSummary]
    public let hasUnpricedModels: Bool
    public var unpricedTokens: Int64 { models.reduce(0) { $0 + $1.unpricedTokens } }
    public func costLabel(currency: CurrencyCode, rate: Double?) -> String {
        EstimateText.label(usd: estimatedUSD, unpricedTokens: unpricedTokens, totalTokens: totalTokens, currency: currency, rate: rate)
    }

    public var cacheHitRate: Double {
        let inp = freshInputTokens + cachedInputTokens + cacheWriteTokens
        guard inp > 0 else { return 0 }
        return Double(cachedInputTokens) / Double(inp)
    }

    public init(
        company: ModelCompany,
        totalTokens: Int64,
        freshInputTokens: Int64,
        cachedInputTokens: Int64,
        cacheWriteTokens: Int64,
        outputTokens: Int64,
        reasoningTokens: Int64,
        estimatedUSD: Double,
        cacheSavingsUSD: Double,
        eventCount: Int,
        share: Double,
        models: [ModelSummary],
        hasUnpricedModels: Bool
    ) {
        self.company = company
        self.totalTokens = totalTokens
        self.freshInputTokens = freshInputTokens
        self.cachedInputTokens = cachedInputTokens
        self.cacheWriteTokens = cacheWriteTokens
        self.outputTokens = outputTokens
        self.reasoningTokens = reasoningTokens
        self.estimatedUSD = estimatedUSD
        self.cacheSavingsUSD = cacheSavingsUSD
        self.eventCount = eventCount
        self.share = share
        self.models = models
        self.hasUnpricedModels = hasUnpricedModels
    }
}

public struct ProviderShareSummary: Equatable, Identifiable, Sendable {
    public var id: ProviderID { provider }
    public let provider: ProviderID
    public let totalTokens: Int64
    public let estimatedUSD: Double
    public let eventCount: Int
    public let share: Double

    public init(provider: ProviderID, totalTokens: Int64, estimatedUSD: Double, eventCount: Int, share: Double) {
        self.provider = provider
        self.totalTokens = totalTokens
        self.estimatedUSD = estimatedUSD
        self.eventCount = eventCount
        self.share = share
    }
}

public struct ModelEffortSummary: Equatable, Identifiable, Sendable {
    public var id: String { "\(provider.rawValue):\(modelId):\(effort)" }
    public let provider: ProviderID
    public let modelId: String
    public let effort: String
    public let sessions: Int
    public let projects: Int
    public let totalTokens: Int64
    public let avgPerSession: Int64
    public let p50Tokens: Int64
    public let p90Tokens: Int64
    public let maxTokens: Int64
    public let freshInputTokens: Int64
    public let cachedInputTokens: Int64
    public let outputTokens: Int64
    public let reasoningTokens: Int64
    public let estimatedUSD: Double
    public let costPerSessionUSD: Double
    public var unpricedTokens: Int64 = 0
    public func costPerSessionLabel(currency: CurrencyCode, rate: Double?) -> String {
        EstimateText.label(usd: costPerSessionUSD, unpricedTokens: unpricedTokens, totalTokens: totalTokens, currency: currency, rate: rate)
    }
}

public enum CompactionRiskLevel: String, Sendable {
    case frequent
    case longRunning
    case wellSplit
    case healthy

    public var localizedLabel: String {
        switch self {
        case .frequent: L("高频压缩")
        case .longRunning: L("超长会话")
        case .wellSplit: L("会话较短")
        case .healthy: L("正常")
        }
    }

    public var needsAttention: Bool { self == .frequent || self == .longRunning }

    public var recommendation: String {
        switch self {
        case .frequent: L("平均每两个会话至少压缩一次上下文。把大任务拆成独立的短会话，可以减少重复发送上下文。")
        case .longRunning: L("平均每个会话 30 轮以上。在阶段结束时总结要点、另开会话，可以减少重复发送上下文。")
        case .wellSplit: L("会话较短，没有触发上下文压缩。")
        case .healthy: L("没有发现频繁压缩或超长会话。")
        }
    }
}

public struct ProjectHabitSummary: Equatable, Identifiable, Sendable {
    public let id: String
    public let displayName: String
    public let sessions: Int
    public let turns: Int
    public let totalTokens: Int64
    public let avgTurnsPerSession: Double
    public let compactionCount: Int
    public let compactionRate: Double
    /// Sessions from tools that write compactions to their logs. Zero means unknown, not "never compacted".
    public let compactionSessions: Int
    /// Sessions from tools that record turns.
    public let turnSessions: Int
    public let riskLevel: CompactionRiskLevel
}

public struct SubscriptionROISummary: Equatable, Identifiable, Sendable {
    public var id: ProviderID { provider }
    public let provider: ProviderID
    public let planName: String
    public let monthlyFeeUSD: Double
    public let cycleStart: Date
    public let cycleEnd: Date
    public let daysRemaining: Int
    public let cycleProgress: Double
    public let cycleAPIEquivalentUSD: Double
    public let roiMultiplier: Double
    public let savedUSD: Double // positive = saved vs API; negative = unused vs fee
}

public struct CircadianPeriodSummary: Equatable, Identifiable, Sendable {
    public let id: String
    public let label: String
    public let rangeText: String
    public let tokens: Int64
    public let share: Double
}

public struct SessionPerfSummary: Equatable, Sendable {
    public let timedEventCount: Int
    public let avgTTFTMs: Double?
    public let medianTTFTMs: Double?
    public let avgTokensPerSec: Double?
    public let medianTokensPerSec: Double?

    public static let empty = SessionPerfSummary(timedEventCount: 0, avgTTFTMs: nil, medianTTFTMs: nil, avgTokensPerSec: nil, medianTokensPerSec: nil)
}

public enum UpstreamServiceHealth: String, Codable, Sendable {
    case operational
    case degraded
    case outage
    case maintenance
    case unknown

    public var localizedLabel: String {
        switch self {
        case .operational: L("正常")
        case .degraded: L("性能降级")
        case .outage: L("服务中断")
        case .maintenance: L("维护中")
        case .unknown: L("未知")
        }
    }
}

public struct ProviderServiceStatus: Equatable, Identifiable, Sendable {
    public var id: String { serviceKey }
    public let serviceKey: String
    public let displayName: String
    public let status: UpstreamServiceHealth
    public let incidentTitle: String?
    public let statusPageURL: String
    public let checkedAt: Date

    public init(serviceKey: String, displayName: String, status: UpstreamServiceHealth, incidentTitle: String? = nil, statusPageURL: String, checkedAt: Date = Date()) {
        self.serviceKey = serviceKey
        self.displayName = displayName
        self.status = status
        self.incidentTitle = incidentTitle
        self.statusPageURL = statusPageURL
        self.checkedAt = checkedAt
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
    public let cacheWriteTokens: Int64
    public let reasoningTokens: Int64
    public let freshInputTokens: Int64

    public init(
        id: String,
        label: String,
        startDate: Date,
        totalTokens: Int64,
        inputTokens: Int64,
        cachedInputTokens: Int64,
        outputTokens: Int64,
        estimatedAPIEquivalentUSD: Double,
        unpricedTokens: Int64,
        eventCount: Int,
        isHourly: Bool,
        cacheWriteTokens: Int64 = 0,
        reasoningTokens: Int64 = 0,
        freshInputTokens: Int64 = 0
    ) {
        self.id = id
        self.label = label
        self.startDate = startDate
        self.totalTokens = totalTokens
        self.inputTokens = inputTokens
        self.cachedInputTokens = cachedInputTokens
        self.outputTokens = outputTokens
        self.estimatedAPIEquivalentUSD = estimatedAPIEquivalentUSD
        self.unpricedTokens = unpricedTokens
        self.eventCount = eventCount
        self.isHourly = isHourly
        self.cacheWriteTokens = cacheWriteTokens
        self.reasoningTokens = reasoningTokens
        self.freshInputTokens = freshInputTokens > 0 ? freshInputTokens : max(0, inputTokens - cachedInputTokens - cacheWriteTokens)
    }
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
    public let sessionCount: Int
    public let cacheWriteTokens: Int64
    public let cacheSavingsUSD: Double
    public let unpricedTokens: Int64
    public func costLabel(currency: CurrencyCode, rate: Double?) -> String {
        EstimateText.label(usd: estimatedAPIEquivalentUSD, unpricedTokens: unpricedTokens, totalTokens: totalTokens, currency: currency, rate: rate)
    }

    public init(
        provider: ProviderID,
        modelId: String,
        totalTokens: Int64,
        inputTokens: Int64,
        cachedInputTokens: Int64,
        outputTokens: Int64,
        reasoningTokens: Int64,
        eventCount: Int,
        isPriced: Bool,
        estimatedAPIEquivalentUSD: Double,
        priceSource: String?,
        sessionCount: Int = 0,
        cacheWriteTokens: Int64 = 0,
        cacheSavingsUSD: Double = 0,
        unpricedTokens: Int64? = nil
    ) {
        self.provider = provider
        self.modelId = modelId
        self.totalTokens = totalTokens
        self.inputTokens = inputTokens
        self.cachedInputTokens = cachedInputTokens
        self.outputTokens = outputTokens
        self.reasoningTokens = reasoningTokens
        self.eventCount = eventCount
        self.isPriced = isPriced
        self.estimatedAPIEquivalentUSD = estimatedAPIEquivalentUSD
        self.priceSource = priceSource
        self.sessionCount = sessionCount
        self.cacheWriteTokens = cacheWriteTokens
        self.cacheSavingsUSD = cacheSavingsUSD
        self.unpricedTokens = unpricedTokens ?? (isPriced ? 0 : totalTokens)
    }
}

extension Sequence where Element == ModelSummary {
    public func costLabel(currency: CurrencyCode, rate: Double?) -> String {
        let sums = reduce(into: (usd: 0.0, unpriced: Int64(0), total: Int64(0))) {
            $0.usd += $1.estimatedAPIEquivalentUSD
            $0.unpriced += $1.unpricedTokens
            $0.total += $1.totalTokens
        }
        return EstimateText.label(usd: sums.usd, unpricedTokens: sums.unpriced, totalTokens: sums.total, currency: currency, rate: rate)
    }
}

/// A selector only needs an identity and a label. It should never carry stale usage totals.
public struct ProjectChoice: Equatable, Identifiable, Sendable {
    public let id: String
    public let displayName: String
    public var menuLabel: String {
        id.hasPrefix("path:") ? String(id.dropFirst("path:".count)) : displayName
    }
    init(id: String, displayName: String) {
        self.id = id
        self.displayName = displayName
    }
}

public struct ProjectSummary: Equatable, Identifiable, Sendable {
    public var choice: ProjectChoice { ProjectChoice(id: id, displayName: displayName) }
    public let unpricedEvents: Int
    public func costLabel(currency: CurrencyCode, rate: Double?) -> String {
        guard unpricedEvents < eventCount else { return L("未定价") }
        return (unpricedEvents > 0 ? "≥" : "") + PulseDateHelpers.formatCurrency(estimatedAPIEquivalentUSD, currency: currency, rateFromUSD: rate)
    }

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
    public let freshInputTokens: Int64
    public let cacheWriteTokens: Int64
    public let reasoningTokens: Int64
    public let sessionCount: Int
    public let activeDays: Int

    public init(
        id: String,
        displayName: String,
        paths: [String],
        isUnclassified: Bool,
        isGrouped: Bool,
        totalTokens: Int64,
        cachedInputTokens: Int64,
        outputTokens: Int64,
        eventCount: Int,
        estimatedAPIEquivalentUSD: Double,
        freshInputTokens: Int64 = 0,
        cacheWriteTokens: Int64 = 0,
        reasoningTokens: Int64 = 0,
        sessionCount: Int = 0,
        activeDays: Int = 0,
        unpricedEvents: Int = 0
    ) {
        self.unpricedEvents = unpricedEvents
        self.id = id
        self.displayName = displayName
        self.paths = paths
        self.isUnclassified = isUnclassified
        self.isGrouped = isGrouped
        self.totalTokens = totalTokens
        self.cachedInputTokens = cachedInputTokens
        self.outputTokens = outputTokens
        self.eventCount = eventCount
        self.estimatedAPIEquivalentUSD = estimatedAPIEquivalentUSD
        self.freshInputTokens = freshInputTokens
        self.cacheWriteTokens = cacheWriteTokens
        self.reasoningTokens = reasoningTokens
        self.sessionCount = sessionCount
        self.activeDays = activeDays
    }
}

public struct SessionModelShare: Equatable, Identifiable, Sendable {
    public var id: String { modelId }
    public let modelId: String
    public let use: ModelUse
    public let share: Double
    public var tokens: Int64 { use.tokens }

    public init(modelId: String, use: ModelUse, share: Double) {
        self.modelId = modelId
        self.use = use
        self.share = share
    }

    public func costLabel(currency: CurrencyCode, rate: Double?) -> String { use.costLabel(currency: currency, rate: rate) }
}

public struct SessionSummary: Equatable, Identifiable, Sendable {
    public var id: String { "\(provider.rawValue):\(sessionId)" }
    public let provider: ProviderID
    public let sessionId: String
    public let projectDisplayName: String
    public let projectPath: String?
    /// Whether the name above is the one the user gave a project group.
    public let isGrouped: Bool
    public let primaryModel: String
    public let firstActive: Date
    public let lastActive: Date
    public let totalTokens: Int64
    public let freshInputTokens: Int64
    public let cachedInputTokens: Int64
    public let cacheWriteTokens: Int64
    public let outputTokens: Int64
    public let reasoningTokens: Int64
    public let eventCount: Int
    public let turnCount: Int
    public let compactionCount: Int
    public let estimatedAPIEquivalentUSD: Double
    public let cacheSavingsUSD: Double
    public let avgTTFTMs: Double?
    public let avgTokensPerSec: Double?
    public let modelsUsed: [SessionModelShare]
    public let unpricedTokens: Int64
    public func costLabel(currency: CurrencyCode, rate: Double?) -> String {
        EstimateText.label(usd: estimatedAPIEquivalentUSD, unpricedTokens: unpricedTokens, totalTokens: totalTokens, currency: currency, rate: rate)
    }

    public var cacheHitRate: Double {
        let denom = freshInputTokens + cachedInputTokens + cacheWriteTokens
        guard denom > 0 else { return 0 }
        return Double(cachedInputTokens) / Double(denom)
    }

    public init(
        provider: ProviderID,
        sessionId: String,
        projectDisplayName: String,
        projectPath: String?,
        isGrouped: Bool = false,
        primaryModel: String,
        lastActive: Date,
        totalTokens: Int64,
        eventCount: Int,
        estimatedAPIEquivalentUSD: Double,
        avgTTFTMs: Double? = nil,
        avgTokensPerSec: Double? = nil,
        firstActive: Date? = nil,
        freshInputTokens: Int64 = 0,
        cachedInputTokens: Int64 = 0,
        cacheWriteTokens: Int64 = 0,
        outputTokens: Int64 = 0,
        reasoningTokens: Int64 = 0,
        cacheSavingsUSD: Double = 0,
        turnCount: Int = 0,
        compactionCount: Int = 0,
        unpricedTokens: Int64 = 0,
        modelsUsed: [SessionModelShare] = []
    ) {
        self.provider = provider
        self.sessionId = sessionId
        self.projectDisplayName = projectDisplayName
        self.projectPath = projectPath
        self.isGrouped = isGrouped
        self.primaryModel = primaryModel
        self.firstActive = firstActive ?? lastActive
        self.lastActive = lastActive
        self.totalTokens = totalTokens
        self.freshInputTokens = freshInputTokens
        self.cachedInputTokens = cachedInputTokens
        self.cacheWriteTokens = cacheWriteTokens
        self.outputTokens = outputTokens
        self.reasoningTokens = reasoningTokens
        self.eventCount = eventCount
        self.turnCount = turnCount
        self.compactionCount = compactionCount
        self.estimatedAPIEquivalentUSD = estimatedAPIEquivalentUSD
        self.cacheSavingsUSD = cacheSavingsUSD
        self.avgTTFTMs = avgTTFTMs
        self.avgTokensPerSec = avgTokensPerSec
        self.modelsUsed = modelsUsed
        self.unpricedTokens = unpricedTokens
    }
}

public struct ProviderTodaySummary: Equatable, Sendable {
    public let totalTokens: Int64
    public let estimatedUSD: Double
    public let cachedInputTokens: Int64
    public let inputTokens: Int64
    public let topModel: String?
    public let eventCount: Int
    public let unpricedEvents: Int

    public var cacheHitRate: Double {
        guard inputTokens > 0 else { return 0 }
        return Double(cachedInputTokens) / Double(inputTokens)
    }

    public init(
        totalTokens: Int64,
        estimatedUSD: Double,
        cachedInputTokens: Int64,
        inputTokens: Int64,
        topModel: String? = nil,
        eventCount: Int = 0,
        unpricedEvents: Int = 0
    ) {
        self.totalTokens = totalTokens
        self.estimatedUSD = estimatedUSD
        self.cachedInputTokens = cachedInputTokens
        self.inputTokens = inputTokens
        self.topModel = topModel
        self.eventCount = eventCount
        self.unpricedEvents = unpricedEvents
    }
}

public struct TodayMenuSummary: Equatable, Sendable {
    public let totalTokens: Int64
    public let estimatedAPIEquivalentUSD: Double
    public let hasUnpricedUsage: Bool
    public let unpricedModels: [String]
    public let eventCount: Int
    public let byProvider: [ProviderID: ProviderTodaySummary]
    public let cacheSavingsUSD: Double
    /// Tokens per clock hour, midnight first.
    public let hourly: [Int64]
    public let topModels: [TopModelRank]

    public init(
        totalTokens: Int64,
        estimatedAPIEquivalentUSD: Double,
        hasUnpricedUsage: Bool,
        unpricedModels: [String],
        eventCount: Int,
        byProvider: [ProviderID: ProviderTodaySummary] = [:],
        cacheSavingsUSD: Double = 0,
        hourly: [Int64] = [],
        topModels: [TopModelRank] = []
    ) {
        self.hourly = hourly
        self.topModels = topModels
        self.totalTokens = totalTokens
        self.estimatedAPIEquivalentUSD = estimatedAPIEquivalentUSD
        self.hasUnpricedUsage = hasUnpricedUsage
        self.unpricedModels = unpricedModels
        self.eventCount = eventCount
        self.byProvider = byProvider
        self.cacheSavingsUSD = cacheSavingsUSD
    }

    public static let empty = TodayMenuSummary(
        totalTokens: 0,
        estimatedAPIEquivalentUSD: 0,
        hasUnpricedUsage: false,
        unpricedModels: [],
        eventCount: 0,
        byProvider: [:],
        cacheSavingsUSD: 0
    )
}

public struct TopModelRank: Equatable, Identifiable, Sendable {
    public var id: String { modelId }
    public let modelId: String
    public let totalTokens: Int64
    public let share: Double

    public init(modelId: String, totalTokens: Int64, share: Double) {
        self.modelId = modelId
        self.totalTokens = totalTokens
        self.share = share
    }
}

public struct LifetimeOverviewStats: Equatable, Sendable {
    public let tokens7d: Int64
    public let tokens30d: Int64
    public let allTimeTokens: Int64
    public let avgDailyTokens: Int64
    public let totalEvents: Int
    public let totalSessions: Int
    public let firstUsedDay: String?
    public let activeDays: Int
    public let topModels: [TopModelRank]

    /// Every model ever used, most used first. Charts take their colours from this order.
    public var modelRanking: [String] = []

    public static let empty = LifetimeOverviewStats(
        tokens7d: 0,
        tokens30d: 0,
        allTimeTokens: 0,
        avgDailyTokens: 0,
        totalEvents: 0,
        totalSessions: 0,
        firstUsedDay: nil,
        activeDays: 0,
        topModels: []
    )

    public init(
        tokens7d: Int64,
        tokens30d: Int64,
        allTimeTokens: Int64 = 0,
        avgDailyTokens: Int64,
        totalEvents: Int,
        totalSessions: Int,
        firstUsedDay: String?,
        activeDays: Int,
        topModels: [TopModelRank]
    ) {
        self.tokens7d = tokens7d
        self.tokens30d = tokens30d
        self.allTimeTokens = allTimeTokens
        self.avgDailyTokens = avgDailyTokens
        self.totalEvents = totalEvents
        self.totalSessions = totalSessions
        self.firstUsedDay = firstUsedDay
        self.activeDays = activeDays
        self.topModels = topModels
    }
}

public struct AnalyticsReport: Equatable, Sendable {
    public internal(set) var projectOptions: [ProjectChoice] = []
    public internal(set) var days: [DailyHeatmapCell] = []
    public internal(set) var trendSamples: [Date: TrendSample] = [:]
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
    public let cacheWriteTokens: Int64
    public let providerShares: [ProviderShareSummary]
    public let stackedByModel: [StackedBucketSegment]
    public let hourly24: [Int64]
    public let weekday7: [Int64]
    public let circadianPeriods: [CircadianPeriodSummary]
    public let activeDays: Int
    public let currentStreak: Int
    public let longestStreak: Int
    public let modelEfforts: [ModelEffortSummary]
    public let projectHabits: [ProjectHabitSummary]
    public let subscriptionROIs: [SubscriptionROISummary]
    public let sessionPerf: SessionPerfSummary
    public let modelIdCoverage: Double

    public var cacheHitRate: Double {
        guard inputTokens > 0 else { return 0 }
        return Double(cachedInputTokens) / Double(inputTokens)
    }

    public func companyShares() -> [CompanyShareSummary] {
        var grouped: [ModelCompany: [ModelSummary]] = [:]
        for m in models {
            let company = ModelCompany.resolve(modelId: m.modelId, fallbackProvider: m.provider)
            grouped[company, default: []].append(m)
        }
        let denom = Double(max(1, cost.totalTokens))
        return grouped.map { company, list in
            let sortedModels = list.sorted { $0.totalTokens > $1.totalTokens }
            let total = sortedModels.reduce(Int64(0)) { $0 + $1.totalTokens }
            let fresh = sortedModels.reduce(Int64(0)) { $0 + max(0, $1.inputTokens - $1.cachedInputTokens - $1.cacheWriteTokens) }
            let cached = sortedModels.reduce(Int64(0)) { $0 + $1.cachedInputTokens }
            let cacheWrite = sortedModels.reduce(Int64(0)) { $0 + $1.cacheWriteTokens }
            let output = sortedModels.reduce(Int64(0)) { $0 + $1.outputTokens }
            let reasoning = sortedModels.reduce(Int64(0)) { $0 + $1.reasoningTokens }
            let usd = sortedModels.reduce(0.0) { $0 + $1.estimatedAPIEquivalentUSD }
            let savings = sortedModels.reduce(0.0) { $0 + $1.cacheSavingsUSD }
            let events = sortedModels.reduce(0) { $0 + $1.eventCount }
            let hasUnpriced = sortedModels.contains { $0.unpricedTokens > 0 }
            return CompanyShareSummary(
                company: company,
                totalTokens: total,
                freshInputTokens: fresh,
                cachedInputTokens: cached,
                cacheWriteTokens: cacheWrite,
                outputTokens: output,
                reasoningTokens: reasoning,
                estimatedUSD: usd,
                cacheSavingsUSD: savings,
                eventCount: events,
                share: Double(total) / denom,
                models: sortedModels,
                hasUnpricedModels: hasUnpriced
            )
        }
        .sorted { $0.totalTokens > $1.totalTokens }
    }

    public init(
        startDate: Date,
        endDate: Date,
        isHourly: Bool,
        buckets: [TimeBucketSummary],
        models: [ModelSummary],
        projects: [ProjectSummary],
        sessions: [SessionSummary],
        cost: CostBreakdown,
        inputTokens: Int64,
        cachedInputTokens: Int64,
        outputTokens: Int64,
        reasoningTokens: Int64,
        eventCount: Int,
        cacheWriteTokens: Int64 = 0,
        providerShares: [ProviderShareSummary] = [],
        stackedByModel: [StackedBucketSegment] = [],
        hourly24: [Int64] = Array(repeating: 0, count: 24),
        weekday7: [Int64] = Array(repeating: 0, count: 7),
        circadianPeriods: [CircadianPeriodSummary] = [],
        activeDays: Int = 0,
        currentStreak: Int = 0,
        longestStreak: Int = 0,
        modelEfforts: [ModelEffortSummary] = [],
        projectHabits: [ProjectHabitSummary] = [],
        subscriptionROIs: [SubscriptionROISummary] = [],
        sessionPerf: SessionPerfSummary = .empty,
        modelIdCoverage: Double = 1.0
    ) {
        self.startDate = startDate
        self.endDate = endDate
        self.isHourly = isHourly
        self.buckets = buckets
        self.models = models
        self.projects = projects
        self.sessions = sessions
        self.cost = cost
        self.inputTokens = inputTokens
        self.cachedInputTokens = cachedInputTokens
        self.outputTokens = outputTokens
        self.reasoningTokens = reasoningTokens
        self.eventCount = eventCount
        self.cacheWriteTokens = cacheWriteTokens
        self.providerShares = providerShares
        self.stackedByModel = stackedByModel
        self.hourly24 = hourly24
        self.weekday7 = weekday7
        self.circadianPeriods = circadianPeriods
        self.activeDays = activeDays
        self.currentStreak = currentStreak
        self.longestStreak = longestStreak
        self.modelEfforts = modelEfforts
        self.projectHabits = projectHabits
        self.subscriptionROIs = subscriptionROIs
        self.sessionPerf = sessionPerf
        self.modelIdCoverage = modelIdCoverage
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

/// When to warn about a window that is expected to run out before its reset.
public enum ExhaustionLead: String, CaseIterable, Codable, Sendable, Identifiable {
    case early, late
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .early: L("一旦预计会提前用尽")
        case .late: L("临近用尽时")
        }
    }
}

public struct AlertsConfig: Codable, Equatable, Sendable {
    public var enabled = false
    public var low20Enabled = false
    public var low5Enabled = false
    public var resetRecoveryEnabled = false
    public var predictiveBurnRateEnabled = false
    /// Announce a recovery only if the quota had run low. Otherwise it changes nothing for the user.
    public var recoveryOnlyAfterLow = false
    public var exhaustionLead = ExhaustionLead.early
    public var unusualUsageEnabled = false
    public var unusualUsageLevel = UnusualUsageLevel.high

    public init(
        enabled: Bool = false,
        low20Enabled: Bool = false,
        low5Enabled: Bool = false,
        resetRecoveryEnabled: Bool = false,
        predictiveBurnRateEnabled: Bool = false,
        recoveryOnlyAfterLow: Bool = false,
        exhaustionLead: ExhaustionLead = .early,
        unusualUsageEnabled: Bool = false,
        unusualUsageLevel: UnusualUsageLevel = .high
    ) {
        self.enabled = enabled
        self.low20Enabled = low20Enabled
        self.low5Enabled = low5Enabled
        self.resetRecoveryEnabled = resetRecoveryEnabled
        self.predictiveBurnRateEnabled = predictiveBurnRateEnabled
        self.recoveryOnlyAfterLow = recoveryOnlyAfterLow
        self.exhaustionLead = exhaustionLead
        self.unusualUsageEnabled = unusualUsageEnabled
        self.unusualUsageLevel = unusualUsageLevel
    }

    /// Settings saved by another version keep what they say. A missing or unknown value falls back to how Pulse behaved before the setting existed.
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        func read<T: Decodable>(_ key: CodingKeys, _ fallback: T) -> T { ((try? values.decodeIfPresent(T.self, forKey: key)) ?? nil) ?? fallback }
        enabled = read(.enabled, false)
        low20Enabled = read(.low20Enabled, false)
        low5Enabled = read(.low5Enabled, false)
        resetRecoveryEnabled = read(.resetRecoveryEnabled, false)
        predictiveBurnRateEnabled = read(.predictiveBurnRateEnabled, false)
        recoveryOnlyAfterLow = read(.recoveryOnlyAfterLow, false)
        exhaustionLead = read(.exhaustionLead, .early)
        unusualUsageEnabled = read(.unusualUsageEnabled, false)
        unusualUsageLevel = read(.unusualUsageLevel, .high)
    }

    /// For someone who never opened these settings: off, with the quieter choices ready for when they turn it on.
    public static let defaultOff = AlertsConfig(recoveryOnlyAfterLow: true, exhaustionLead: .late)
}

public enum CompactCountdown {
    /// `5d 10h`, `3h 56m`, or `51m`; `nil` once the moment has passed.
    public static func text(until date: Date, from now: Date) -> String? {
        let remaining = Int(date.timeIntervalSince(now))
        guard remaining > 0 else { return nil }
        let days = remaining / 86_400
        let hours = (remaining % 86_400) / 3_600
        let minutes = (remaining % 3_600) / 60
        if days > 0 {
            return hours > 0 ? "\(days)d \(hours)h" : "\(days)d"
        }
        if hours > 0 {
            return minutes > 0 ? "\(hours)h \(minutes)m" : "\(hours)h"
        }
        return "\(max(1, minutes))m"
    }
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

    public init(
        id: String,
        provider: ProviderID,
        accountHash: String,
        poolId: String,
        windowId: String,
        kind: String,
        title: String,
        body: String
    ) {
        self.id = id
        self.provider = provider
        self.accountHash = accountHash
        self.poolId = poolId
        self.windowId = windowId
        self.kind = kind
        self.title = title
        self.body = body
    }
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
        exclusiveEnd: Bool = false,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> (start: Date, end: Date, isHourly: Bool) {
        let startOfToday = calendar.startOfDay(for: now)
        let endOfToday = calendar.date(byAdding: .day, value: 1, to: startOfToday) ?? now
        switch preset {
        case .today:
            return (startOfToday, endOfToday, true)
        case .hours24:
            let start = now.addingTimeInterval(-24 * 3600)
            return (start, now, true)
        case .days7:
            let start = calendar.date(byAdding: .day, value: -6, to: startOfToday) ?? startOfToday
            return (start, endOfToday, false)
        case .days30:
            let start = calendar.date(byAdding: .day, value: -29, to: startOfToday) ?? startOfToday
            return (start, endOfToday, false)
        case .days90:
            let start = calendar.date(byAdding: .day, value: -89, to: startOfToday) ?? startOfToday
            return (start, endOfToday, false)
        case .all:
            let start = Date(timeIntervalSince1970: 1_577_836_800) // 2020-01-01
            return (start, endOfToday, false)
        case .custom:
            if exclusiveEnd, let start = customStart, let end = customEnd {
                return (start, max(start, end), end.timeIntervalSince(start) <= 48 * 3600)
            }
            let s = calendar.startOfDay(for: customStart ?? startOfToday)
            let rawEnd = calendar.startOfDay(for: customEnd ?? startOfToday)
            let e = calendar.date(byAdding: .day, value: 1, to: max(s, rawEnd)) ?? endOfToday
            let days = calendar.dateComponents([.day], from: s, to: e).day ?? 1
            return (s, e, days <= 2)
        }
    }

    /// A bucket id is a day, or an hour followed by its exact start for days that repeat an hour.
    public static func bucketLabel(_ id: String) -> String {
        id.split(separator: "@", maxSplits: 1).first.map(String.init) ?? id
    }

    /// The stretch of equal length right before `range`. A range that is still running is compared with the
    /// same part of the previous one, so a half-finished day is not set against a full day.
    public static func previousPeriod(of range: DateInterval, now: Date = Date(), calendar: Calendar = .current) -> DateInterval? {
        let end = min(range.end, max(range.start, now))
        guard end > range.start else { return nil }
        let days = calendar.dateComponents([.day], from: range.start, to: range.end)
        if let n = days.day, n > 0, calendar.date(byAdding: .day, value: n, to: range.start) == range.end,
           let lo = calendar.date(byAdding: .day, value: -n, to: range.start), let hi = calendar.date(byAdding: .day, value: -n, to: end) {
            return DateInterval(start: lo, end: max(lo, hi))
        }
        return DateInterval(start: range.start.addingTimeInterval(-range.duration), end: end.addingTimeInterval(-range.duration))
    }

    /// Values next to the endpoints should not imply an empty or completely full pool.
    public static func percentNumber(_ value: Double) -> String {
        guard value.isFinite else { return "—" }
        if value > 0 && value < 1 { return "<1" }
        if value > 99 && value < 100 { return ">99" }
        return String(Int(min(100, max(0, value)).rounded()))
    }

    /// A share from 0 to 1 as a whole percentage.
    public static func shareText(_ share: Double) -> String {
        if share > 0 && share < 0.005 { return "<1%" }
        if share > 0.995 && share < 1 { return ">99%" }
        return "\(Int((share * 100).rounded()))%"
    }

    public static func formatCompactTokens(_ tokens: Int64, unitStyle: TokenUnitStyle = .english) -> String {
        switch unitStyle {
        case .full:
            let fmt = NumberFormatter()
            fmt.numberStyle = .decimal
            return fmt.string(from: NSNumber(value: tokens)) ?? "\(tokens)"
        case .chinese:
            let absVal = Double(abs(tokens))
            let sign = tokens < 0 ? "-" : ""
            if absVal >= 100_000_000 {
                return String(format: "%@%.2f亿", sign, absVal / 100_000_000)
            } else if absVal >= 10_000 {
                return String(format: "%@%.1f万", sign, absVal / 10_000)
            }
            return "\(tokens)"
        case .english:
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
    }

    public static func formatCurrency(_ usd: Double, currency: CurrencyCode = .USD, rateFromUSD: Double? = nil) -> String {
        let rate = rateFromUSD ?? currency.defaultRateFromUSD
        let converted = usd * rate
        if converted > 0 && converted < 0.01 {
            return "<\(currency.symbol)0.01"
        }
        let sign = converted < 0 ? "-" : ""
        let formatted = String(format: "%.2f", abs(converted))
        guard abs(converted) >= 1000, let dotIdx = formatted.firstIndex(of: ".") else {
            return "\(sign)\(currency.symbol)\(formatted)"
        }
        let intDigits = Array(formatted[..<dotIdx])
        let fracPart = formatted[dotIdx...]
        var grouped = ""
        grouped.reserveCapacity(intDigits.count + intDigits.count / 3)
        for (idx, ch) in intDigits.enumerated() {
            if idx > 0 && (intDigits.count - idx) % 3 == 0 {
                grouped.append(",")
            }
            grouped.append(ch)
        }
        return "\(sign)\(currency.symbol)\(grouped)\(fracPart)"
    }

    public static func formatCountdown(until date: Date?, now: Date = Date()) -> String {
        guard let date else { return L("未知") }
        let remaining = Int(date.timeIntervalSince(now))
        if remaining <= 0 { return L("等待确认") }
        let days = remaining / 86_400
        let hours = (remaining % 86_400) / 3_600
        let minutes = (remaining % 3_600) / 60
        if days > 0 {
            return L("\(days)天 \(hours)小时")
        }
        if hours > 0 {
            return L("\(hours)小时 \(minutes)分")
        }
        return L("\(max(1, minutes))分")
    }

    /// "刚刚", "12 分钟前", "3 小时前", then the date once it is no longer today's news.
    public static func age(of date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        let minutes = Int(now.timeIntervalSince(date) / 60)
        switch minutes {
        case ..<1: return L("刚刚")
        case ..<60: return L("\(minutes) 分钟前")
        case ..<(12 * 60): return L("\(minutes / 60) 小时前")
        default: return formatLocalClock(date, now: now, calendar: calendar) + (Localization.isEnglish ? "" : " ")
        }
    }

    public static func formatLocalClock(_ date: Date?, now: Date = Date(), calendar: Calendar = .current) -> String {
        guard let date else { return L("未知") }
        let fmt = DateFormatter()
        fmt.locale = Localization.locale
        fmt.calendar = calendar
        fmt.timeZone = calendar.timeZone
        if calendar.isDate(date, inSameDayAs: now) {
            fmt.dateFormat = "HH:mm"
        } else {
            fmt.dateFormat = Localization.isEnglish ? "MMM d, HH:mm" : "MM-dd HH:mm"
        }
        return fmt.string(from: date)
    }
}

extension CostBreakdown {
    public func estimateLabel(currency: CurrencyCode, rate: Double?, includeAPI: Bool = true) -> String {
        guard totalTokens > 0 else { return "—" }
        guard pricedTokens > 0 else { return L("未定价") }
        let value = PulseDateHelpers.formatCurrency(estimatedAPIEquivalentUSD, currency: currency, rateFromUSD: rate)
        return (includeAPI ? "API " : "") + (hasUnpricedUsage ? "≥" : "") + value
    }
}

extension ProviderQuotaState {
    public var hasRefreshIssue: Bool {
        health.status != .normal || health.missedRefreshes > 0
    }

    public func requiresConfirmation(at now: Date) -> Bool {
        hasRefreshIssue || windows.contains { window in
            guard let reset = window.resetsAt else { return false }
            return window.capturedAt < reset && reset <= now
        }
    }
}

extension MenuBarMetricID {
    public static func defaults(for provider: ProviderID) -> [MenuBarMetricID] {
        switch provider {
        case .antigravity: [.session, .weekly]
        case .deepseek, .opencode: [.todayTokens]
        case .tokenHarbor: [.weekly]
        case .customCredits: [.credits]
        default: [.session]
        }
    }
}

extension ProviderTodaySummary {
    public func estimateText(currency: CurrencyCode, rate: Double?) -> String {
        guard eventCount > 0 else { return "—" }
        guard unpricedEvents < eventCount else { return L("未定价") }
        return (unpricedEvents > 0 ? "≥" : "") + PulseDateHelpers.formatCurrency(estimatedUSD, currency: currency, rateFromUSD: rate)
    }
}

extension TodayMenuSummary {
    public func estimateText(currency: CurrencyCode, rate: Double?) -> String {
        guard eventCount > 0 else { return "—" }
        guard byProvider.values.reduce(0, { $0 + $1.unpricedEvents }) < eventCount else { return L("未定价") }
        return (hasUnpricedUsage ? "≥" : "") + PulseDateHelpers.formatCurrency(estimatedAPIEquivalentUSD, currency: currency, rateFromUSD: rate)
    }
}

// MARK: - Stored text in the current language

extension ProviderHealthRecord {
    public var sourceText: String { Localization.display(sourceLabel) }
    public var errorText: String? { errorMessage.map(Localization.display) }
    public var detailText: String? { diagnosticsDetail.map(Localization.display) }
}

extension QuotaWindowSnapshot {
    public var windowText: String { Localization.display(windowLabel) }
    public var poolText: String { Localization.display(displayPoolName) }
}

/// Reads a project folder the way a person would name it.
enum ProjectFolder {
    private static let generic: Set<String> = ["app", "work", "src", "source", "repo", "code", "project", "workspace"]
    private static let shared: Set<String> = ["documents", "desktop", "downloads", "developer", "projects", "codex"]

    /// DeepSeek Harness keeps every session without a chosen project here.
    static func isDefault(_ path: String) -> Bool { path.lowercased().hasSuffix("/deepseek-harness/default-workspace") }

    /// The folder's own name. A folder such as `work/app` goes by the nearest parent that tells it apart, if there is one.
    static func name(_ path: String) -> String {
        let own = (path as NSString).lastPathComponent
        let parts = path.split(separator: "/").map(String.init)
        guard let index = parts.lastIndex(where: { !generic.contains($0.lowercased()) }), index >= 2, index < parts.count - 1,
              !shared.contains(parts[index].lowercased()), parts[index].contains(where: \.isLetter) else { return own }
        return parts[index]
    }
}

extension ProjectSummary {
    /// False for usage without a project, including the folder a tool uses when none is chosen.
    public var isChosenProject: Bool { !isUnclassified && (isGrouped || !paths.allSatisfy(ProjectFolder.isDefault)) }

    /// A short name that tells the project apart. The name of a project group is the user's own.
    public var headline: String { isGrouped ? displayName : paths.first.map(ProjectFolder.name) ?? displayName }
}

extension SessionSummary {
    /// The project the session belongs to, or its tool when it has none.
    public var headline: String {
        let path = projectPath?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if isGrouped { return projectDisplayName }
        return path.isEmpty || ProjectFolder.isDefault(path) ? provider.displayName : ProjectFolder.name(path)
    }
}
