import Foundation
import Testing
@testable import PulseCore

@Suite("Insights state only what the logs record")
struct InsightAccuracyTests {
    private let start = Date(timeIntervalSince1970: 1_782_000_000)

    private func event(_ id: Int, _ provider: ProviderID, session: String, project: String, model: String = "m", turns: Int = 0,
                       compactions: Int = 0, hour: Double = 0, input: Int64 = 100) -> UsageEvent {
        let time = start.addingTimeInterval(hour * 3600)
        return UsageEvent(eventId: "\(provider.rawValue)-\(id)", provider: provider, accountHash: "a", sourceKind: "t", sessionId: session,
                          projectPath: project, modelId: model, timestamp: time,
                          localDay: PulseDateHelpers.localDayString(from: time, calendar: .current),
                          localHour: PulseDateHelpers.localHour(from: time, calendar: .current),
                          inputTokens: input, cachedInputTokens: 0, outputTokens: 10, totalTokens: input + 10,
                          compactionCount: compactions, turnCount: turns)
    }

    private func habits(_ events: [UsageEvent]) -> [String: ProjectHabitSummary] {
        let report = AnalyticsEngine(pricing: PricingEngine()).buildReport(events: events, startDate: start, endDate: start.addingTimeInterval(86_400),
                                                                           isHourly: true, projectGroups: [], subscriptions: [])
        return Dictionary(uniqueKeysWithValues: report.projectHabits.map { ($0.displayName, $0) })
    }

    @Test("A tool that does not record compactions is never praised for having none")
    func unknownCompaction() throws {
        var events: [UsageEvent] = []
        for i in 0..<4 {
            events.append(event(i, .claude, session: "c\(i)", project: "/x/silent"))
            events.append(event(i, .codex, session: "k\(i)", project: "/x/known", turns: 2))
        }
        let all = habits(events)
        let silent = try #require(all["silent"]), known = try #require(all["known"])
        #expect(silent.compactionSessions == 0 && silent.turnSessions == 0)
        #expect(silent.riskLevel == .healthy)
        #expect(known.compactionSessions == 4 && known.riskLevel == .wellSplit)
    }

    @Test("Frequent compaction is judged only against sessions that could have recorded it")
    func compactionRate() throws {
        var events = (0..<8).map { event($0, .claude, session: "c\($0)", project: "/x/mixed") }
        events += [event(0, .codex, session: "k0", project: "/x/mixed", turns: 3, compactions: 2),
                   event(1, .codex, session: "k1", project: "/x/mixed", turns: 5)]
        // Five compactions spread over many sessions are not frequent.
        events += (10..<40).map { event($0, .codex, session: "r\($0)", project: "/x/rare", turns: 1, compactions: $0 < 15 ? 1 : 0) }
        let all = habits(events)
        let mixed = try #require(all["mixed"]), rare = try #require(all["rare"])
        #expect(mixed.riskLevel == .frequent && mixed.compactionRate == 1)
        #expect(mixed.avgTurnsPerSession == 4)
        #expect(rare.riskLevel == .healthy && rare.compactionCount == 5)
    }

    @Test("Today's hours and models add up to today's total")
    func todayBreakdown() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("today-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try PulseSQLiteStore(databaseURL: dir.appendingPathComponent("p.sqlite"))
        let events = [event(1, .codex, session: "s", project: "/x", model: "a", hour: 0, input: 90),
                      event(2, .codex, session: "s", project: "/x", model: "b", hour: 2, input: 190),
                      event(3, .claude, session: "t", project: "/x", model: "a", hour: 2, input: 290)]
        try await store.upsertUsageEvents(events)
        let summary = try await AnalyticsEngine(pricing: PricingEngine()).buildTodaySummary(store: store, startDate: start, endDate: start.addingTimeInterval(20_000))
        #expect(summary.totalTokens == 600)
        #expect(summary.hourly.count == 24 && summary.hourly.reduce(0, +) == 600)
        #expect(summary.hourly[events[1].localHour] == 500)
        #expect(summary.topModels.map(\.modelId) == ["a", "b"])
        #expect(summary.topModels.map(\.totalTokens) == [400, 200])
    }

    @Test("Current Claude models are priced without the online catalogue, including Haiku's long prompts")
    func claudePrices() throws {
        let engine = PricingEngine.loadDefault()
        for (model, input, output, read) in [("claude-opus-5-6", 4.0, 20.0, 0.2), ("claude-sonnet-5-6", 2, 10, 0.1), ("claude-sonnet-5-5", 2, 10, 0.1),
                                             ("claude-fable-5-2", 8, 40, 0.2), ("claude-haiku-5-5", 0.1, 0.5, 0.01)] {
            let rule = try #require(engine.resolveRule(for: model, provider: .claude, at: start), "\(model)")
            #expect(rule.inputPerMTok == input && rule.outputPerMTok == output && rule.cacheReadPerMTok == read, "\(model)")
        }
        let short = engine.estimateCost(for: event(1, .claude, session: "s", project: "/x", model: "claude-haiku-5-5", input: 100_000)).estimatedUSD
        let long = engine.estimateCost(for: event(2, .claude, session: "s", project: "/x", model: "claude-haiku-5-5", input: 200_000)).estimatedUSD
        #expect(abs(short - (0.01 + 0.000005)) < 1e-9)
        #expect(abs(long - (0.1 + 0.000025)) < 1e-9)
    }

    @Test("Ages read naturally and fall back to a date")
    func ages() {
        let now = start
        #expect(PulseDateHelpers.age(of: now.addingTimeInterval(-20), now: now) == "刚刚")
        #expect(PulseDateHelpers.age(of: now.addingTimeInterval(-12 * 60), now: now) == "12 分钟前")
        #expect(PulseDateHelpers.age(of: now.addingTimeInterval(-3 * 3600 - 60), now: now) == "3 小时前")
        #expect(PulseDateHelpers.age(of: now.addingTimeInterval(-40 * 3600), now: now).contains("-"))
    }

    private func statusPage(active: String) throws -> String {
        let data = #"16:["$","$L2b",null,{"messages":{"status":{"degraded":"Degraded Performance","partial_outage":"Partial Outage"},"incident":{"investigating":"Investigating"}}}]"#
            + #"20:["$",{"initialData":{"page":{"name":"DeepSeek"},"active_changes":"# + active
            + #"},"changes":[{"type":"incident","title":"old ] trouble","status":"resolved"}]}]"#
        let encoded = try #require(String(data: JSONEncoder().encode(data), encoding: .utf8)).dropFirst().dropLast()
        return #"<html><script>self.__next_f.push([1,""# + encoded + #""])</script></html>"#
    }

    @Test("DeepSeek's status comes from its list of current incidents, not from words on the page")
    func deepSeekStatus() throws {
        let calm = ServiceStatusClient.deepSeekHealth(page: try statusPage(active: "[]"))
        #expect(calm.0 == .operational && calm.1 == nil)
        let slow = ServiceStatusClient.deepSeekHealth(page: try statusPage(active: #"[{"type":"incident","title":"API [slow] \"now\"","status":"investigating","affected_components":[{"status":"degraded"}]}]"#))
        #expect(slow.0 == .degraded && slow.1 == #"API [slow] "now""#)
        let down = ServiceStatusClient.deepSeekHealth(page: try statusPage(active: #"[{"type":"incident","title":"down","status":"identified","affected_components":[{"status":"full_outage"}]}]"#))
        #expect(down.0 == .outage)
        let planned = ServiceStatusClient.deepSeekHealth(page: try statusPage(active: #"[{"type":"maintenance","title":"later","status":"scheduled"}]"#))
        #expect(planned.0 == .operational)
        #expect(ServiceStatusClient.deepSeekHealth(page: "<html>degraded major outage</html>").0 == .unknown)
    }

    @Test("Conversation history is never offered as safe to delete")
    func storageAdvice() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("home-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: home) }
        for path in [".codex/sessions", ".codex/archived_sessions", ".codex/cache", ".gemini/tmp/x/chats", ".claude/projects", ".dsh/sessions"] {
            try FileManager.default.createDirectory(at: home.appendingPathComponent(path), withIntermediateDirectories: true)
        }
        let safe = LocalDiskStorageScanner.scan(home: home).categories.filter { $0.risk == .safeToClear }.map(\.path)
        #expect(safe == [home.appendingPathComponent(".codex/cache").path])
    }
}
