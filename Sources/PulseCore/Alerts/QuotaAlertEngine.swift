import Foundation

public enum AlertKind: String, CaseIterable, Sendable {
    case low20, low5, recovery
    case burnRate = "burn_rate"
    case unusualUsage = "unusual_usage"

    public var title: String {
        switch self {
        case .low20: L("额度偏低")
        case .low5: L("额度告急")
        case .recovery: L("额度恢复")
        case .burnRate: L("预计提前用尽")
        case .unusualUsage: L("用量异常")
        }
    }
}

public struct SentAlert: Equatable, Identifiable, Sendable {
    public let id: String
    public let provider: ProviderID
    public let kind: AlertKind
    public let date: Date
}

/// Decides when a quota reading is worth a notification.
///
/// - Off by default.
/// - Only a fresh reading taken while online counts. Cached and offline values never cause an alert.
/// - Each kind of alert is sent once per window and reset cycle. A new cycle is a later reset time together with a drop in
///   usage of at least 5 points, or after the old reset time has passed. A quota can reset days early, and an idle one can
///   move its reset time forward without having reset, so neither sign is enough by itself.
/// - A recovery is the drop at the start of a cycle. At most one is sent per hour.
/// - Readings of two accounts can arrive under one name. They have different reset times but are not a recovery.
public struct QuotaAlertEngine: Sendable {
    public static let minDropPercentagePoints: Double = 5.0
    /// The server may move a reset time by a few minutes within a cycle.
    public static let resetDriftSeconds: TimeInterval = 300.0
    public static let recoveryCooldownSeconds: TimeInterval = 3600.0
    /// The window counts as having run low once this much was used.
    public static let lowUsedPercent: Double = 80

    public init() {}

    /// - Parameter exhaustion: when each window, by its id, is expected to run out if it does so before its reset.
    public func evaluate(
        snapshots: [QuotaWindowSnapshot],
        config: AlertsConfig,
        isOnline: Bool,
        isStale: Bool,
        store: PulseSQLiteStore,
        exhaustion: [String: Date] = [:],
        now: Date = Date()
    ) async -> [AlertNotificationPayload] {
        guard config.enabled, isOnline, !isStale else { return [] }
        var alerts: [AlertNotificationPayload] = []

        for snap in snapshots {
            guard let remaining = snap.remainingPercent, let used = snap.usedPercent else { continue }
            let place = L("\(snap.poolText) · \(snap.windowText)")
            let reset = PulseDateHelpers.formatLocalClock(snap.resetsAt, now: now)
            let left = PulseDateHelpers.percentNumber(remaining)
            let end = exhaustion[snap.id].flatMap { $0 > now ? $0 : nil }
            let endText = end.flatMap { CompactCountdown.text(until: $0, from: now) }

            // Comes first, because the alerts below depend on the cycle. It has to happen whatever alerts are turned on.
            let recovered = await followCycle(snap, used: used, config: config, store: store, now: now)

            // One notification says everything about a window that runs low, including when it is expected to run out.
            var toldLow = false
            let low: AlertKind? = remaining <= 5 && config.low5Enabled ? .low5 : remaining <= 20 && config.low20Enabled ? .low20 : nil
            if let low, await claim(low, snap, store: store, now: now) {
                toldLow = true
                let title = low == .low5
                    ? L("\(snap.provider.displayName) 额度告急（剩余 \(left)%）") : L("\(snap.provider.displayName) 额度偏低（剩余 \(left)%）")
                let body = snap.resetsAt == nil ? L("\(place)即将用完。")
                    : endText.map { L("\(place)按当前速度约 \($0) 后用尽，\(reset) 重置。") } ?? L("\(place)将于 \(reset) 重置。")
                alerts.append(payload(low, snap, title: title, body: body))
            }

            if config.predictiveBurnRateEnabled, let end, let endText, Self.isDue(end, for: snap, lead: config.exhaustionLead, now: now),
               await claim(.burnRate, snap, store: store, now: now), !toldLow {
                alerts.append(payload(.burnRate, snap, title: L("\(snap.provider.displayName) · 预计提前用尽"),
                                      body: L("\(place)按当前速度约 \(endText) 后用尽，\(reset) 才重置。")))
            }

            if recovered, await claim(.recovery, snap, store: store, now: now) {
                alerts.append(payload(.recovery, snap, title: L("\(snap.provider.displayName) 额度已恢复"),
                                      body: L("\(place)现在剩余 \(left)%，下次重置 \(reset)。")))
            }
        }
        return alerts
    }

    /// Late means one hour ahead for short windows and one day ahead for windows of a week or a month.
    static func isDue(_ end: Date, for window: QuotaWindowSnapshot, lead: ExhaustionLead, now: Date) -> Bool {
        guard lead == .late else { return true }
        return end.timeIntervalSince(now) <= (window.windowMinutes ?? 0 > 24 * 60 ? 86_400 : 3_600)
    }

    private func payload(_ kind: AlertKind, _ snap: QuotaWindowSnapshot, title: String, body: String) -> AlertNotificationPayload {
        AlertNotificationPayload(id: key(kind, snap), provider: snap.provider, accountHash: snap.accountHash, poolId: snap.poolId,
                                 windowId: snap.windowId, kind: kind.rawValue, title: title, body: body)
    }

    private func key(_ snap: QuotaWindowSnapshot) -> String {
        "\(snap.provider.rawValue)|\(snap.accountHash)|\(snap.poolId)|\(snap.windowId)"
    }

    private func key(_ kind: AlertKind, _ snap: QuotaWindowSnapshot) -> String {
        "\(key(snap))|\(kind.rawValue)|" + (snap.resetsAt.map { String(Int64($0.timeIntervalSince1970 / 60)) } ?? "noreset")
    }

    /// Records the alert and returns true, unless it was already sent in this reset cycle.
    private func claim(_ kind: AlertKind, _ snap: QuotaWindowSnapshot, store: PulseSQLiteStore, now: Date) async -> Bool {
        let key = key(kind, snap)
        guard (try? await store.hasAlertFired(dedupKey: key)) == false,
              (try? await store.wasAlertSent(kind.rawValue, for: snap, resetWithin: Self.resetDriftSeconds)) == false else { return false }
        await record(kind.rawValue, key: key, snap, store: store, now: now)
        return true
    }

    private func record(_ kind: String, key: String, _ snap: QuotaWindowSnapshot, store: PulseSQLiteStore, now: Date) async {
        try? await store.recordAlertFired(dedupKey: key, provider: snap.provider, accountHash: snap.accountHash, poolId: snap.poolId,
                                          windowId: snap.windowId, thresholdKind: kind,
                                          windowResetEpoch: snap.resetsAt?.timeIntervalSince1970, triggeredAt: now)
    }

    /// Compares the reading with the one before it, notes when a new cycle begins, and says whether the quota has recovered.
    private func followCycle(_ snap: QuotaWindowSnapshot, used: Double, config: AlertsConfig, store: PulseSQLiteStore, now: Date) async -> Bool {
        guard let reset = snap.resetsAt?.timeIntervalSince1970 else { return false }
        let previous = try? await store.fetchResetBaseline(key: key(snap))
        var begins = (try? await store.hasAlertCycle(for: snap)) == false
        var recovered = false
        var storedReset = reset

        if let previous, let usedBefore = previous.lastUsedPercent, let resetBefore = previous.lastResetEpoch {
            let dropped = usedBefore - used >= Self.minDropPercentagePoints
            let ended = now.timeIntervalSince1970 >= resetBefore
            let later = reset > resetBefore + Self.resetDriftSeconds
            // A reset time that moves back belongs to another account.
            begins = begins || later && (dropped || ended) || reset < resetBefore - Self.resetDriftSeconds
            if snap.provider == .antigravity, !ended, !dropped { storedReset = min(resetBefore, reset) }

            let cooledDown = previous.lastAlertEpoch.map { now.timeIntervalSince1970 - $0 >= Self.recoveryCooldownSeconds } ?? true
            if config.resetRecoveryEnabled, dropped, later, cooledDown, !config.recoveryOnlyAfterLow || usedBefore >= Self.lowUsedPercent {
                recovered = ended ? true : await beganSinceLastReading(snap, resetBefore: resetBefore, store: store)
            }
        }
        if begins { await record(PulseSQLiteStore.alertCycleKind, key: "\(key(snap))|\(PulseSQLiteStore.alertCycleKind)", snap, store: store, now: now) }
        try? await store.upsertResetBaseline(ResetBaselineRecord(
            baselineKey: key(snap), provider: snap.provider, accountHash: snap.accountHash, poolId: snap.poolId, windowId: snap.windowId,
            lastUsedPercent: used, lastResetEpoch: storedReset, lastAlertEpoch: recovered ? now.timeIntervalSince1970 : previous?.lastAlertEpoch
        ))
        return recovered
    }

    /// When a quota resets early, its new window begins after the old one was last seen. A window that began before that
    /// was running all along, so it is the quota of another account. Without earlier readings there is nothing to compare.
    private func beganSinceLastReading(_ snap: QuotaWindowSnapshot, resetBefore: Double, store: PulseSQLiteStore) async -> Bool {
        guard let reset = snap.resetsAt, let minutes = snap.windowMinutes,
              let seen = try? await store.lastQuotaReading(before: snap, reset: resetBefore, within: Self.resetDriftSeconds) else { return true }
        // Some tools round the start of a window down.
        return reset.addingTimeInterval(-Double(minutes) * 60) >= seen.addingTimeInterval(-600)
    }

    /// The tools whose last hour was far above their own past four weeks, each reported once a day.
    public func unusualUsage(
        providers: Set<ProviderID>,
        config: AlertsConfig,
        store: PulseSQLiteStore,
        unit: TokenUnitStyle = .english,
        now: Date = Date(),
        calendar: Calendar = .current
    ) async -> [AlertNotificationPayload] {
        guard config.enabled, config.unusualUsageEnabled, let hours = try? await store.fetchRecentHours(before: now) else { return [] }
        let day = PulseDateHelpers.localDayString(from: now, calendar: calendar)
        var alerts: [AlertNotificationPayload] = []
        for provider in providers.sorted(by: { $0.rawValue < $1.rawValue }) {
            guard let found = UnusualUsage(provider: provider, hours: hours[provider] ?? [:], level: config.unusualUsageLevel) else { continue }
            let alert = found.notification(on: day, unit: unit)
            guard (try? await store.hasAlertFired(dedupKey: alert.id)) == false else { continue }
            try? await store.recordAlertFired(dedupKey: alert.id, provider: provider, accountHash: "", poolId: "", windowId: "",
                                              thresholdKind: alert.kind, windowResetEpoch: nil, triggeredAt: now)
            alerts.append(alert)
        }
        return alerts
    }
}
