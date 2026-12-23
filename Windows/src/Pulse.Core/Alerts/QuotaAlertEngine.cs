using Pulse.Core.Domain;
using Pulse.Core.Localization;
using Pulse.Core.Storage;

namespace Pulse.Core.Alerts;

/// <summary>
/// Alert engine (parity with macOS v3.2.0):
/// - Off by default; online fresh readings only.
/// - Per-window cycle tracking (`cycle` row in alert_dedup) so early resets emit recovery and re-arm low alerts cleanly.
/// - Multi-account guard prevents false recoveries when two accounts share a name with staggered windows.
/// - Combined low + exhaustion alert message, plus ExhaustionLead (Early / Late) and UnusualUsage detection.
/// </summary>
public sealed class QuotaAlertEngine
{
    public const double MinDropPercentagePoints = 5.0;
    public const double ResetDriftSeconds = 300.0;
    public const double RecoveryCooldownSeconds = 3600.0;
    public const double LowUsedPercent = 80.0;

    public async Task<IReadOnlyList<AlertNotificationPayload>> EvaluateAsync(
        IReadOnlyList<QuotaWindowSnapshot> snapshots,
        AlertsConfig config,
        bool isOnline,
        bool isStale,
        PulseSqliteStore store,
        DateTimeOffset now,
        IReadOnlyDictionary<string, DateTimeOffset>? exhaustionByWindowId = null,
        CancellationToken ct = default)
    {
        if (!config.Enabled || !isOnline || isStale) return [];
        var outList = new List<AlertNotificationPayload>();

        foreach (var snap in snapshots)
        {
            if (snap.IsEmptyPool) continue;
            var rem = snap.EffectiveRemainingPercent;
            var used = snap.EffectiveUsedPercent;
            if (!rem.HasValue || !used.HasValue) continue;

            var place = PulseLocalization.L("%@ · %@", snap.PoolName, snap.WindowLabel);
            var resetText = PulseDateHelpers.FormatLocalClock(snap.ResetsAt, now);
            var leftText = $"{Math.Clamp(rem.Value, 0, 100):F0}";

            DateTimeOffset? end = null;
            if (exhaustionByWindowId is not null && exhaustionByWindowId.TryGetValue(snap.Id, out var explicitEnd) && explicitEnd > now)
                end = explicitEnd;
            else if (snap.ProjectedExhaustion() is { } proj && proj > now)
                end = proj;
            var endText = end.HasValue ? PulseDateHelpers.CompactCountdown(end.Value, now) : null;

            // Cycle tracking ALWAYS runs first regardless of which individual alert toggles are enabled.
            var recovered = await FollowCycleAsync(snap, used.Value, config, store, now, ct).ConfigureAwait(false);

            var toldLow = false;
            AlertKind? low = rem.Value <= 5.0 && config.Low5Enabled
                ? AlertKind.Low5
                : rem.Value <= 20.0 && config.Low20Enabled
                    ? AlertKind.Low20
                    : null;

            if (low.HasValue && await ClaimAsync(low.Value, snap, store, now, ct).ConfigureAwait(false))
            {
                toldLow = true;
                var title = low.Value == AlertKind.Low5
                    ? PulseLocalization.L("%@ 额度告急（剩余 %@%）", snap.Provider.DisplayName(), leftText)
                    : PulseLocalization.L("%@ 额度偏低（剩余 %@%）", snap.Provider.DisplayName(), leftText);
                string body;
                if (!snap.ResetsAt.HasValue)
                    body = PulseLocalization.L("%@即将用完。", place);
                else if (endText is not null)
                    body = PulseLocalization.L("%@按当前速度约 %@ 后用尽，%@ 重置。", place, endText, resetText);
                else
                    body = PulseLocalization.L("%@将于 %@ 重置。", place, resetText);
                outList.Add(MakePayload(low.Value, snap, title, body));
            }

            if (config.PredictiveBurnRateEnabled && end.HasValue && endText is not null
                && IsDue(end.Value, snap, config.ExhaustionLead, now)
                && await ClaimAsync(AlertKind.BurnRate, snap, store, now, ct).ConfigureAwait(false)
                && !toldLow)
            {
                outList.Add(MakePayload(AlertKind.BurnRate, snap,
                    PulseLocalization.L("%@ · 预计提前用尽", snap.Provider.DisplayName()),
                    PulseLocalization.L("%@按当前速度约 %@ 后用尽，%@ 才重置。", place, endText, resetText)));
            }

            if (recovered && await ClaimAsync(AlertKind.Recovery, snap, store, now, ct).ConfigureAwait(false))
            {
                outList.Add(MakePayload(AlertKind.Recovery, snap,
                    PulseLocalization.L("%@ 额度已恢复", snap.Provider.DisplayName()),
                    PulseLocalization.L("%@现在剩余 %@%，下次重置 %@。", place, leftText, resetText)));
            }
        }

        return outList;
    }

    public async Task<IReadOnlyList<AlertNotificationPayload>> EvaluateUnusualUsageAsync(
        IReadOnlySet<ProviderId> providers,
        AlertsConfig config,
        PulseSqliteStore store,
        TokenUnitStyle unit,
        DateTimeOffset now,
        TimeZoneInfo? tz = null,
        CancellationToken ct = default)
    {
        if (!config.Enabled || !config.UnusualUsageEnabled || providers.Count == 0) return [];
        Dictionary<ProviderId, Dictionary<int, long>> hours;
        try { hours = await store.FetchRecentHoursAsync(now, UnusualUsage.HistoryDays, ct).ConfigureAwait(false); }
        catch { return []; }

        var day = PulseDateHelpers.ToLocalDay(now, tz);
        var alerts = new List<AlertNotificationPayload>();
        foreach (var provider in providers.OrderBy(p => p.ToIdString(), StringComparer.Ordinal))
        {
            if (!hours.TryGetValue(provider, out var provHours)) continue;
            var found = UnusualUsage.Evaluate(provider, provHours, config.UnusualUsageLevel);
            if (found is null) continue;
            var alert = found.Notification(day, unit);
            if (await store.HasAlertFiredAsync(alert.Id, ct).ConfigureAwait(false)) continue;
            await store.RecordAlertFiredAsync(alert.Id, provider, "", "", "", alert.Kind, null, now, ct).ConfigureAwait(false);
            alerts.Add(alert);
        }
        return alerts;
    }

    public static bool IsDue(DateTimeOffset end, QuotaWindowSnapshot window, ExhaustionLead lead, DateTimeOffset now)
    {
        if (lead != ExhaustionLead.Late) return true;
        var limitSeconds = (window.WindowMinutes ?? 0) > 24 * 60 ? 86_400.0 : 3_600.0;
        return (end - now).TotalSeconds <= limitSeconds;
    }

    private static string BaseKey(QuotaWindowSnapshot snap) =>
        $"{snap.Provider.ToIdString()}|{snap.AccountHash}|{snap.PoolId}|{snap.WindowId}";

    private static string AlertKey(AlertKind kind, QuotaWindowSnapshot snap) =>
        $"{BaseKey(snap)}|{kind.ToIdString()}|{(snap.ResetsAt.HasValue ? ((long)(snap.ResetsAt.Value.ToUnixTimeSeconds() / 60)).ToString() : "noreset")}";

    private static AlertNotificationPayload MakePayload(AlertKind kind, QuotaWindowSnapshot snap, string title, string body) =>
        new(AlertKey(kind, snap), snap.Provider, snap.AccountHash, snap.PoolId, snap.WindowId, kind.ToIdString(), title, body);

    private static async Task<bool> ClaimAsync(AlertKind kind, QuotaWindowSnapshot snap, PulseSqliteStore store, DateTimeOffset now, CancellationToken ct)
    {
        var key = AlertKey(kind, snap);
        if (await store.HasAlertFiredAsync(key, ct).ConfigureAwait(false)) return false;
        if (await store.WasAlertSentAsync(kind.ToIdString(), snap, ResetDriftSeconds, ct).ConfigureAwait(false)) return false;
        await store.RecordAlertFiredAsync(key, snap.Provider, snap.AccountHash, snap.PoolId, snap.WindowId, kind.ToIdString(), snap.ResetsAt?.ToUnixTimeSeconds(), now, ct).ConfigureAwait(false);
        return true;
    }

    private static async Task<bool> FollowCycleAsync(QuotaWindowSnapshot snap, double used, AlertsConfig config, PulseSqliteStore store, DateTimeOffset now, CancellationToken ct)
    {
        if (!snap.ResetsAt.HasValue) return false;
        var reset = (double)snap.ResetsAt.Value.ToUnixTimeSeconds();
        var bKey = BaseKey(snap);
        var previous = await store.FetchResetBaselineAsync(bKey, ct).ConfigureAwait(false);
        var begins = !await store.HasAlertCycleAsync(snap, ct).ConfigureAwait(false);
        var recovered = false;
        var storedReset = reset;

        if (previous is not null && previous.LastUsedPercent.HasValue && previous.LastResetEpoch.HasValue)
        {
            var usedBefore = previous.LastUsedPercent.Value;
            var resetBefore = previous.LastResetEpoch.Value;
            var dropped = usedBefore - used >= MinDropPercentagePoints;
            var ended = now.ToUnixTimeSeconds() >= resetBefore;
            var later = reset > resetBefore + ResetDriftSeconds;

            begins = begins || (later && (dropped || ended)) || reset < resetBefore - ResetDriftSeconds;
            if (snap.Provider == ProviderId.Antigravity && !ended && !dropped)
                storedReset = Math.Min(resetBefore, reset);

            var cooledDown = !previous.LastAlertEpoch.HasValue || (now.ToUnixTimeSeconds() - previous.LastAlertEpoch.Value) >= RecoveryCooldownSeconds;
            if (config.ResetRecoveryEnabled && dropped && later && cooledDown && (!config.RecoveryOnlyAfterLow || usedBefore >= LowUsedPercent))
                recovered = ended || await BeganSinceLastReadingAsync(snap, resetBefore, store, ct).ConfigureAwait(false);
        }

        if (begins)
        {
            await store.RecordAlertFiredAsync(
                $"{bKey}|{PulseSqliteStore.AlertCycleKind}",
                snap.Provider, snap.AccountHash, snap.PoolId, snap.WindowId,
                PulseSqliteStore.AlertCycleKind, reset, now, ct).ConfigureAwait(false);
        }

        await store.UpsertResetBaselineAsync(new ResetBaselineRecord(
            bKey, snap.Provider, snap.AccountHash, snap.PoolId, snap.WindowId,
            used, storedReset, recovered ? now.ToUnixTimeSeconds() : previous?.LastAlertEpoch), ct).ConfigureAwait(false);
        return recovered;
    }

    private static async Task<bool> BeganSinceLastReadingAsync(QuotaWindowSnapshot snap, double resetBefore, PulseSqliteStore store, CancellationToken ct)
    {
        if (!snap.ResetsAt.HasValue || !snap.WindowMinutes.HasValue) return true;
        var seen = await store.LastQuotaReadingAsync(snap, resetBefore, ResetDriftSeconds, ct).ConfigureAwait(false);
        if (!seen.HasValue) return true;
        // Allow 10m rounding slack for providers that floor window starts.
        return snap.ResetsAt.Value.AddMinutes(-snap.WindowMinutes.Value) >= seen.Value.AddMinutes(-10);
    }
}
