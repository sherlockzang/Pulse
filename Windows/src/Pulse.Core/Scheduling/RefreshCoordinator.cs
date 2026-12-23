using Pulse.Core.Domain;

namespace Pulse.Core.Scheduling;

public sealed class RefreshCoordinator
{
    private static readonly int[] BackoffSeconds = [60, 120, 300, 900];
    private readonly object _lock = new();
    private readonly HashSet<ProviderId> _inFlight = [];
    private readonly Dictionary<ProviderId, DateTimeOffset> _nextAllowed = new();
    private readonly Dictionary<ProviderId, int> _missed = new();
    private readonly Dictionary<ProviderId, DateTimeOffset> _lastSuccess = new();
    private readonly Dictionary<ProviderId, DateTimeOffset> _lastAttempt = new();

    public bool TryBeginRefresh(ProviderId provider, DateTimeOffset now, bool force)
    {
        lock (_lock)
        {
            if (_inFlight.Contains(provider)) return false;
            if (!force && _nextAllowed.TryGetValue(provider, out var next) && now < next) return false;
            _inFlight.Add(provider);
            _lastAttempt[provider] = now;
            return true;
        }
    }

    public ProviderHealthRecord CompleteRefresh(ProviderId provider, ProviderFetchResult result, double baseIntervalSeconds, DateTimeOffset now)
    {
        lock (_lock)
        {
            _inFlight.Remove(provider);
            var interval = Math.Max(15, baseIntervalSeconds);

            if (result.Status == ProviderHealthStatus.Normal)
            {
                _missed[provider] = 0;
                _lastSuccess[provider] = now;
                _nextAllowed[provider] = now.AddSeconds(interval);
                return new ProviderHealthRecord(provider, ProviderHealthStatus.Normal, result.SourceLabel, now, now, 0, null, null, result.DiagnosticsJson);
            }

            if (result.Status is ProviderHealthStatus.Disconnected or ProviderHealthStatus.PermissionDenied)
            {
                _nextAllowed[provider] = now.AddSeconds(Math.Max(300, result.RetryAfter?.TotalSeconds ?? 300));
                return new ProviderHealthRecord(provider, result.Status, result.SourceLabel, now, _lastSuccess.TryGetValue(provider, out var ls) ? ls : null, _missed.GetValueOrDefault(provider), _nextAllowed[provider], result.ErrorMessage, result.DiagnosticsJson);
            }

            if (result.PacesItself && result.Status == ProviderHealthStatus.Stale)
            {
                // Adapters that pace their own online requests must not delay local usage log scanning by 15m.
                _nextAllowed[provider] = now.AddSeconds(interval);
                return new ProviderHealthRecord(provider, ProviderHealthStatus.Stale, result.SourceLabel, now, _lastSuccess.TryGetValue(provider, out var lastS) ? lastS : null, 0, result.RetryAfter.HasValue ? now + result.RetryAfter.Value : null, result.ErrorMessage, result.DiagnosticsJson);
            }

            if (result.Status == ProviderHealthStatus.Unsupported)
            {
                _nextAllowed[provider] = now.AddSeconds(3600);
                return new ProviderHealthRecord(provider, ProviderHealthStatus.Unsupported, result.SourceLabel, now, null, 0, _nextAllowed[provider], result.ErrorMessage);
            }

            var misses = _missed.GetValueOrDefault(provider) + 1;
            _missed[provider] = misses;
            var backoff = result.RetryAfter?.TotalSeconds ?? BackoffSeconds[Math.Min(misses - 1, BackoffSeconds.Length - 1)];
            backoff = Math.Max(15, backoff);
            _nextAllowed[provider] = now.AddSeconds(backoff);
            var effectiveStatus = misses >= 2 ? ProviderHealthStatus.Stale : result.Status;
            return new ProviderHealthRecord(provider, effectiveStatus, result.SourceLabel, now, _lastSuccess.TryGetValue(provider, out var lastOk) ? lastOk : null, misses, _nextAllowed[provider], result.ErrorMessage, result.DiagnosticsJson);
        }
    }

    public void ResetBackoff()
    {
        lock (_lock)
        {
            _nextAllowed.Clear();
        }
    }

    public HashSet<ProviderId> WindowsNeedingResetConfirmation(IEnumerable<QuotaWindowSnapshot> windows, DateTimeOffset now)
    {
        var set = new HashSet<ProviderId>();
        foreach (var w in windows)
        {
            if (w.ResetsAt.HasValue && w.CapturedAt < w.ResetsAt.Value && w.ResetsAt.Value <= now)
                set.Add(w.Provider);
        }
        return set;
    }
}
