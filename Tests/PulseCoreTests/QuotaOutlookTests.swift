import Foundation
import Testing
@testable import PulseCore

/// The pace of a quota: which readings count, and over how long.
@Suite("Quota pace")
struct QuotaPaceTests {
    private let now = Date(timeIntervalSince1970: 1_797_000_000)
    private let hour = 3_600.0

    private func reading(_ used: Double, hoursAgo: Double, weekly: Bool = true, source: String = "online", resetIn: Double? = nil) -> QuotaWindowSnapshot {
        QuotaWindowSnapshot(provider: .codex, accountHash: "a", poolId: "codex", poolName: "Codex", windowId: weekly ? "weekly" : "session",
                            windowLabel: weekly ? "周窗口" : "5 小时窗口", windowMinutes: weekly ? 10_080 : 300, usedPercent: used,
                            resetsAt: now.addingTimeInterval((resetIn ?? (weekly ? 96 : 2)) * hour), sourceKind: source,
                            capturedAt: now.addingTimeInterval(-hoursAgo * hour))
    }

    private func pace(_ latest: QuotaWindowSnapshot, after earlier: [QuotaWindowSnapshot]) async throws -> QuotaPace? {
        let store = try PulseSQLiteStore(databaseURL: testFolder.appendingPathComponent("pace-\(UUID().uuidString).sqlite"))
        try await store.insertQuotaSnapshots(earlier + [latest])
        return await store.quotaPace(for: latest)
    }

    @Test("One busy hour does not set the pace of a whole week")
    func weeklyUsesADay() async throws {
        let calm = [reading(20, hoursAgo: 30), reading(30, hoursAgo: 24), reading(34, hoursAgo: 12), reading(36, hoursAgo: 1), reading(39, hoursAgo: 0.5)]
        let measured = try #require(try await pace(reading(42, hoursAgo: 0), after: calm))
        #expect(measured.span == 24 * hour && measured.change == 12)
        #expect(measured.pointsPerHour == 0.5)
        // 58 points at half a point an hour last longer than the 96 hours that are left. The busy hour alone would end in ten.
        #expect(measured.exhaustion(at: now) == nil)
    }

    @Test("A week needs half a day of readings before it has a pace")
    func weeklyNeedsHalfADay() async throws {
        #expect(try await pace(reading(20, hoursAgo: 0), after: [reading(2, hoursAgo: 11), reading(9, hoursAgo: 5)]) == nil)
        let measured = try #require(try await pace(reading(20, hoursAgo: 0), after: [reading(2, hoursAgo: 12), reading(9, hoursAgo: 5)]))
        #expect(measured.span == 12 * hour && measured.change == 18)
    }

    @Test("A night without readings does not interrupt the pace of a week")
    func weeklySpansANight() async throws {
        let measured = try #require(try await pace(reading(50, hoursAgo: 0), after: [reading(20, hoursAgo: 20), reading(44, hoursAgo: 10)]))
        #expect(measured.span == 20 * hour && measured.change == 30 && measured.samples == 3)
    }

    @Test("A day without any use is a pace of zero, which lasts")
    func weeklyUnused() async throws {
        let measured = try #require(try await pace(reading(40, hoursAgo: 0), after: [reading(40, hoursAgo: 23), reading(40, hoursAgo: 12)]))
        #expect(measured.pointsPerHour == 0 && measured.exhaustion(at: now) == nil)
    }

    @Test("Usage before a drop belongs to an earlier cycle, even if the reset time looks the same")
    func weeklyAfterADrop() async throws {
        let dropped = [reading(80, hoursAgo: 22), reading(90, hoursAgo: 16), reading(1, hoursAgo: 14), reading(8, hoursAgo: 6)]
        let measured = try #require(try await pace(reading(15, hoursAgo: 0), after: dropped))
        #expect(measured.span == 14 * hour && measured.change == 14)
        let otherCycle = [reading(5, hoursAgo: 20, resetIn: 40), reading(6, hoursAgo: 13)]
        #expect(try await pace(reading(15, hoursAgo: 0), after: otherCycle)?.span == 13 * hour)
    }

    @Test("Readings from another source are skipped and do not end the pace")
    func mixedSources() async throws {
        func session(_ used: Double, _ minutesAgo: Double, _ source: String = "online") -> QuotaWindowSnapshot {
            reading(used, hoursAgo: minutesAgo / 60, weekly: false, source: source)
        }
        let earlier = [session(10, 30), session(14, 22, "log"), session(15, 20), session(17, 11, "log"), session(20, 10), session(23, 4, "log")]
        let measured = try #require(try await pace(session(25, 0), after: earlier))
        #expect(measured.samples == 4 && abs(measured.pointsPerHour - 30) < 0.001)
        let weekly = [reading(10, hoursAgo: 20), reading(28, hoursAgo: 9, source: "log"), reading(20, hoursAgo: 8)]
        #expect(try await pace(reading(30, hoursAgo: 0), after: weekly)?.change == 20)
    }

    @Test("Short quotas keep their pace of the last hour and still stop at a gap")
    func sessionIsUnchanged() async throws {
        func session(_ used: Double, _ minutesAgo: Double) -> QuotaWindowSnapshot { reading(used, hoursAgo: minutesAgo / 60, weekly: false) }
        let measured = try #require(try await pace(session(40, 0), after: [session(5, 90), session(20, 55), session(24, 40), session(30, 25), session(35, 10)]))
        #expect(measured.span == 55 * 60 && measured.change == 20)
        #expect(try await pace(session(40, 0), after: [session(20, 50), session(30, 25), session(35, 10)])?.span == 25 * 60)
        #expect(try await pace(session(40, 0), after: [session(30, 5), session(35, 2)]) == nil)
    }
}

/// The one sentence that says whether a tool's quota lasts.
@Suite("Quota outlook")
struct QuotaOutlookTests {
    /// Tuesday, 23 June 2026, 14:20 in Shanghai.
    private let now = ISO8601DateFormatter().date(from: "2026-06-23T06:20:00Z")!
    private let hour = 3_600.0
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        return calendar
    }

    private func window(_ id: String = "weekly", used: Double, resetIn hours: Double?, pool: String = "codex", name: String = "Codex",
                        provider: ProviderID = .codex, age: Double = 60) -> QuotaWindowSnapshot {
        QuotaWindowSnapshot(provider: provider, accountHash: "a", poolId: pool, poolName: name, windowId: id,
                            windowLabel: id == "weekly" ? "周窗口" : "5 小时窗口", windowMinutes: id == "weekly" ? 10_080 : 300, usedPercent: used,
                            resetsAt: hours.map { now.addingTimeInterval($0 * hour) }, sourceKind: "online", capturedAt: now.addingTimeInterval(-age))
    }

    /// Paces are given in points per hour, by window.
    private func outlook(_ windows: [(QuotaWindowSnapshot, Double?)]) -> QuotaOutlook? {
        QuotaOutlook(windows: windows.map(\.0), now: now, calendar: calendar) { asked in
            windows.first { $0.0 == asked }?.1.map { rate in
                let span = asked.windowId == "weekly" ? 24 * hour : 0.5 * hour
                return QuotaPace(window: asked, samples: 9, span: span, change: rate * span / hour)
            }
        }
    }

    @Test("Says when the quota runs out and how long before its reset")
    func runsOut() {
        // 50 points at one an hour end 49:59 from now, on Thursday at 16:19.
        let found = outlook([(window(used: 50, resetIn: 80), 1)])
        #expect(found?.kind == .runsOut)
        #expect(found?.text == "按目前速度，周额度大约周四 16:00 用完，比重置早 1 天 6 小时")
    }

    @Test("Names only the quota that runs out first")
    func firstOfSeveral() {
        let found = outlook([(window("session", used: 70, resetIn: 3), 20), (window(used: 50, resetIn: 80), 1)])
        #expect(found?.text == "按目前速度，5 小时额度大约今天 15:45 用完，比重置早 1 小时 35 分钟")
        let later = outlook([(window("session", used: 10, resetIn: 3), 5), (window(used: 80, resetIn: 80), 1)])
        #expect(later?.text == "按目前速度，周额度大约明天 10:00 用完，比重置早 2 天 12 小时")
    }

    @Test("An estimate that has passed before the next reading does not turn into good news")
    func passed() throws {
        let last = window("session", used: 99, resetIn: 3, age: 120)
        let pace = QuotaPace(window: last, samples: 6, span: 3_600, change: 60)
        #expect(try #require(pace.exhaustion(at: now)) < now)
        let found = QuotaOutlook(windows: [last], now: now, calendar: calendar) { _ in pace }
        #expect(found?.kind == .runsOut && found?.text == "按目前速度，5 小时额度现在可能已经用完，等下次刷新确认")
        #expect(pace.summary(at: now, calendar: calendar) == "近 60 分钟每小时消耗 60%，现在可能已用完")
        #expect(pace.exhaustion(at: now.addingTimeInterval(800)) == nil)
    }

    @Test("A quota that is almost gone has no made-up clock time")
    func soon() {
        #expect(outlook([(window("session", used: 98, resetIn: 1), 30)])?.text == "按目前速度，5 小时额度几分钟内就会用完，比重置早 57 分钟")
    }

    @Test("Says that the quota lasts, and only for the quotas with a pace")
    func lasts() {
        #expect(outlook([(window(used: 50, resetIn: 20), 1)])?.text == "按目前速度，预计可以用到重置")
        let both = outlook([(window("session", used: 10, resetIn: 3), 5), (window(used: 50, resetIn: 20), 1)])
        #expect(both?.kind == .lasts && both?.text == "按目前速度，各项额度预计都能用到重置")
        #expect(outlook([(window("session", used: 10, resetIn: 3), nil), (window(used: 50, resetIn: 20), 1)])?.text == "按目前速度，周额度预计可以用到重置")
        #expect(outlook([(window("session", used: 0, resetIn: 3), nil), (window(used: 50, resetIn: 20), 0)])?.text == "按目前速度，周额度预计可以用到重置")
    }

    @Test("An estimate to the hour does not claim minutes")
    func coarse() {
        #expect(outlook([(window(used: 50, resetIn: 59.05), 1)])?.text == "按目前速度，周额度大约周四 16:00 用完，比重置早 9 小时")
    }

    @Test("A week without a pace, or a short quota that is nearly gone, is not passed over")
    func partlyUnknown() {
        let session = window("session", used: 10, resetIn: 3), weekly = window(used: 95, resetIn: 80)
        let found = outlook([(session, 1), (weekly, nil)])
        #expect(found?.kind == .lasts && found?.text == "按目前速度，5 小时额度预计可以用到重置，周额度暂时估不出")
        #expect(outlook([(window("session", used: 90, resetIn: 3), nil), (window(used: 50, resetIn: 20), 1)])?.text
            == "按目前速度，周额度预计可以用到重置，5 小时额度暂时估不出")
        // An idle pool says nothing about the one in use.
        let idle = window(used: 60, resetIn: 80, pool: "3p", name: "Claude / GPT", provider: .antigravity)
        let used = window(used: 95, resetIn: 80, pool: "gemini", name: "Gemini", provider: .antigravity)
        #expect(outlook([(used, nil), (idle, 0)])?.kind == .unknown)
        let gemini = window("session", used: 30, resetIn: 2, pool: "gemini", name: "Gemini", provider: .antigravity)
        let unused = window("session", used: 0, resetIn: 5, pool: "3p", name: "Claude / GPT", provider: .antigravity)
        #expect(outlook([(gemini, 5), (unused, nil), (idle, 0)])?.text == "按目前速度，Gemini 5 小时额度、Claude / GPT 周额度预计可以用到重置")
    }

    @Test("In a narrow place the sentence breaks before its last part, not inside a duration")
    func narrow() {
        #expect(outlook([(window("session", used: 70, resetIn: 3), 20)])?.twoLines == "按目前速度，5 小时额度大约今天 15:45 用完，\n比重置早 1 小时 35 分钟")
        #expect(outlook([(window(used: 50, resetIn: 20), 1)])?.twoLines == "按目前速度，预计可以用到重置")
        #expect(QuotaOutlook.breakLate("At this pace, the weekly limit runs out around Thu 16:00, 1d 6h before it resets")
            == "At this pace, the weekly limit runs out around Thu 16:00,\n1d 6h before it resets")
        #expect(QuotaOutlook.breakLate("At this pace, the weekly limit should last until the reset") == "At this pace, the weekly limit should last until the reset")
    }

    @Test("Credits next to the quotas do not change the sentence")
    func besideCredits() {
        let credits = QuotaWindowSnapshot(provider: .codex, accountHash: "a", poolId: "credits", poolName: "积分", windowId: "credits", windowLabel: "剩余积分",
                                          creditsRemaining: 12, sourceKind: "online", capturedAt: now)
        #expect(outlook([(window(used: 50, resetIn: 20), 1), (credits, nil)])?.text == "按目前速度，预计可以用到重置")
    }

    @Test("A quota that is used up is stated with its reset, and does not hide another pool that runs out")
    func usedUp() {
        let weekly = window(used: 100, resetIn: 49)
        let found = outlook([(window("session", used: 40, resetIn: 3), 30), (weekly, nil)])
        #expect(found?.kind == .usedUp && found?.text == "周额度已用完，周四 15:20 重置")
        let claude = window(used: 100, resetIn: 49, pool: "3p", name: "Claude / GPT", provider: .antigravity)
        let gemini = window("session", used: 70, resetIn: 3, pool: "gemini", name: "Gemini", provider: .antigravity)
        #expect(outlook([(gemini, 20), (claude, nil)])?.text == "按目前速度，Gemini 5 小时额度大约今天 15:45 用完，比重置早 1 小时 35 分钟")
        #expect(outlook([(gemini, 1), (claude, nil)])?.text == "Claude / GPT 周额度已用完，周四 15:20 重置")
    }

    @Test("Too few readings are said to be too few")
    func unknown() {
        let found = outlook([(window("session", used: 10, resetIn: 3), nil), (window(used: 5, resetIn: 160), nil)])
        #expect(found?.kind == .unknown && found?.text == "用量记录还不够，暂时估不出什么时候用完")
        #expect(found?.details.contains("周额度：本周期的记录满 12 小时后才能估算") == true)
        #expect(found?.details.contains("5 小时额度：最近一小时的用量变化还不够") == true)
    }

    @Test("Without any reset time it says why there is no estimate, however old the reading is")
    func withoutReset() {
        let found = outlook([(window("session", used: 9, resetIn: nil, age: 4_000), nil), (window(used: 50, resetIn: nil, age: 4_000), nil)])
        #expect(found?.kind == .unknown && found?.text == "没有重置时间，估不出能不能用到重置")
        // One quota with a reset time is enough to go by.
        #expect(outlook([(window("session", used: 9, resetIn: nil), nil), (window(used: 50, resetIn: 20), 1)])?.text == "按目前速度，周额度预计可以用到重置")
        #expect(outlook([(window(used: 0, resetIn: nil), nil)]) == nil)
    }

    @Test("Nothing is said without a recent reading or any use")
    func silent() {
        #expect(outlook([(window(used: 50, resetIn: 80, age: 1_000), nil)]) == nil)
        #expect(outlook([(window(used: 100, resetIn: 80, age: 1_000), nil)]) == nil)
        #expect(outlook([(window(used: 100, resetIn: -1), nil)]) == nil)
        #expect(outlook([(window(used: 0, resetIn: 80), nil)]) == nil)
        #expect(outlook([]) == nil)
    }

    @Test("Each quota keeps its own pace and basis in the details")
    func details() {
        let found = outlook([(window("session", used: 70, resetIn: 3), 20), (window(used: 50, resetIn: 20), 1.25)])
        #expect(found?.details == """
        5 小时额度：近 30 分钟每小时消耗 20%，约今天 15:45 用完
        周额度：近 24 小时每小时消耗 1.2%，可用到重置
        按同一账号、同一周期内的采样估算，仅供参考
        """)
        let unused = QuotaPace(window: window(used: 50, resetIn: 20), samples: 9, span: 24 * hour, change: 0)
        #expect(unused.summary(at: now, calendar: calendar) == "近 24 小时没有消耗，可用到重置")
    }

    @Test("Dates further than a week away are written out")
    func farAway() {
        var monthly = window(used: 50, resetIn: 480)
        monthly = QuotaWindowSnapshot(provider: .cursor, accountHash: "a", poolId: "cursor", poolName: "Cursor", windowId: "session", windowLabel: "月窗口",
                                      windowMinutes: 43_200, usedPercent: 50, resetsAt: monthly.resetsAt, sourceKind: "online", capturedAt: monthly.capturedAt)
        #expect(outlook([(monthly, 0.25)])?.text.contains("7月1日 22:00") == true)
    }

    @Test("The English sentences read as one sentence too")
    func english() {
        let english = Translations(.english)
        let weekly = english.text("%@周额度", [""]), gemini = english.text("%@5 小时额度", ["Gemini "])
        #expect(english.text("按目前速度，%@大约%@ 用完，比重置早 %@", [weekly, "Thu 16:00", english.text("%@ 天 %@ 小时", ["1", "6"])])
            == "At this pace, the weekly limit runs out around Thu 16:00, 1d 6h before it resets")
        #expect(english.text("%@已用完，%@ 重置", [gemini, english.text("今天 %@", ["15:20"])]) == "The Gemini 5-hour limit is used up until 15:20 today")
        #expect(english.text("按目前速度，%@预计可以用到重置", [weekly]) == "At this pace, the weekly limit should last until the reset")
    }
}
