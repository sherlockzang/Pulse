using System.Text.Json;
using Pulse.Core.Abstractions;
using Pulse.Core.Domain;
using Pulse.Core.Parsing;
using Pulse.Core.Quota;
using Pulse.Core.Storage;

namespace Pulse.Core.Providers;

/// <summary>
/// Codex adapter: local rollout logs + optional read-only WHAM usage & reset cards API.
/// Reset cards are strictly GET-only, never redeemed, and never store grant IDs.
/// </summary>
public sealed class CodexProviderAdapter : IProviderAdapter
{
    private readonly PulseSqliteStore _store;
    private readonly IProviderPathResolver _paths;
    private readonly IPulseHttpClient _http;
    private readonly ICredentialStore _creds;
    private readonly Func<bool> _onlineEnabled;
    private readonly Func<bool> _autoAuthEnabled;

    private ResetCacheEntry? _resetCache;
    private DateTimeOffset? _backoffUntil;

    private sealed record ResetCacheEntry(
        string AccountHash,
        int ExpectedCount,
        CodexResetCards Cards,
        DateTimeOffset CheckedAt,
        bool Complete);

    public ProviderId ProviderId => ProviderId.Codex;

    public CodexProviderAdapter(
        PulseSqliteStore store,
        IProviderPathResolver paths,
        IPulseHttpClient http,
        ICredentialStore creds,
        Func<bool> onlineEnabled,
        Func<bool> autoAuthEnabled)
    {
        _store = store;
        _paths = paths;
        _http = http;
        _creds = creds;
        _onlineEnabled = onlineEnabled;
        _autoAuthEnabled = autoAuthEnabled;
    }

    public async Task<ProviderSyncResult> SyncLocalSessionsAsync(CancellationToken ct = default)
    {
        var roots = _paths.GetCodexSessionRoots();
        var files = CodexJsonlParser.DiscoverSessionFiles(roots);
        var parsedCount = 0;
        var eventsCount = 0;
        var latestQuotas = new Dictionary<string, QuotaWindowSnapshot>(StringComparer.Ordinal);

        foreach (var file in files)
        {
            ct.ThrowIfCancellationRequested();
            try
            {
                var prev = await _store.FetchCursorAsync(file, ct).ConfigureAwait(false);
                var result = CodexJsonlParser.ParseFile(file, prev, _paths);
                if (result is null) continue;
                parsedCount++;
                if (result.DidResetFile)
                    await _store.DeleteUsageEventsForSessionAsync(ProviderId.Codex, result.SessionId, ct).ConfigureAwait(false);
                if (result.Events.Count > 0)
                {
                    await _store.UpsertUsageEventsAsync(result.Events, ct).ConfigureAwait(false);
                    eventsCount += result.Events.Count;
                }
                await _store.UpsertCursorAsync(result.NewCursor, ct).ConfigureAwait(false);
                foreach (var q in result.Quotas)
                {
                    var key = $"{q.AccountHash}:{q.PoolId}:{q.WindowId}";
                    if (!latestQuotas.TryGetValue(key, out var existing) || q.CapturedAt >= existing.CapturedAt)
                        latestQuotas[key] = q;
                }
            }
            catch
            {
                // Skip unreadable individual session file without aborting scan.
            }
        }

        return new ProviderSyncResult(ProviderId.Codex, files.Count, parsedCount, eventsCount, latestQuotas.Values.ToList());
    }

    public async Task<ProviderFetchResult> FetchQuotaAsync(DateTimeOffset now, CancellationToken ct = default)
    {
        var sync = await SyncLocalSessionsAsync(ct).ConfigureAwait(false);

        if (_onlineEnabled() && (_backoffUntil is null || now >= _backoffUntil.Value))
        {
            var (token, accountId) = ReadAuth();
            if (!string.IsNullOrEmpty(token))
            {
                try
                {
                    var headers = BuildWhamHeaders(token, accountId);
                    var resp = await _http.SendAsync(new PulseHttpRequest("GET", new Uri("https://chatgpt.com/backend-api/wham/usage"), headers, null, 12), ct).ConfigureAwait(false);
                    if (resp.StatusCode == 429)
                    {
                        var retryAfter = TimeSpan.FromSeconds(120);
                        if (resp.Headers.TryGetValue("Retry-After", out var ra) && int.TryParse(ra, out var secs) && secs > 0)
                            retryAfter = TimeSpan.FromSeconds(Math.Min(secs, 3600));
                        _backoffUntil = now + retryAfter;
                        return FallbackLocalOrStatus(sync, ProviderHealthStatus.Stale, "Codex 请求受限（已退避）", $"HTTP 429，{retryAfter.TotalSeconds:F0}s 后重试");
                    }
                    if (resp.StatusCode is 401 or 403)
                    {
                        _resetCache = null;
                        return FallbackLocalOrStatus(sync, ProviderHealthStatus.PermissionDenied, "Codex 登录状态已失效（仅本地日志）", "HTTP " + resp.StatusCode);
                    }
                    if (resp.StatusCode is >= 200 and < 300)
                    {
                        var acctHash = PulseCrypto.AnonymousHash(accountId ?? "codex-online");
                        var (initialWindows, embedded) = CodexQuotaMapper.FromWhamUsage(resp.Body, resp.Headers, acctHash, now);
                        CodexResetCards? details = null;
                        if (embedded is { Count: > 0 } && embedded.Dates.Count != embedded.Count)
                        {
                            details = await FetchResetDetailsCachedAsync(acctHash, embedded.Count, headers, now, ct).ConfigureAwait(false);
                        }
                        if (details is not null)
                        {
                            (initialWindows, _) = CodexQuotaMapper.FromWhamUsage(resp.Body, resp.Headers, acctHash, now, details);
                        }
                        if (initialWindows.Count > 0)
                        {
                            return new ProviderFetchResult(ProviderId.Codex, ProviderHealthStatus.Normal, "Codex 实时额度（只读）", initialWindows);
                        }
                    }
                }
                catch (Exception ex)
                {
                    return FallbackLocalOrStatus(sync, ProviderHealthStatus.Stale, "Codex 在线查询暂不可用", ex.Message);
                }
            }
        }

        var local = sync.LocalQuotas.Count > 0
            ? sync.LocalQuotas
            : await _store.FetchLatestQuotaSnapshotsAsync(ProviderId.Codex, ct).ConfigureAwait(false);

        if (local.Count > 0)
        {
            var status = _onlineEnabled() ? ProviderHealthStatus.Stale : ProviderHealthStatus.Normal;
            var label = _onlineEnabled() ? "本地会话快照（未配置在线凭据）" : "本地会话日志（未开启联网查询）";
            return new ProviderFetchResult(ProviderId.Codex, status, label, local);
        }

        return new ProviderFetchResult(ProviderId.Codex, ProviderHealthStatus.Disconnected, "本地会话日志", [], ErrorMessage: "尚未检测到 Codex 额度记录");
    }

    private ProviderFetchResult FallbackLocalOrStatus(ProviderSyncResult sync, ProviderHealthStatus status, string source, string err)
    {
        return new ProviderFetchResult(ProviderId.Codex, status, source, sync.LocalQuotas, ErrorMessage: err);
    }

    private async Task<CodexResetCards?> FetchResetDetailsCachedAsync(
        string accountHash, int expectedCount, Dictionary<string, string> headers, DateTimeOffset now, CancellationToken ct)
    {
        if (_resetCache is not null
            && _resetCache.AccountHash == accountHash
            && _resetCache.ExpectedCount == expectedCount)
        {
            var crossedExpiry = _resetCache.Cards.Dates.Any(d => _resetCache.CheckedAt < d && d <= now);
            var ttl = _resetCache.Complete ? TimeSpan.FromHours(1) : TimeSpan.FromMinutes(5);
            if (!crossedExpiry && (now - _resetCache.CheckedAt) < ttl)
                return _resetCache.Cards;
        }

        try
        {
            var resp = await _http.SendAsync(new PulseHttpRequest("GET", new Uri("https://chatgpt.com/backend-api/wham/rate-limit-reset-credits"), headers, null, 8), ct).ConfigureAwait(false);
            if (resp.StatusCode is 401 or 403)
            {
                _resetCache = null;
                return null;
            }
            if (resp.StatusCode is >= 200 and < 300)
            {
                using var doc = JsonDocument.Parse(resp.Body);
                var parsed = CodexResetCards.Parse(doc.RootElement);
                if (parsed is not null && parsed.Count == expectedCount)
                {
                    var complete = parsed.Dates.Count == expectedCount;
                    _resetCache = new ResetCacheEntry(accountHash, expectedCount, parsed, now, complete);
                    return parsed;
                }
            }
        }
        catch { }

        // Reuse prior cache on transient failure ONLY if none of its dates have expired
        if (_resetCache is not null && _resetCache.AccountHash == accountHash && _resetCache.ExpectedCount == expectedCount
            && _resetCache.Cards.Dates.All(d => d > now))
        {
            return _resetCache.Cards;
        }
        return null;
    }

    private (string? Token, string? AccountId) ReadAuth()
    {
        var kcToken = _creds.Read("codex.oauth.accessToken");
        var kcAcct = _creds.Read("codex.oauth.accountId");
        if (!string.IsNullOrWhiteSpace(kcToken)) return (kcToken, kcAcct);
        if (!_autoAuthEnabled()) return (null, null);

        foreach (var path in _paths.GetCodexAuthFiles())
        {
            if (!File.Exists(path)) continue;
            try
            {
                using var doc = JsonDocument.Parse(File.ReadAllBytes(path));
                var root = doc.RootElement;
                if (root.TryGetProperty("tokens", out var tokens) && tokens.ValueKind == JsonValueKind.Object)
                {
                    var t = CodexQuotaMapper.GetString(tokens, "access_token");
                    var a = CodexQuotaMapper.GetString(tokens, "account_id");
                    if (!string.IsNullOrWhiteSpace(t)) return (t, a);
                }
                var topToken = CodexQuotaMapper.GetString(root, "access_token") ?? CodexQuotaMapper.GetString(root, "OPENAI_API_KEY");
                if (!string.IsNullOrWhiteSpace(topToken)) return (topToken, null);
            }
            catch { }
        }
        return (null, null);
    }

    private static Dictionary<string, string> BuildWhamHeaders(string token, string? accountId)
    {
        var h = new Dictionary<string, string>
        {
            ["Authorization"] = $"Bearer {token}",
            ["Accept"] = "application/json",
            ["OpenAI-Beta"] = "codex-1",
            ["originator"] = "Codex Desktop"
        };
        if (!string.IsNullOrWhiteSpace(accountId))
            h["ChatGPT-Account-Id"] = accountId;
        return h;
    }
}
