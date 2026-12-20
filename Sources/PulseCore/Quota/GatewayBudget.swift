import Foundation

// Calendar and credit validation adapted from TokenTracker v1.5.62
// src/lib/custom-credits.js (MIT, see NOTICE). Never interpolate missing billed days.
enum GatewayBudget {
    static func amount(_ raw: Any?) -> Double? {
        guard let n = raw as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(),
              n.doubleValue.isFinite, n.doubleValue >= 0 else { return nil }
        return n.doubleValue
    }

    static func today(_ root: [String: Any]) -> Double? {
        if let value = root["total_credit"] ?? root["totalCredit"] { return amount(value) }
        guard root["window"] as? String == "today", let rows = root["data"] as? [[String: Any]], !rows.isEmpty else { return nil }
        var sum = 0.0
        for row in rows {
            if row["credit"] is NSNull, amount(row["total_tokens"]) == 0 { continue }
            guard let credit = amount(row["credit"]) else { return nil }
            if let days = row["daily"] as? [[String: Any]], days.contains(where: { day in
                day["credit"] is NSNull && ["total_tokens","req_tokens","rsp_tokens"].contains { (amount(day[$0]) ?? 0) > 0 }
            }) { return nil }
            sum += credit
        }
        return sum.isFinite ? sum : nil
    }

    static func history(_ data: Data) -> [String: Double] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any], root["mock"] as? Bool != true,
              let rows = root["data"] as? [[String: Any]] else { return [:] }
        var result: [String: Double] = [:]
        var seen: Set<String> = []
        for row in rows {
            guard let date = row["date"] as? String, seen.insert(date).inserted else { return [:] }
            if let credit = amount(row["credit"]) { result[date] = credit }
        }
        return result
    }

    static func windows(config: CustomCreditsGatewayConfig, now: Date, account: String,
                        today: Double?, reportedLimit: Double?, history: [String: Double]) -> [QuotaWindowSnapshot] {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = config.timeZone
        let day = cal.startOfDay(for: now)
        let offset = (cal.component(.weekday, from: day) - config.weekStart + 7) % 7
        guard let week = cal.date(byAdding: .day, value: -offset, to: day),
              let first = cal.dateInterval(of: .month, for: day)?.start,
              let anchor = cal.date(byAdding: .day, value: config.monthStart - 1, to: first),
              let previous = cal.date(byAdding: .month, value: -1, to: anchor) else { return [] }
        let month = anchor > day ? previous : anchor
        let periods: [(String, String, Date, Calendar.Component, Int, Double?)] = [
            ("session", "日", day, .day, 1, config.dailyLimit ?? reportedLimit),
            ("weekly", "周", week, .day, 7, config.weeklyLimit),
            ("monthly", "月", month, .month, 1, config.monthlyLimit)
        ]
        return periods.compactMap { id, name, start, component, length, cap in
            guard let end = cal.date(byAdding: component, value: length, to: start),
                  let days = cal.dateComponents([.day], from: start, to: end).day else { return nil }
            let derived = cap == nil && config.deriveLimits && config.dailyLimit != nil
            let limit = cap ?? (derived ? config.dailyLimit.map { $0 * Double(days) } : nil)
            guard id == "session" || limit != nil else { return nil }
            let official = id == "session" && config.dailyLimit == nil && reportedLimit != nil
            let title = name + (official ? "限额 · 网关返回" : limit == nil ? "积分 · 未设预算" : derived ? "预算 · 按日推算" : "预算 · 手动")
            var used = today
            var cursor = start
            while cursor < day, let subtotal = used {
                let date = PulseDateHelpers.localDayString(from: cursor, calendar: cal)
                guard let credit = history[date], let next = cal.date(byAdding: .day, value: 1, to: cursor),
                      (subtotal + credit).isFinite else { used = nil; break }
                used = subtotal + credit
                cursor = next
            }
            let validLimit = limit.flatMap { $0.isFinite ? $0 : nil }
            let remaining = validLimit.flatMap { cap in used.map { max(0, cap - $0) } }
            let percent = validLimit.flatMap { cap in cap > 0 ? used.map { min(100, $0 / cap * 100) } : nil }
            return QuotaWindowSnapshot(provider: .customCredits, accountHash: account,
                poolId: "gateway", poolName: config.displayName, windowId: id, windowLabel: title,
                usedPercent: percent, resetsAt: end, creditsRemaining: remaining,
                sourceKind: "custom_credits_gateway", capturedAt: now, startsAt: start,
                billingKind: official ? "reported" : derived ? "derived" : "budget",
                billingUsed: used, billingLimit: validLimit, billingCurrency: "Credit")
        }
    }
}
