import Foundation

/// Evaluates threshold (<20%, <5%) and quota recovery notifications with strict deduplication.
///
/// Safety rules:
/// - Default OFF.
/// - Deduplicates by `(accountHash, poolId, windowId, thresholdKind, windowResetEpoch)` in SQLite.
/// - Recovery notification requires a **fresh, non-stale, online** read confirming quota actually recovered
///   (`minDrop = 5` percentage points or `resetAt` rolled forward by `> 60s`, with `3600s` cooldown).
/// - Antigravity sliding-deadline guard: while `now < prevReset`, suppresses rollover alerts.
public struct QuotaAlertEngine: Sendable {
    public static let minDropPercentagePoints: Double = 5.0
    public static let resetAdvanceToleranceSeconds: TimeInterval = 60.0
    public static let recoveryCooldownSeconds: TimeInterval = 3600.0

    public init() {}

    public func evaluate(
        snapshots: [QuotaWindowSnapshot],
        config: AlertsConfig,
        isOnline: Bool,
        isStale: Bool,
        store: PulseSQLiteStore,
        now: Date = Date()
    ) async -> [AlertNotificationPayload] {
        guard config.enabled else { return [] }
        // Never send recovery or misleading threshold alerts from stale/offline snapshots!
        guard isOnline && !isStale else { return [] }

        var alerts: [AlertNotificationPayload] = []

        for snap in snapshots {
            guard let remaining = snap.remainingPercent, let used = snap.usedPercent else { continue }
            let resetEpoch = snap.resetsAt?.timeIntervalSince1970
            let resetBucket = resetEpoch.map { String(Int64($0 / 60)) } ?? "noreset"

            // 1. Threshold < 5%
            if config.low5Enabled && remaining <= 5.0 {
                let dedupKey = "\(snap.provider.rawValue)|\(snap.accountHash)|\(snap.poolId)|\(snap.windowId)|low5|\(resetBucket)"
                if (try? await store.hasAlertFired(dedupKey: dedupKey)) == false {
                    try? await store.recordAlertFired(
                        dedupKey: dedupKey,
                        provider: snap.provider,
                        accountHash: snap.accountHash,
                        poolId: snap.poolId,
                        windowId: snap.windowId,
                        thresholdKind: "low5",
                        windowResetEpoch: resetEpoch,
                        triggeredAt: now
                    )
                    alerts.append(AlertNotificationPayload(
                        id: dedupKey,
                        provider: snap.provider,
                        accountHash: snap.accountHash,
                        poolId: snap.poolId,
                        windowId: snap.windowId,
                        kind: "low5",
                        title: "\(snap.provider.displayName) 额度告急（剩余 \(Int(remaining.rounded()))%）",
                        body: "\(snap.poolName) · \(snap.windowLabel)即将耗尽，预计 \(PulseDateHelpers.formatLocalClock(snap.resetsAt, now: now)) 重置。"
                    ))
                }
            }
            // 2. Threshold < 20%
            else if config.low20Enabled && remaining <= 20.0 {
                let dedupKey = "\(snap.provider.rawValue)|\(snap.accountHash)|\(snap.poolId)|\(snap.windowId)|low20|\(resetBucket)"
                if (try? await store.hasAlertFired(dedupKey: dedupKey)) == false {
                    try? await store.recordAlertFired(
                        dedupKey: dedupKey,
                        provider: snap.provider,
                        accountHash: snap.accountHash,
                        poolId: snap.poolId,
                        windowId: snap.windowId,
                        thresholdKind: "low20",
                        windowResetEpoch: resetEpoch,
                        triggeredAt: now
                    )
                    alerts.append(AlertNotificationPayload(
                        id: dedupKey,
                        provider: snap.provider,
                        accountHash: snap.accountHash,
                        poolId: snap.poolId,
                        windowId: snap.windowId,
                        kind: "low20",
                        title: "\(snap.provider.displayName) 额度偏低（剩余 \(Int(remaining.rounded()))%）",
                        body: "\(snap.poolName) · \(snap.windowLabel)剩余不足 20%，预计 \(PulseDateHelpers.formatLocalClock(snap.resetsAt, now: now)) 重置。"
                    ))
                }
            }

            // 3. Quota recovery detection (requires fresh confirmed read with resetAt present)
            if let curReset = snap.resetsAt {
                let baselineKey = "\(snap.provider.rawValue)|\(snap.accountHash)|\(snap.poolId)|\(snap.windowId)"
                let prev = try? await store.fetchResetBaseline(key: baselineKey)

                var shouldFireRecovery = false
                var storedResetEpoch = curReset.timeIntervalSince1970

                if let prev, let prevUsed = prev.lastUsedPercent, let prevResetEpoch = prev.lastResetEpoch {
                    let drop = prevUsed - used
                    let resetAdvanced = curReset.timeIntervalSince1970 > prevResetEpoch + Self.resetAdvanceToleranceSeconds
                    let cooldownPassed = prev.lastAlertEpoch.map { now.timeIntervalSince1970 - $0 >= Self.recoveryCooldownSeconds } ?? true

                    // Antigravity sliding-deadline guard: suppress rollover while previous reset deadline hasn't passed.
                    let slidingGuardBlocked = snap.provider == .antigravity && now.timeIntervalSince1970 < prevResetEpoch && drop < Self.minDropPercentagePoints
                    if slidingGuardBlocked {
                        storedResetEpoch = min(prevResetEpoch, curReset.timeIntervalSince1970)
                    } else if config.resetRecoveryEnabled && cooldownPassed && drop >= Self.minDropPercentagePoints && resetAdvanced {
                        shouldFireRecovery = true
                    }
                }

                let newAlertEpoch = shouldFireRecovery ? now.timeIntervalSince1970 : prev?.lastAlertEpoch
                try? await store.upsertResetBaseline(ResetBaselineRecord(
                    baselineKey: baselineKey,
                    provider: snap.provider,
                    accountHash: snap.accountHash,
                    poolId: snap.poolId,
                    windowId: snap.windowId,
                    lastUsedPercent: used,
                    lastResetEpoch: storedResetEpoch,
                    lastAlertEpoch: newAlertEpoch
                ))

                if shouldFireRecovery {
                    let dedupKey = "\(baselineKey)|recovery|\(Int64(curReset.timeIntervalSince1970 / 60))"
                    if (try? await store.hasAlertFired(dedupKey: dedupKey)) == false {
                        try? await store.recordAlertFired(
                            dedupKey: dedupKey,
                            provider: snap.provider,
                            accountHash: snap.accountHash,
                            poolId: snap.poolId,
                            windowId: snap.windowId,
                            thresholdKind: "recovery",
                            windowResetEpoch: curReset.timeIntervalSince1970,
                            triggeredAt: now
                        )
                        alerts.append(AlertNotificationPayload(
                            id: dedupKey,
                            provider: snap.provider,
                            accountHash: snap.accountHash,
                            poolId: snap.poolId,
                            windowId: snap.windowId,
                            kind: "recovery",
                            title: "\(snap.provider.displayName) 额度已恢复",
                            body: "\(snap.poolName) · \(snap.windowLabel)现已确认恢复至 \(Int(remaining.rounded()))% 剩余。"
                        ))
                    }
                }
            }
        }

        return alerts
    }
}
