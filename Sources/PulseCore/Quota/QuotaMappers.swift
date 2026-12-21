import Foundation
import CoreFoundation

// MARK: - Codex Quota Mapper (local rollout rate_limits + optional wham/usage + reset-credits)

/// Retain only the count and dates. A reset grant ID is never needed for a read-only display.
struct CodexResetCards: Equatable, Sendable {
    let count: Int
    let dates: [Date]

    init?(_ payload: [String: Any]?) {
        guard let payload, let raw = payload["available_count"],
              CFGetTypeID(raw as CFTypeRef) != CFBooleanGetTypeID(),
              let n = doubleValue(raw), n >= 0, n < Double(Int32.max), n.rounded(.down) == n else { return nil }
        let total = Int(n)
        count = total
        guard total > 0 else { dates = []; return }
        let credits = payload["credits"] as? [Any] ?? []
        let valid = credits.compactMap { value -> Date? in
            guard let item = value as? [String: Any] else { return nil }
            if let status = item["status"] as? String,
               status.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() != "available" { return nil }
            guard let raw = item["expires_at"], CFGetTypeID(raw as CFTypeRef) != CFBooleanGetTypeID() else { return nil }
            if let epoch = doubleValue(raw) {
                let seconds = epoch >= 1_000_000_000_000 ? epoch / 1000 : epoch
                guard seconds > 0, seconds < 253_402_300_800 else { return nil }
                return Date(timeIntervalSince1970: seconds)
            }
            return PulseDateHelpers.parseISO8601(raw as? String)
        }
        // Conflicting lists cannot reliably tell which of the remaining cards expires first.
        dates = valid.count <= total ? valid.sorted() : []
    }

    static func parse(_ data: Data) -> Self? {
        Self((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])
    }

    static func embedded(in body: [String: Any]) -> Self? {
        Self(body["rate_limit_reset_credits"] as? [String: Any])
    }
}

public enum CodexQuotaMapper {
    public static let flexCreditUSDRate = 0.04

    public static func fromRolloutRateLimits(
        _ rl: [String: Any],
        accountHash: String,
        capturedAt: Date
    ) -> [QuotaWindowSnapshot] {
        let rawPoolId = (rl["limit_id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let poolId = (rawPoolId?.isEmpty == false ? rawPoolId! : "codex")
        let poolName = (rl["limit_name"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? (poolId == "codex" ? "Codex" : poolId)
        let planName = formattedPlanName(rl["plan_type"] as? String)
        let cards = poolId == "codex" ? CodexResetCards.embedded(in: rl) : nil

        let creditsDict = rl["credits"] as? [String: Any]
        let hasCredits = (creditsDict?["has_credits"] as? Bool) ?? false
        let creditsRemaining: Double? = hasCredits ? doubleValue(creditsDict?["balance"]) : nil
        let creditsUSD: Double? = creditsRemaining.map { floor($0) * flexCreditUSDRate }

        var windows: [QuotaWindowSnapshot] = []
        for (key, defaultId, _, defaultMinutes) in [
            ("primary", "session", "5 小时窗口", 300),
            ("secondary", "weekly", "周窗口", 10_080)
        ] {
            guard let w = rl[key] as? [String: Any],
                  let used = doubleValue(w["used_percent"]) else { continue }
            let mins = intValue(w["window_minutes"]) ?? defaultMinutes
            let reset = doubleValue(w["resets_at"]).map { Date(timeIntervalSince1970: $0) }
            let isWeekly = mins >= 1440
            let wid = isWeekly ? "weekly" : defaultId
            let label = mins == 300 ? "5 小时窗口" : (mins == 10_080 ? "周窗口" : "\(mins) 分钟窗口")
            windows.append(QuotaWindowSnapshot(
                provider: .codex,
                accountHash: accountHash,
                poolId: poolId,
                poolName: poolName,
                windowId: wid,
                windowLabel: label,
                windowMinutes: mins,
                remainingPercent: 100 - used,
                usedPercent: used,
                resetsAt: reset,
                planName: planName,
                creditsRemaining: creditsRemaining,
                creditsUSD: creditsUSD,
                resetsAvailableCount: cards?.count,
                nextResetExpiry: cards?.dates.first,
                sourceKind: "codex_local_log",
                capturedAt: capturedAt,
                resetExpirations: cards?.dates ?? []
            ))
        }
        return windows
    }

    public static func fromWhamUsage(
        usageData: Data,
        resetCreditsData: Data?,
        headers: [String: String],
        accountHash: String,
        capturedAt: Date
    ) -> [QuotaWindowSnapshot] {
        guard let body = (try? JSONSerialization.jsonObject(with: usageData)) as? [String: Any] else {
            return []
        }
        return fromWhamUsage(body: body, details: resetCreditsData.flatMap(CodexResetCards.parse),
                             headers: headers, accountHash: accountHash, capturedAt: capturedAt)
    }

    static func fromWhamUsage(
        body: [String: Any],
        details: CodexResetCards?,
        headers: [String: String],
        accountHash: String,
        capturedAt: Date
    ) -> [QuotaWindowSnapshot] {
        let planName = formattedPlanName(body["plan_type"] as? String)

        // Credits only when account actually has credits
        let creditsObj = body["credits"] as? [String: Any]
        let hasCredits = (creditsObj?["has_credits"] as? Bool) ?? parseBool(headerValue(headers, "x-codex-credits-has-credits"))
        let creditsBalance: Double? = (hasCredits == false) ? nil : (doubleValue(creditsObj?["balance"]) ?? doubleValue(headerValue(headers, "x-codex-credits-balance")))
        let creditsRemaining = creditsBalance.map { floor(max(0, $0)) }
        let creditsUSD = creditsRemaining.map { $0 * flexCreditUSDRate }

        // Banked rate-limit reset credits (read-only; expiration attached only when list count agrees)
        let embedded = CodexResetCards.embedded(in: body)
        let resetCount = embedded?.count ?? details?.count
        let expirations = details?.count == resetCount && (details?.dates.count ?? 0) >= (embedded?.dates.count ?? 0)
            ? (details?.dates ?? []) : (embedded?.dates ?? [])
        let nextExpiry = expirations.first

        var windows: [QuotaWindowSnapshot] = []
        if let rl = body["rate_limit"] as? [String: Any] {
            windows.append(contentsOf: mapWhamRateLimit(
                rl,
                poolId: "codex",
                poolName: "Codex",
                headerPrimary: doubleValue(headerValue(headers, "x-codex-primary-used-percent")),
                headerSecondary: doubleValue(headerValue(headers, "x-codex-secondary-used-percent")),
                planName: planName,
                creditsRemaining: creditsRemaining,
                creditsUSD: creditsUSD,
                resetCount: resetCount,
                nextExpiry: nextExpiry,
                resetExpirations: expirations,
                accountHash: accountHash,
                capturedAt: capturedAt
            ))
        }
        if let additional = body["additional_rate_limits"] as? [[String: Any]] {
            for entry in additional {
                let name = (entry["limit_name"] as? String) ?? (entry["metered_feature"] as? String) ?? "extra"
                guard let rl = entry["rate_limit"] as? [String: Any] else { continue }
                let pid = name.lowercased().contains("spark") ? "spark" : name.lowercased()
                let pname = name.lowercased().contains("spark") ? "Spark" : name
                windows.append(contentsOf: mapWhamRateLimit(
                    rl,
                    poolId: pid,
                    poolName: pname,
                    headerPrimary: nil,
                    headerSecondary: nil,
                    planName: planName,
                    creditsRemaining: nil,
                    creditsUSD: nil,
                    resetCount: nil,
                    nextExpiry: nil,
                    resetExpirations: [],
                    accountHash: accountHash,
                    capturedAt: capturedAt
                ))
            }
        }
        return windows
    }

    private static func mapWhamRateLimit(
        _ rl: [String: Any],
        poolId: String,
        poolName: String,
        headerPrimary: Double?,
        headerSecondary: Double?,
        planName: String?,
        creditsRemaining: Double?,
        creditsUSD: Double?,
        resetCount: Int?,
        nextExpiry: Date?,
        resetExpirations: [Date],
        accountHash: String,
        capturedAt: Date
    ) -> [QuotaWindowSnapshot] {
        var result: [QuotaWindowSnapshot] = []
        let specs: [(String, Double?, String, String, Int)] = [
            ("primary_window", headerPrimary, "session", "5 小时窗口", 300),
            ("secondary_window", headerSecondary, "weekly", "周窗口", 10_080)
        ]
        for (key, headerPct, fallbackId, fallbackLabel, fallbackMins) in specs {
            let obj = rl[key] as? [String: Any]
            guard let used = doubleValue(obj?["used_percent"]) ?? headerPct else { continue }
            let seconds = doubleValue(obj?["limit_window_seconds"])
            let mins = seconds.map { Int(($0 / 60.0).rounded()) } ?? fallbackMins
            let wid: String
            let label: String
            if mins == 300 {
                wid = "session"; label = "5 小时窗口"
            } else if mins == 10_080 {
                wid = "weekly"; label = "周窗口"
            } else {
                wid = fallbackId; label = fallbackLabel
            }
            let reset: Date?
            if let ra = doubleValue(obj?["reset_at"]) {
                reset = Date(timeIntervalSince1970: ra)
            } else if let after = doubleValue(obj?["reset_after_seconds"]) {
                reset = capturedAt.addingTimeInterval(after)
            } else {
                reset = nil
            }
            result.append(QuotaWindowSnapshot(
                provider: .codex,
                accountHash: accountHash,
                poolId: poolId,
                poolName: poolName,
                windowId: wid,
                windowLabel: label,
                windowMinutes: mins,
                remainingPercent: 100 - used,
                usedPercent: used,
                resetsAt: reset,
                planName: planName,
                creditsRemaining: creditsRemaining,
                creditsUSD: creditsUSD,
                resetsAvailableCount: resetCount,
                nextResetExpiry: nextExpiry,
                sourceKind: "codex_wham_api",
                capturedAt: capturedAt,
                startsAt: reset.map { $0.addingTimeInterval(-Double(mins) * 60.0) },
                billingKind: creditsRemaining != nil ? "flex_credit" : nil,
                resetExpirations: resetExpirations
            ))
        }
        return result
    }

    public static func formattedPlanName(_ raw: String?) -> String? {
        guard let s = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty else { return nil }
        switch s.lowercased() {
        case "prolite": return "Pro 100"
        case "pro": return "Pro 200"
        case "promax": return "Pro 500"
        case "self_serve_business_prolite": return "Business Premium"
        case "plus": return "Plus"
        case "free": return "Free"
        default: return s.capitalized
        }
    }
}

// MARK: - Antigravity Quota Mapper (official `agy usage --json` + official statusline + user export ONLY)

public enum AntigravityQuotaMapper {
    private static let paidTierPlans: [String: String] = [
        "g1-pro-tier": "Google AI Pro",
        "g1-ultra-tier": "Google AI Ultra",
        "g1-ultra-lite-tier": "Google AI Ultra Lite"
    ]
    private static let sharedPoolIDs: Set<String> = ["gemini-5h", "gemini-weekly", "3p-5h", "3p-weekly"]
    private static let argonGroupName = "Gemini 4 Argon"
    private static let argonBucketIDs: Set<String> = ["gemini-argon-wtu-weekly", "gemini-argon-weekly"]

    public static func planName(fromLoadCodeAssist data: Data?) -> String? {
        guard let data, let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        if let paid = root["paidTier"] as? [String: Any] {
            if let id = paid["id"] as? String, let mapped = paidTierPlans[id] { return mapped }
            if let name = (paid["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
                return formatPlan(name)
            }
        }
        if let current = root["currentTier"] as? [String: Any] {
            if (current["id"] as? String) == "free-tier" { return "Free" }
            if let name = (current["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
               !name.isEmpty, name.caseInsensitiveCompare("Antigravity") != .orderedSame {
                return formatPlan(name)
            }
        }
        return nil
    }

    public static func project(fromLoadCodeAssist data: Data?) -> String? {
        guard let data, let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        let s = (root["cloudaicompanionProject"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        return s?.isEmpty == false ? s : nil
    }

    private static func formatPlan(_ name: String) -> String {
        for tier in ["Ultra Lite", "Ultra", "Pro"] where name.localizedCaseInsensitiveContains(tier) {
            return "Google AI \(tier)"
        }
        return name.split(whereSeparator: \.isWhitespace).map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ")
    }

    public static func isCompleteCloudCodeSummary(_ data: Data) -> Bool {
        guard let groups = cloudCodeGroups(data) else { return false }
        var usable = Set<String>()
        for g in groups where (g["displayName"] as? String) != argonGroupName {
            for b in (g["buckets"] as? [[String: Any]] ?? []) {
                guard doubleValue(b["remainingFraction"]) != nil,
                      let bid = b["bucketId"] as? String else { continue }
                usable.insert(bid)
            }
        }
        return sharedPoolIDs.allSatisfy(usable.contains)
    }

    /// Merges one or more `retrieveUserQuotaSummary` responses (daily host FIRST!).
    public static func fromCloudCodeSummaries(
        _ bodies: [Data],
        planName: String? = nil,
        accountHash: String = "default",
        capturedAt: Date = Date()
    ) -> [QuotaWindowSnapshot] {
        let groupLists = bodies.compactMap(cloudCodeGroups)
        guard !groupLists.isEmpty else { return [] }

        var out: [QuotaWindowSnapshot] = []
        var seenKey = Set<String>()
        for group in groupLists.joined() where (group["displayName"] as? String) != argonGroupName {
            for bucket in (group["buckets"] as? [[String: Any]] ?? []) {
                if (bucket["disabled"] as? Bool) == true { continue }
                guard let bucketId = (bucket["bucketId"] as? String) ?? (bucket["id"] as? String),
                      sharedPoolIDs.contains(bucketId),
                      let remainingFrac = doubleValue(bucket["remainingFraction"]) ?? doubleValue(bucket["remaining_fraction"]),
                      remainingFrac >= 0, remainingFrac <= 1 else { continue }
                guard seenKey.insert(bucketId).inserted else { continue }
                let reset = validResetDate((bucket["resetTime"] as? String) ?? (bucket["reset_time"] as? String))
                let (poolId, poolName, windowId, label, mins) = classifyBucket(id: bucketId, groupName: group["displayName"] as? String)
                let starts = reset.flatMap { r in mins.map { r.addingTimeInterval(-Double($0) * 60.0) } }
                out.append(QuotaWindowSnapshot(
                    provider: .antigravity,
                    accountHash: accountHash,
                    poolId: poolId,
                    poolName: poolName,
                    windowId: windowId,
                    windowLabel: label,
                    windowMinutes: mins,
                    remainingPercent: remainingFrac * 100.0,
                    usedPercent: (1.0 - remainingFrac) * 100.0,
                    resetsAt: reset,
                    planName: planName,
                    sourceKind: "antigravity_cloudcode",
                    capturedAt: capturedAt,
                    startsAt: starts
                ))
            }
        }

        // Argon judged per body to prevent cross-host ambiguity.
        for groups in groupLists {
            var candidates: [String: [String: Any]] = [:]
            for g in groups {
                let isArgonGroup = (g["displayName"] as? String) == argonGroupName
                for b in (g["buckets"] as? [[String: Any]] ?? []) {
                    guard let bid = b["bucketId"] as? String, !sharedPoolIDs.contains(bid) else { continue }
                    let isWeekly = (b["window"] as? String) == "weekly"
                    if argonBucketIDs.contains(bid) || (isArgonGroup && isWeekly) {
                        candidates[bid] = b
                    }
                }
            }
            if candidates.count == 1, let bucket = candidates.values.first, (bucket["disabled"] as? Bool) != true,
               let remainingFrac = doubleValue(bucket["remainingFraction"]), remainingFrac >= 0, remainingFrac <= 1 {
                let reset = validResetDate(bucket["resetTime"] as? String)
                out.append(QuotaWindowSnapshot(
                    provider: .antigravity,
                    accountHash: accountHash,
                    poolId: "argon",
                    poolName: "Gemini 4 Argon",
                    windowId: "weekly",
                    windowLabel: "Argon 周窗口",
                    windowMinutes: 10_080,
                    remainingPercent: remainingFrac * 100.0,
                    usedPercent: (1.0 - remainingFrac) * 100.0,
                    resetsAt: reset,
                    planName: planName,
                    sourceKind: "antigravity_cloudcode",
                    capturedAt: capturedAt,
                    startsAt: reset.map { $0.addingTimeInterval(-7 * 86_400) }
                ))
                break
            }
        }

        let order = ["gemini:session", "gemini:weekly", "3p:session", "3p:weekly", "argon:weekly"]
        return out.sorted {
            (order.firstIndex(of: "\($0.poolId):\($0.windowId)") ?? 99) <
            (order.firstIndex(of: "\($1.poolId):\($1.windowId)") ?? 99)
        }
    }

    private static func cloudCodeGroups(_ data: Data) -> [[String: Any]]? {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        let container = (root["response"] as? [String: Any]) ?? root
        return container["groups"] as? [[String: Any]]
    }

    /// Parses official `agy usage --json` output.
    /// Strict rules: NEVER averages pools, drops buckets without valid `remaining_fraction`,
    /// treats epoch `1970-01-01T00:00:00Z` / missing `reset_time` as `nil` ("未知").
    public static func fromOfficialCLIJSON(_ data: Data, accountHash: String = "default", capturedAt: Date = Date()) -> [QuotaWindowSnapshot] {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return [] }
        let groups: [[String: Any]]
        if let command = root["command"] as? [String: Any],
           let dataObj = command["data"] as? [String: Any],
           let g = dataObj["groups"] as? [[String: Any]] {
            groups = g
        } else if let g = root["groups"] as? [[String: Any]] {
            groups = g
        } else {
            return []
        }
        return mapGroups(groups, sourceKind: "antigravity_official_cli", accountHash: accountHash, capturedAt: capturedAt)
    }

    /// Parses official statusline JSON written to stdin (keeps ONLY numeric quota fields, discards metadata).
    public static func fromStatuslineJSON(_ data: Data, accountHash: String = "default", capturedAt: Date = Date()) -> [QuotaWindowSnapshot] {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return [] }
        if let product = root["product"] as? String, product.lowercased() != "antigravity" {
            return []
        }
        guard let quota = root["quota"] as? [String: Any] else { return [] }
        var out: [QuotaWindowSnapshot] = []
        for (bucketId, value) in quota.sorted(by: { $0.key < $1.key }) {
            guard let bucket = value as? [String: Any] else { continue }
            if (bucket["disabled"] as? Bool) == true { continue }
            guard let remainingFrac = doubleValue(bucket["remaining_fraction"]) ?? doubleValue(bucket["remainingFraction"]),
                  remainingFrac >= 0, remainingFrac <= 1 else { continue }
            let reset = validResetDate((bucket["reset_time"] ?? bucket["resetTime"]) as? String)
                ?? (doubleValue(bucket["reset_in_seconds"]) ?? doubleValue(bucket["resetInSeconds"])).flatMap { $0 > 0 && $0 <= 2_678_400 ? capturedAt.addingTimeInterval($0) : nil }
            let (poolId, poolName, windowId, label, mins) = classifyBucket(id: bucketId, groupName: nil)
            out.append(QuotaWindowSnapshot(
                provider: .antigravity,
                accountHash: accountHash,
                poolId: poolId,
                poolName: poolName,
                windowId: windowId,
                windowLabel: label,
                windowMinutes: mins,
                remainingPercent: remainingFrac * 100.0,
                usedPercent: (1.0 - remainingFrac) * 100.0,
                resetsAt: reset,
                sourceKind: "antigravity_statusline",
                capturedAt: capturedAt,
                startsAt: reset.flatMap { r in mins.map { r.addingTimeInterval(-Double($0) * 60) } }
            ))
        }
        return out
    }

    private static func mapGroups(
        _ groups: [[String: Any]],
        sourceKind: String,
        accountHash: String,
        capturedAt: Date
    ) -> [QuotaWindowSnapshot] {
        var out: [QuotaWindowSnapshot] = []
        var seen = Set<String>()
        for group in groups {
            let groupId = (group["id"] as? String) ?? (group["displayName"] as? String) ?? "default"
            let groupName = (group["displayName"] as? String) ?? (group["name"] as? String) ?? (group["description"] as? String) ?? groupId
            let buckets = group["buckets"] as? [[String: Any]] ?? []
            for bucket in buckets {
                if (bucket["disabled"] as? Bool) == true { continue }
                guard let bucketId = (bucket["id"] as? String) ?? (bucket["bucketId"] as? String),
                      let remainingFrac = doubleValue(bucket["remaining_fraction"]) ?? doubleValue(bucket["remainingFraction"]),
                      remainingFrac >= 0, remainingFrac <= 1 else { continue }
                let resetStr = (bucket["reset_time"] as? String) ?? (bucket["resetTime"] as? String)
                let reset = validResetDate(resetStr)
                    ?? (doubleValue(bucket["reset_in_seconds"]) ?? doubleValue(bucket["resetInSeconds"])).flatMap { $0 > 0 && $0 <= 2_678_400 ? capturedAt.addingTimeInterval($0) : nil }
                let (poolId, poolName, windowId, label, mins) = classifyBucket(id: bucketId, groupName: groupName)
                let snap = QuotaWindowSnapshot(
                    provider: .antigravity,
                    accountHash: accountHash,
                    poolId: poolId,
                    poolName: poolName,
                    windowId: windowId,
                    windowLabel: label,
                    windowMinutes: mins,
                    remainingPercent: remainingFrac * 100.0,
                    usedPercent: (1.0 - remainingFrac) * 100.0,
                    resetsAt: reset,
                    sourceKind: sourceKind,
                    capturedAt: capturedAt,
                    startsAt: reset.flatMap { r in mins.map { r.addingTimeInterval(-Double($0) * 60.0) } }
                )
                if seen.insert(snap.id).inserted {
                    out.append(snap)
                }
            }
        }
        return out
    }

    private static func classifyBucket(id: String, groupName: String?) -> (poolId: String, poolName: String, windowId: String, label: String, mins: Int?) {
        switch id {
        case "gemini-5h":
            return ("gemini", "Gemini", "session", "5 小时窗口", 300)
        case "gemini-weekly":
            return ("gemini", "Gemini", "weekly", "周窗口", 10_080)
        case "3p-5h":
            return ("3p", "Claude / GPT", "session", "5 小时窗口", 300)
        case "3p-weekly":
            return ("3p", "Claude / GPT", "weekly", "周窗口", 10_080)
        case "gemini-argon-wtu-weekly", "gemini-argon-weekly":
            return ("argon", "Gemini 4 Argon", "weekly", "周窗口", 10_080)
        default:
            let is5h = id.lowercased().contains("5h")
            let isWeekly = id.lowercased().contains("weekly")
            let pool = groupName ?? id
            let wid = is5h ? "session" : (isWeekly ? "weekly" : id)
            let label = is5h ? "5 小时窗口" : (isWeekly ? "周窗口" : id)
            let mins: Int? = is5h ? 300 : (isWeekly ? 10_080 : nil)
            return (id, pool, wid, label, mins)
        }
    }

    private static func validResetDate(_ iso: String?) -> Date? {
        guard let d = PulseDateHelpers.parseISO8601(iso) else { return nil }
        // Epoch 0 placeholder ("1970-01-01T00:00:00Z") indicates untouched/unknown reset time.
        if d.timeIntervalSince1970 <= 86_400 { return nil }
        return d
    }
}

// MARK: - Additional Providers Mappers

public enum AdditionalQuotaMappers {
    public static func fromDeepSeekBalance(_ data: Data, accountHash: String, capturedAt: Date = Date()) -> [QuotaWindowSnapshot] {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let infos = root["balance_infos"] as? [[String: Any]], !infos.isEmpty else { return [] }
        return infos.compactMap { info in
            let currency = (info["currency"] as? String) ?? "USD"
            guard let total = doubleValue(info["total_balance"]) else { return nil }
            let granted = doubleValue(info["granted_balance"])
            let toppedUp = doubleValue(info["topped_up_balance"])
            let usd = currency.uppercased() == "CNY" ? (total / CurrencyCode.CNY.defaultRateFromUSD) : total
            let detail: String
            if let g = granted, let t = toppedUp {
                detail = String(format: "赠送 %.2f · 充值 %.2f", g, t)
            } else {
                detail = "按量余额"
            }
            return QuotaWindowSnapshot(
                provider: .deepseek,
                accountHash: accountHash,
                poolId: "balance-\(currency.lowercased())",
                poolName: "余额（\(currency)）",
                windowId: "balance",
                windowLabel: detail,
                windowMinutes: nil,
                remainingPercent: nil,
                usedPercent: nil,
                resetsAt: nil,
                creditsRemaining: total,
                creditsUSD: usd,
                sourceKind: "deepseek_balance_api",
                capturedAt: capturedAt,
                billingKind: "balance",
                billingUsed: total,
                billingCurrency: currency
            )
        }
    }

    /// Fixed Token Harbor schema (verified against `ai-usage-menubar/AIUsage/Providers/TokenHarbor/`).
    public static func fromTokenHarborFreeTier(_ data: Data, accountHash: String, capturedAt: Date = Date()) -> [QuotaWindowSnapshot] {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return [] }
        let onPlan = (root["on_plan"] as? Bool) ?? false
        let planName: String? = onPlan ? ((root["plan_name"] as? String) ?? "Plan") : "Pay as you go"
        let usedPct: Double?
        if onPlan {
            if (root["plan_exhausted"] as? Bool) == true {
                usedPct = 100
            } else {
                usedPct = doubleValue(root["plan_used_pct"]) ?? doubleValue(root["used_pct"])
            }
        } else {
            if (root["exhausted"] as? Bool) == true {
                usedPct = 100
            } else {
                usedPct = doubleValue(root["used_pct"])
                    ?? doubleValue(root["remaining_percent"]).map { 100 - $0 }
                    ?? doubleValue(root["remainingPercent"]).map { 100 - $0 }
            }
        }
        let starts = PulseDateHelpers.parseISO8601(root["period_started_at"] as? String)
        let reset = PulseDateHelpers.parseISO8601((root["reset_at"] as? String) ?? (root["resets_at"] as? String))
        let credits = doubleValue(root["remaining_credits"]) ?? doubleValue(root["balance"])
        guard usedPct != nil || credits != nil else { return [] }
        return [
            QuotaWindowSnapshot(
                provider: .tokenHarbor,
                accountHash: accountHash,
                poolId: "tokenharbor",
                poolName: "Token Harbor",
                windowId: "weekly",
                windowLabel: "周额度",
                windowMinutes: 10_080,
                usedPercent: usedPct,
                resetsAt: reset,
                planName: planName,
                creditsRemaining: credits,
                sourceKind: "tokenharbor_api",
                capturedAt: capturedAt,
                startsAt: starts
            )
        ]
    }

    /// Fixed Command Code schema (verified against `ai-usage-menubar/AIUsage/Providers/CommandCode/` & `TokenTracker`).
    /// Parses `windowLimits.{fiveHour,weekly}.{used,cap,resetAt}` (epoch ms or ISO) AND legacy `limits`.
    public static func fromCommandCodeCredits(_ data: Data, accountHash: String, capturedAt: Date = Date()) -> [QuotaWindowSnapshot] {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return [] }
        let creditsObj = root["credits"] as? [String: Any]
        let plan = (creditsObj?["planId"] as? String)?.capitalized ?? (root["plan"] as? String) ?? (root["planName"] as? String)
        var out: [QuotaWindowSnapshot] = []

        if let windowLimits = root["windowLimits"] as? [String: Any] {
            for (k, wid, label, mins) in [("fiveHour", "session", "5 小时窗口", 300), ("weekly", "weekly", "周窗口", 10_080)] {
                guard let w = windowLimits[k] as? [String: Any] else { continue }
                let usedPct: Double?
                if let used = doubleValue(w["used"]), let cap = doubleValue(w["cap"]), cap > 0 {
                    usedPct = min(max((used / cap) * 100.0, 0), 100)
                } else {
                    usedPct = doubleValue(w["usedPercent"]) ?? doubleValue(w["used_percent"])
                }
                guard let usedPct else { continue }
                let reset = parseFlexibleDate(w["resetAt"] ?? w["resetsAt"] ?? w["reset_at"])
                out.append(QuotaWindowSnapshot(
                    provider: .commandCode,
                    accountHash: accountHash,
                    poolId: "commandcode",
                    poolName: "Command Code",
                    windowId: wid,
                    windowLabel: label,
                    windowMinutes: mins,
                    usedPercent: usedPct,
                    resetsAt: reset,
                    planName: plan,
                    sourceKind: "commandcode_api",
                    capturedAt: capturedAt,
                    startsAt: reset.map { $0.addingTimeInterval(-Double(mins) * 60.0) }
                ))
            }
        }
        // Legacy fallback schema
        if out.isEmpty, let limits = root["limits"] as? [String: Any] {
            for (k, label, mins) in [("fiveHour", "5 小时窗口", 300), ("weekly", "周窗口", 10_080)] {
                if let w = limits[k] as? [String: Any],
                   let used = doubleValue(w["usedPercent"]) ?? doubleValue(w["used_percent"]) {
                    let reset = parseFlexibleDate(w["resetsAt"] ?? w["reset_at"])
                    out.append(QuotaWindowSnapshot(
                        provider: .commandCode,
                        accountHash: accountHash,
                        poolId: "commandcode",
                        poolName: "Command Code",
                        windowId: k == "fiveHour" ? "session" : "weekly",
                        windowLabel: label,
                        windowMinutes: mins,
                        usedPercent: used,
                        resetsAt: reset,
                        planName: plan,
                        sourceKind: "commandcode_api",
                        capturedAt: capturedAt,
                        startsAt: reset.map { $0.addingTimeInterval(-Double(mins) * 60.0) }
                    ))
                }
            }
        }
        if out.isEmpty, let credits = doubleValue(creditsObj?["monthlyCredits"]) ?? doubleValue(root["remainingCredits"]) ?? doubleValue(root["credits"]) {
            out.append(QuotaWindowSnapshot(
                provider: .commandCode,
                accountHash: accountHash,
                poolId: "commandcode",
                poolName: "Command Code",
                windowId: "credits",
                windowLabel: "剩余积分",
                planName: plan,
                creditsRemaining: credits,
                sourceKind: "commandcode_api",
                capturedAt: capturedAt
            ))
        }
        return out
    }

    /// Parses Claude OAuth usage API (`https://api.anthropic.com/api/oauth/usage`).
    public static func fromClaudeOAuthUsage(_ data: Data, accountHash: String = "default", capturedAt: Date = Date(), sourceKind: String = "claude_oauth_api") -> [QuotaWindowSnapshot] {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return [] }
        let planName = (root["subscription_tier"] as? String) ?? (root["plan_name"] as? String)
        var out: [QuotaWindowSnapshot] = []

        func appendWindow(_ key: String, poolId: String, poolName: String, windowId: String, label: String, mins: Int) {
            guard let obj = root[key] as? [String: Any],
                  let util = doubleValue(obj["utilization"]) else { return }
            let reset = PulseDateHelpers.parseISO8601(obj["resets_at"] as? String)
            out.append(QuotaWindowSnapshot(
                provider: .claude,
                accountHash: accountHash,
                poolId: poolId,
                poolName: poolName,
                windowId: windowId,
                windowLabel: label,
                windowMinutes: mins,
                usedPercent: util,
                resetsAt: reset,
                planName: planName,
                sourceKind: sourceKind,
                capturedAt: capturedAt,
                startsAt: reset.map { $0.addingTimeInterval(-Double(mins) * 60.0) }
            ))
        }

        appendWindow("five_hour", poolId: "claude", poolName: "Claude", windowId: "session", label: "5 小时窗口", mins: 300)
        appendWindow("seven_day", poolId: "claude", poolName: "Claude", windowId: "weekly", label: "周窗口", mins: 10_080)
        appendWindow("seven_day_sonnet", poolId: "sonnet", poolName: "Sonnet", windowId: "weekly", label: "Sonnet 周", mins: 10_080)

        if let limits = root["limits"] as? [[String: Any]] {
            for item in limits {
                if (item["kind"] as? String) == "weekly_scoped",
                   let model = item["model"] as? String,
                   model.localizedCaseInsensitiveContains("fable"),
                   let util = doubleValue(item["utilization"]) {
                    let reset = PulseDateHelpers.parseISO8601(item["resets_at"] as? String)
                    out.append(QuotaWindowSnapshot(
                        provider: .claude,
                        accountHash: accountHash,
                        poolId: "fable",
                        poolName: "Fable",
                        windowId: "weekly",
                        windowLabel: "Fable 周",
                        windowMinutes: 10_080,
                        usedPercent: util,
                        resetsAt: reset,
                        planName: planName,
                        sourceKind: sourceKind,
                        capturedAt: capturedAt,
                        startsAt: reset.map { $0.addingTimeInterval(-7 * 86_400) }
                    ))
                }
            }
        }

        if let extra = root["extra_usage"] as? [String: Any], (extra["is_enabled"] as? Bool) == true,
           let rawUsed = doubleValue(extra["used_credits"]) {
            let decimals = intValue(extra["decimal_places"]) ?? 2
            let scale = pow(10.0, Double(decimals))
            let used = rawUsed / scale
            let limit = doubleValue(extra["monthly_limit"]).map { $0 / scale }
            let currency = (extra["currency"] as? String) ?? "USD"
            if let firstIdx = out.indices.first {
                let f = out[firstIdx]
                out[firstIdx] = QuotaWindowSnapshot(
                    provider: f.provider,
                    accountHash: f.accountHash,
                    poolId: f.poolId,
                    poolName: f.poolName,
                    windowId: f.windowId,
                    windowLabel: f.windowLabel,
                    windowMinutes: f.windowMinutes,
                    remainingPercent: f.remainingPercent,
                    usedPercent: f.usedPercent,
                    resetsAt: f.resetsAt,
                    planName: f.planName,
                    creditsRemaining: f.creditsRemaining,
                    creditsUSD: f.creditsUSD,
                    resetsAvailableCount: f.resetsAvailableCount,
                    nextResetExpiry: f.nextResetExpiry,
                    sourceKind: f.sourceKind,
                    capturedAt: f.capturedAt,
                    startsAt: f.startsAt,
                    billingKind: limit != nil ? "bounded_spend" : "unbounded_spend",
                    billingUsed: used,
                    billingLimit: limit,
                    billingCurrency: currency,
                    resetExpirations: f.resetExpirations
                )
            }
        }

        return out
    }

    public static func fromMuseUsageJSON(_ data: Data, accountHash: String = "default", capturedAt: Date = Date()) -> [QuotaWindowSnapshot] {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return [] }
        let body = (root["body"] as? [String: Any]) ?? root
        guard let allowance = body["allowance"] as? [String: Any] else { return [] }
        let plan = (allowance["tier"] as? String)?.capitalized
        var out: [QuotaWindowSnapshot] = []
        for (key, wid, label, mins) in [("window", "session", "5 小时窗口", 300), ("weekly", "weekly", "周窗口", 10_080)] {
            guard let w = allowance[key] as? [String: Any],
                  let used = doubleValue(w["usedPercent"]) ?? doubleValue(w["used_percent"]) else { continue }
            let reset = parseFlexibleDate(w["resetsAtMs"] ?? w["resets_at"])
            out.append(QuotaWindowSnapshot(
                provider: .muse,
                accountHash: accountHash,
                poolId: "muse",
                poolName: "Muse",
                windowId: wid,
                windowLabel: label,
                windowMinutes: mins,
                usedPercent: used,
                resetsAt: reset,
                planName: plan,
                sourceKind: "muse_cli",
                capturedAt: capturedAt,
                startsAt: reset.map { $0.addingTimeInterval(-Double(mins) * 60.0) }
            ))
        }
        return out
    }

    private static func parseFlexibleDate(_ any: Any?) -> Date? {
        if let s = any as? String {
            if let d = PulseDateHelpers.parseISO8601(s) { return d }
            if let num = Double(s) { return num > 10_000_000_000 ? Date(timeIntervalSince1970: num / 1000.0) : Date(timeIntervalSince1970: num) }
        }
        if let n = any as? NSNumber {
            let num = n.doubleValue
            if num > 0 {
                return num > 10_000_000_000 ? Date(timeIntervalSince1970: num / 1000.0) : Date(timeIntervalSince1970: num)
            }
        }
        return nil
    }
}

// MARK: - Parsing helpers

private func doubleValue(_ any: Any?) -> Double? {
    if let d = any as? Double { return d.isFinite ? d : nil }
    if let n = any as? NSNumber {
        let d = n.doubleValue
        return d.isFinite ? d : nil
    }
    if let s = any as? String, let d = Double(s.trimmingCharacters(in: .whitespaces)) {
        return d.isFinite ? d : nil
    }
    return nil
}

private func intValue(_ any: Any?) -> Int? {
    if let i = any as? Int { return i }
    if let n = any as? NSNumber { return n.intValue }
    if let s = any as? String, let i = Int(s.trimmingCharacters(in: .whitespaces)) { return i }
    return nil
}

private func parseBool(_ s: String?) -> Bool? {
    switch s?.trimmingCharacters(in: .whitespaces).lowercased() {
    case "true", "1": true
    case "false", "0": false
    default: nil
    }
}

private func headerValue(_ headers: [String: String], _ name: String) -> String? {
    let lower = name.lowercased()
    return headers.first { $0.key.lowercased() == lower }?.value
}
