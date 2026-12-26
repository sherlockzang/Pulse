import Foundation

/// One sentence on whether a tool's quota lasts until it resets, for every place that shows it.
///
/// It only extends the measured pace. Without a recent reading or any use there is nothing to say. With too few readings
/// or no reset time it says so instead of guessing.
public struct QuotaOutlook: Equatable, Sendable {
    public enum Kind: Sendable { case usedUp, runsOut, lasts, unknown }

    public let kind: Kind
    public let text: String
    /// The pace of each quota and what it is based on, for a tooltip.
    public let details: String

    /// The sentence for a place where it does not fit on one line. It breaks before the part about the reset.
    public var twoLines: String { Self.breakLate(text) }

    static func breakLate(_ text: String) -> String {
        let end = text.lastIndex(of: "，").map(text.index(after:)) ?? text.range(of: ", ", options: .backwards)?.upperBound
            ?? text.range(of: "预计可用至重置")?.lowerBound
        // A break near the start would leave a short first line.
        guard let end, text.distance(from: text.startIndex, to: end) * 2 > text.count else { return text }
        return text[..<end].trimmingCharacters(in: .whitespaces) + "\n" + text[end...]
    }

    /// - Parameter windows: The quotas of one tool or account.
    /// - Parameter pace: The measured pace of a quota, or `nil` when it has none.
    public init?(windows: [QuotaWindowSnapshot], now: Date, calendar: Calendar = .current, pace: (QuotaWindowSnapshot) -> QuotaPace?) {
        let quotas = windows.filter { $0.provider != .customCredits && $0.usedPercent != nil }
        let current = quotas.filter { $0.isCurrent(at: now) && ($0.usedPercent ?? 0) > 0 }
        let severalPools = Set(quotas.map(\.poolId)).count > 1
        func name(_ window: QuotaWindowSnapshot) -> String { window.quotaName(withPool: severalPools) }

        // A pool that is used up does not go on at its pace. Other pools do.
        let usedUp = current.filter { ($0.remainingPercent ?? 0) <= 0 }
        let active = current.filter { window in !usedUp.contains { $0.poolId == window.poolId } }
        let paces = active.compactMap(pace)
        // What the sentence must not pass over: a long quota without a pace, or a short one that is nearly gone.
        let unclear = active.filter { window in
            !paces.contains { $0.window == window } && (window.lastsOverADay || (window.remainingPercent ?? 0) <= 20)
        }
        let first = paces.compactMap { pace in pace.exhaustion(at: now).map { (window: pace.window, end: $0) } }.min { $0.end < $1.end }

        if let first, let reset = first.window.resetsAt {
            kind = .runsOut
            let quota = name(first.window)
            if first.end <= now {
                text = L("\(quota)可能已用尽，待刷新确认")
            } else if first.end.timeIntervalSince(now) < 600 {
                text = L("\(quota)预计 10 分钟内用尽，较重置提前 \(QuotaTime.length(from: first.end, to: reset))")
            } else {
                let end = QuotaTime.rounded(first.end, from: now, calendar: calendar)
                let early = QuotaTime.length(from: end, to: reset, coarse: QuotaTime.isCoarse(first.end, from: now))
                text = L("\(quota)预计\(QuotaTime.moment(end, now: now, calendar: calendar)) 用尽，较重置提前 \(early)")
            }
        } else if let blocked = usedUp.filter({ $0.poolId == usedUp[0].poolId }).max(by: { ($0.resetsAt ?? now) < ($1.resetsAt ?? now) }),
                  let reset = blocked.resetsAt {
            kind = .usedUp
            text = L("\(name(blocked))已用尽，\(QuotaTime.moment(reset, now: now, calendar: calendar)) 重置")
        } else if paces.contains(where: { $0.pointsPerHour > 0 }) || !paces.isEmpty && unclear.isEmpty {
            kind = .lasts
            func list(_ windows: [QuotaWindowSnapshot]) -> String {
                let names = windows.map(name)
                return Localization.isEnglish ? names.formatted(.list(type: .and).locale(Localization.locale)) : names.joined(separator: "、")
            }
            if !unclear.isEmpty {
                text = L("\(list(paces.map(\.window)))预计可用至重置，\(list(unclear))数据不足")
            } else if paces.count < quotas.count {
                text = L("\(list(paces.map(\.window)))预计可用至重置")
            } else {
                text = paces.count == 1 ? L("额度预计可用至重置") : L("各项额度预计可用至重置")
            }
        } else if !active.isEmpty {
            kind = .unknown
            text = L("数据不足，暂无法预测")
        } else if quotas.contains(where: { ($0.usedPercent ?? 0) > 0 }), quotas.allSatisfy({ $0.resetsAt == nil }) {
            kind = .unknown
            text = L("缺少重置时间，无法预测")
        } else {
            return nil
        }

        let lines = active.map { window in
            if let pace = pace(window) { return L("\(name(window))：\(pace.summary(at: now, calendar: calendar))") }
            return window.lastsOverADay
                ? L("\(name(window))：本周期数据满 \(Int(QuotaPace.longMinimum / 3_600)) 小时后可预测")
                : L("\(name(window))：近一小时用量变化不足")
        }
        details = (lines + (paces.isEmpty ? [] : [L("按同一账号、同一周期内的采样估算，仅供参考")])).joined(separator: "\n")
    }
}

extension QuotaPace {
    /// The pace in numbers and where it leads.
    public func summary(at now: Date, calendar: Calendar = .current) -> String {
        let period = span < 2 * 3_600 ? L("\(Int(span / 60)) 分钟") : L("\(Int(span / 3_600)) 小时")
        guard pointsPerHour > 0 else { return L("近 \(period)无消耗，预计可用至重置") }
        let rate = pointsPerHour.formatted(.number.precision(.fractionLength(0...1)))
        guard let end = exhaustion(at: now) else { return L("近 \(period)平均 \(rate)%/小时，预计可用至重置") }
        guard end > now else { return L("近 \(period)平均 \(rate)%/小时，可能已用尽") }
        let moment = QuotaTime.moment(QuotaTime.rounded(end, from: now, calendar: calendar), now: now, calendar: calendar)
        return L("近 \(period)平均 \(rate)%/小时，预计\(moment) 用尽")
    }
}

extension QuotaWindowSnapshot {
    /// The name inside a sentence: "周额度", or "Gemini 周额度" where a tool has several pools.
    func quotaName(withPool: Bool) -> String {
        let isMain = provider != .antigravity && ["codex", "claude"].contains(poolId)
        let pool = !isMain && (withPool || [.codex, .claude, .antigravity].contains(provider)) ? poolText + " " : ""
        if windowMinutes == 300 { return L("\(pool)5 小时额度") }
        if windowMinutes == 10_080 || windowId == "weekly" { return L("\(pool)周额度") }
        return pool + windowText
    }
}

private enum QuotaTime {
    /// Far enough away that an estimate is no better than to the hour.
    static func isCoarse(_ end: Date, from now: Date) -> Bool { end.timeIntervalSince(now) > 6 * 3_600 }

    /// To the hour, or to five minutes if it is close. Rounded down, so that it never passes the reset.
    static func rounded(_ end: Date, from now: Date, calendar: Calendar) -> Date {
        if isCoarse(end, from: now) { return calendar.dateInterval(of: .hour, for: end)?.start ?? end }
        return Date(timeIntervalSince1970: (end.timeIntervalSince1970 / 300).rounded(.down) * 300)
    }

    /// "今天 15:45", "周四 16:00" or, more than a week away, "7月1日 22:00".
    static func moment(_ date: Date, now: Date, calendar: Calendar) -> String {
        let clock = Localization.dateFormatter("HH:mm", calendar: calendar).string(from: date)
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: date)).day ?? 0
        switch days {
        case 0: return L("今天 \(clock)")
        case 1: return L("明天 \(clock)")
        case 2...6: return Localization.dateFormatter("EEE", calendar: calendar).string(from: date) + " " + clock
        default: return Localization.dateFormatter(L("M月d日"), calendar: calendar).string(from: date) + " " + clock
        }
    }

    /// "1 天 6 小时", "1 小时 35 分钟" or "25 分钟". A start that is only good to the hour leaves the minutes out.
    static func length(from start: Date, to end: Date, coarse: Bool = false) -> String {
        let minutes = max(1, Int(end.timeIntervalSince(start) / 60))
        let (days, hours, rest) = (minutes / 1_440, minutes % 1_440 / 60, minutes % 60)
        if days > 0 { return hours > 0 ? L("\(days) 天 \(hours) 小时") : L("\(days) 天") }
        if hours > 0 { return rest > 0 && !coarse ? L("\(hours) 小时 \(rest) 分钟") : L("\(hours) 小时") }
        return L("\(rest) 分钟")
    }
}
