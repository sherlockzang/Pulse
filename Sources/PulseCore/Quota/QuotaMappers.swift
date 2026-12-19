import Foundation

// MARK: - Codex Quota Mapper (local rollout rate_limits + optional wham/usage + reset-credits)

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
                resetsAvailableCount: nil,
                nextResetExpiry: nil,
                sourceKind: "codex_local_log",
                capturedAt: capturedAt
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
        let planName = formattedPlanName(body["plan_type"] as? String)

        // Credits only when account actually has credits
        let creditsObj = body["credits"] as? [String: Any]
        let hasCredits = (creditsObj?["has_credits"] as? Bool) ?? parseBool(headerValue(headers, "x-codex-credits-has-credits"))
        let creditsBalance: Double? = (hasCredits == false) ? nil : (doubleValue(creditsObj?["balance"]) ?? doubleValue(headerValue(headers, "x-codex-credits-balance")))
        let creditsRemaining = creditsBalance.map { floor(max(0, $0)) }
        let creditsUSD = creditsRemaining.map { $0 * flexCreditUSDRate }

        // Banked rate-limit reset credits (read-only; expiration attached only when list count agrees)
        let embeddedCount = (body["rate_limit_reset_credits"] as? [String: Any]).flatMap { intValue($0["available_count"]) }
        let parsedList = resetCreditsData.flatMap(parseResetCredits)
        let resetCount = embeddedCount ?? parsedList?.availableCount
        let nextExpiry: Date? = (parsedList != nil && parsedList?.availableCount == resetCount)
            ? parsedList?.expirations.min()
            : nil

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
                capturedAt: capturedAt
            ))
        }
        return result
    }

    private static func parseResetCredits(_ data: Data) -> (availableCount: Int, expirations: [Date])? {
        guard let body = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let count = intValue(body["available_count"]) else { return nil }
        let items = body["credits"] as? [[String: Any]] ?? []
        let expirations = items.compactMap { item -> Date? in
            if let status = item["status"] as? String, status != "available" { return nil }
            return PulseDateHelpers.parseISO8601(item["expires_at"] as? String)
        }
        return (count, expirations)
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
            guard let remainingFrac = doubleValue(bucket["remaining_fraction"]),
                  remainingFrac >= 0, remainingFrac <= 1 else { continue }
            let reset = validResetDate(bucket["reset_time"] as? String)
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
                capturedAt: capturedAt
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
            let groupName = (group["displayName"] as? String) ?? (group["description"] as? String) ?? groupId
            let buckets = group["buckets"] as? [[String: Any]] ?? []
            for bucket in buckets {
                if (bucket["disabled"] as? Bool) == true { continue }
                guard let bucketId = (bucket["id"] as? String) ?? (bucket["bucketId"] as? String),
                      let remainingFrac = doubleValue(bucket["remaining_fraction"]) ?? doubleValue(bucket["remainingFraction"]),
                      remainingFrac >= 0, remainingFrac <= 1 else { continue }
                let resetStr = (bucket["reset_time"] as? String) ?? (bucket["resetTime"] as? String)
                let reset = validResetDate(resetStr)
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
                    capturedAt: capturedAt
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
            return ("3p", "Claude / 第三方池", "session", "5 小时窗口", 300)
        case "3p-weekly":
            return ("3p", "Claude / 第三方池", "weekly", "周窗口", 10_080)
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
            let usd = currency.uppercased() == "CNY" ? (total / CurrencyCode.CNY.defaultRateFromUSD) : total
            return QuotaWindowSnapshot(
                provider: .deepseek,
                accountHash: accountHash,
                poolId: "balance-\(currency.lowercased())",
                poolName: "余额（\(currency)）",
                windowId: "balance",
                windowLabel: "按量余额",
                windowMinutes: nil,
                remainingPercent: nil,
                usedPercent: nil,
                resetsAt: nil,
                creditsRemaining: total,
                creditsUSD: usd,
                sourceKind: "deepseek_balance_api",
                capturedAt: capturedAt
            )
        }
    }

    public static func fromTokenHarborFreeTier(_ data: Data, accountHash: String, capturedAt: Date = Date()) -> [QuotaWindowSnapshot] {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return [] }
        let remPct = doubleValue(root["remaining_percent"])
            ?? doubleValue(root["remainingPercent"])
            ?? {
                guard let rem = doubleValue(root["remaining"]),
                      let limit = doubleValue(root["limit"]), limit > 0 else { return nil }
                return (rem / limit) * 100.0
            }()
        let reset = PulseDateHelpers.parseISO8601((root["reset_at"] as? String) ?? (root["resets_at"] as? String))
        let credits = doubleValue(root["remaining_credits"]) ?? doubleValue(root["balance"])
        guard remPct != nil || credits != nil else { return [] }
        return [
            QuotaWindowSnapshot(
                provider: .tokenHarbor,
                accountHash: accountHash,
                poolId: "free-tier",
                poolName: "Token Harbor",
                windowId: "session",
                windowLabel: "额度窗口",
                remainingPercent: remPct,
                resetsAt: reset,
                creditsRemaining: credits,
                sourceKind: "tokenharbor_api",
                capturedAt: capturedAt
            )
        ]
    }

    public static func fromCommandCodeCredits(_ data: Data, accountHash: String, capturedAt: Date = Date()) -> [QuotaWindowSnapshot] {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return [] }
        let plan = (root["plan"] as? String) ?? (root["planName"] as? String)
        var out: [QuotaWindowSnapshot] = []
        if let limits = root["limits"] as? [String: Any] {
            for (k, label, mins) in [("fiveHour", "5 小时窗口", 300), ("weekly", "周窗口", 10_080)] {
                if let w = limits[k] as? [String: Any],
                   let used = doubleValue(w["usedPercent"]) ?? doubleValue(w["used_percent"]) {
                    let reset = PulseDateHelpers.parseISO8601((w["resetsAt"] as? String) ?? (w["reset_at"] as? String))
                    out.append(QuotaWindowSnapshot(
                        provider: .commandCode,
                        accountHash: accountHash,
                        poolId: "commandcode",
                        poolName: "Command Code",
                        windowId: k == "fiveHour" ? "session" : "weekly",
                        windowLabel: label,
                        windowMinutes: mins,
                        remainingPercent: 100 - used,
                        usedPercent: used,
                        resetsAt: reset,
                        planName: plan,
                        sourceKind: "commandcode_api",
                        capturedAt: capturedAt
                    ))
                }
            }
        }
        if out.isEmpty, let credits = doubleValue(root["remainingCredits"]) ?? doubleValue(root["credits"]) {
            out.append(QuotaWindowSnapshot(
                provider: .commandCode,
                accountHash: accountHash,
                poolId: "commandcode",
                poolName: "Command Code",
                windowId: "credits",
                windowLabel: "剩余积分",
                creditsRemaining: credits,
                sourceKind: "commandcode_api",
                capturedAt: capturedAt
            ))
        }
        return out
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
