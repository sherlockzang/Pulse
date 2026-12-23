import Foundation

/// Pure refresh policy state machine:
/// - Marks a provider `.stale` after **2 consecutive missed expected refreshes**.
/// - Exponential backoff: 60s -> 120s -> 300s -> 900s (or honors HTTP `Retry-After`).
/// - Prevents overlapping refreshes for the same provider.
public actor RefreshCoordinator {
    public static let defaultIntervalSeconds: TimeInterval = 60
    private static let backoffSchedule: [TimeInterval] = [60, 120, 300, 900]

    private var lastAttempt: [ProviderID: Date] = [:]
    private var lastSuccess: [ProviderID: Date] = [:]
    private var missedCounts: [ProviderID: Int] = [:]
    private var nextAllowedAt: [ProviderID: Date] = [:]
    private var inFlight: Set<ProviderID> = []

    public init() {}

    public func canRefresh(_ provider: ProviderID, now: Date, force: Bool) -> Bool {
        if inFlight.contains(provider) { return false }
        if force { return true }
        if let next = nextAllowedAt[provider], now < next { return false }
        return true
    }

    // Reserve the slot without an actor suspension between checking and claiming.
    public func claimRefresh(_ provider: ProviderID, now: Date, force: Bool) -> Bool {
        guard canRefresh(provider, now: now, force: force) else { return false }
        beginRefresh(provider, now: now)
        return true
    }

    public func beginRefresh(_ provider: ProviderID, now: Date) {
        inFlight.insert(provider)
        lastAttempt[provider] = now
    }

    public func completeRefresh(
        _ provider: ProviderID,
        result: ProviderFetchResult,
        interval: TimeInterval = RefreshCoordinator.defaultIntervalSeconds,
        now: Date
    ) -> ProviderHealthRecord {
        inFlight.remove(provider)
        switch result.status {
        case .normal:
            lastSuccess[provider] = now
            missedCounts[provider] = 0
            nextAllowedAt[provider] = now.addingTimeInterval(max(15, interval))
            return ProviderHealthRecord(
                provider: provider,
                status: .normal,
                sourceLabel: result.sourceLabel,
                lastAttemptAt: now,
                lastSuccessAt: now,
                missedRefreshes: 0,
                retryAfter: nil,
                errorMessage: nil,
                diagnosticsDetail: result.diagnosticsDetail
            )

        case .disconnected, .permissionDenied, .unsupported:
            // Preserve lastSuccess timestamp, avoid aggressive hammering on auth/missing-CLI states.
            let missed = (missedCounts[provider] ?? 0) + 1
            missedCounts[provider] = missed
            let delay = result.status == .unsupported ? 3600 : max(interval, 300)
            nextAllowedAt[provider] = now.addingTimeInterval(result.pacesItself ? max(15, interval) : delay)
            return ProviderHealthRecord(
                provider: provider,
                status: result.status,
                sourceLabel: result.sourceLabel,
                lastAttemptAt: now,
                lastSuccessAt: lastSuccess[provider],
                missedRefreshes: missed,
                retryAfter: result.retryAfter,
                errorMessage: result.errorMessage,
                diagnosticsDetail: result.diagnosticsDetail
            )

        case .stale:
            let missed = (missedCounts[provider] ?? 0) + 1
            missedCounts[provider] = missed
            let backoffIdx = min(max(missed - 1, 0), Self.backoffSchedule.count - 1)
            let fallbackNext = now.addingTimeInterval(Self.backoffSchedule[backoffIdx])
            let retryNext = result.retryAfter.map { max($0, now.addingTimeInterval(15)) } ?? fallbackNext
            nextAllowedAt[provider] = result.pacesItself ? now.addingTimeInterval(max(15, interval)) : retryNext
            // Continuous 2 missed expected refreshes guarantees `.stale` marker.
            let effectiveStatus: ProviderHealthStatus = missed >= 2 ? .stale : (lastSuccess[provider] != nil ? .normal : .stale)
            return ProviderHealthRecord(
                provider: provider,
                status: effectiveStatus,
                sourceLabel: result.sourceLabel,
                lastAttemptAt: now,
                lastSuccessAt: lastSuccess[provider],
                missedRefreshes: missed,
                retryAfter: result.pacesItself ? result.retryAfter : retryNext,
                errorMessage: result.errorMessage,
                diagnosticsDetail: result.diagnosticsDetail
            )
        }
    }

    public func resetBackoff(for provider: ProviderID? = nil) {
        if let provider {
            nextAllowedAt[provider] = nil
        } else {
            nextAllowedAt.removeAll()
        }
    }

    /// Evaluates whether a known quota window's countdown just expired and needs confirmation refresh.
    public func windowsNeedingResetConfirmation(_ windows: [QuotaWindowSnapshot], now: Date) -> Set<ProviderID> {
        var needed = Set<ProviderID>()
        for w in windows {
            if let reset = w.resetsAt, now >= reset, w.capturedAt < reset {
                needed.insert(w.provider)
            }
        }
        return needed
    }
}
