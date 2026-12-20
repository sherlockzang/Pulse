using Pulse.Core.Domain;
using Pulse.Core.Storage;

namespace Pulse.Core.Alerts;

public sealed class QuotaAlertEngine
{
    public async Task<IReadOnlyList<AlertNotificationPayload>> EvaluateAsync(
        IReadOnlyList<QuotaWindowSnapshot> snapshots,
        AlertsConfig config,
        bool isOnline,
        bool isStale,
        PulseSqliteStore store,
        DateTimeOffset now,
        CancellationToken ct = default)
    {
        if (!config.Enabled || !isOnline || isStale) return [];
        var outList = new List<AlertNotificationPayload>();

        foreach (var w in snapshots)
        {
            if (w.IsEmptyPool) continue;
            var rem = w.EffectiveRemainingPercent;
            var used = w.EffectiveUsedPercent;
            if (!rem.HasValue || !used.HasValue) continue;

            var resetBucket = w.ResetsAt.HasValue ? ((long)(w.ResetsAt.Value.ToUnixTimeSeconds() / 60)).ToString() : "noreset";

            // Low-quota thresholds (low5 takes precedence over low20)
            if (config.Low5Enabled && rem.Value <= 5.0)
            {
                var key = $"{w.Provider.ToIdString()}|{w.AccountHash}|{w.PoolId}|{w.WindowId}|low5|{resetBucket}";
                if (!await store.HasAlertFiredAsync(key, ct).ConfigureAwait(false))
                {
                    await store.RecordAlertFiredAsync(key, w.Provider, w.AccountHash, w.PoolId, w.WindowId, "low5", w.ResetsAt?.ToUnixTimeSeconds(), now, ct).ConfigureAwait(false);
                    outList.Add(new AlertNotificationPayload(key, w.Provider, w.AccountHash, w.PoolId, w.WindowId, "low5",
                        $"{w.Provider.DisplayName()} · 额度告急", $"{w.PoolName} {w.WindowLabel} 仅剩 {rem.Value:F0}%。"));
                }
            }
            else if (config.Low20Enabled && rem.Value <= 20.0)
            {
                var key = $"{w.Provider.ToIdString()}|{w.AccountHash}|{w.PoolId}|{w.WindowId}|low20|{resetBucket}";
                if (!await store.HasAlertFiredAsync(key, ct).ConfigureAwait(false))
                {
                    await store.RecordAlertFiredAsync(key, w.Provider, w.AccountHash, w.PoolId, w.WindowId, "low20", w.ResetsAt?.ToUnixTimeSeconds(), now, ct).ConfigureAwait(false);
                    outList.Add(new AlertNotificationPayload(key, w.Provider, w.AccountHash, w.PoolId, w.WindowId, "low20",
                        $"{w.Provider.DisplayName()} · 低额度提醒", $"{w.PoolName} {w.WindowLabel} 剩余 {rem.Value:F0}%。"));
                }
            }

            // Predictive burn-rate alert
            if (config.PredictiveBurnRateEnabled && w.IsAtRisk(now))
            {
                var ex = w.ProjectedExhaustion();
                var cd = PulseDateHelpers.CompactCountdown(ex, now);
                if (cd is not null)
                {
                    var key = $"burn:{w.Id}:{resetBucket}";
                    if (!await store.HasAlertFiredAsync(key, ct).ConfigureAwait(false))
                    {
                        await store.RecordAlertFiredAsync(key, w.Provider, w.AccountHash, w.PoolId, w.WindowId, "burn_rate", w.ResetsAt?.ToUnixTimeSeconds(), now, ct).ConfigureAwait(false);
                        outList.Add(new AlertNotificationPayload(key, w.Provider, w.AccountHash, w.PoolId, w.WindowId, "burn_rate",
                            $"{w.Provider.DisplayName()} · 消耗过快", $"按当前速率，{w.PoolName} {w.WindowLabel} 预计 {cd} 后耗尽（早于重置）。"));
                    }
                }
            }

            // Reset recovery detection with 1h cooldown + Antigravity sliding-deadline guard
            if (w.ResetsAt.HasValue)
            {
                var bKey = $"{w.Provider.ToIdString()}|{w.AccountHash}|{w.PoolId}|{w.WindowId}";
                var prev = await store.FetchResetBaselineAsync(bKey, ct).ConfigureAwait(false);
                var curReset = (double)w.ResetsAt.Value.ToUnixTimeSeconds();
                double? newAlertEpoch = prev?.LastAlertEpoch;
                double savedResetEpoch = curReset;

                if (prev is not null && prev.LastUsedPercent.HasValue && prev.LastResetEpoch.HasValue)
                {
                    var drop = prev.LastUsedPercent.Value - used.Value;
                    // Antigravity sliding-deadline guard
                    if (w.Provider == ProviderId.Antigravity && now.ToUnixTimeSeconds() < prev.LastResetEpoch.Value && drop < 5.0)
                    {
                        savedResetEpoch = Math.Min(prev.LastResetEpoch.Value, curReset);
                    }
                    else if (config.ResetRecoveryEnabled && drop >= 5.0 && curReset > prev.LastResetEpoch.Value + 60)
                    {
                        var cooldownOk = prev.LastAlertEpoch is null || (now.ToUnixTimeSeconds() - prev.LastAlertEpoch.Value) >= 3600;
                        if (cooldownOk)
                        {
                            var recKey = $"recovery:{bKey}:{(long)curReset}";
                            if (!await store.HasAlertFiredAsync(recKey, ct).ConfigureAwait(false))
                            {
                                newAlertEpoch = now.ToUnixTimeSeconds();
                                await store.RecordAlertFiredAsync(recKey, w.Provider, w.AccountHash, w.PoolId, w.WindowId, "recovery", w.ResetsAt?.ToUnixTimeSeconds(), now, ct).ConfigureAwait(false);
                                outList.Add(new AlertNotificationPayload(recKey, w.Provider, w.AccountHash, w.PoolId, w.WindowId, "recovery",
                                    $"{w.Provider.DisplayName()} · 额度已重置", $"{w.PoolName} {w.WindowLabel} 已恢复至剩余 {rem.Value:F0}%。"));
                            }
                        }
                    }
                }

                await store.UpsertResetBaselineAsync(new ResetBaselineRecord(
                    bKey, w.Provider, w.AccountHash, w.PoolId, w.WindowId, used.Value, savedResetEpoch, newAlertEpoch), ct).ConfigureAwait(false);
            }
        }

        return outList;
    }
}
