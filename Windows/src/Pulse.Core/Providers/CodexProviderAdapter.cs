using System.Text.Json;
using Pulse.Core.Abstractions;
using Pulse.Core.Domain;
using Pulse.Core.Parsing;
using Pulse.Core.Quota;
using Pulse.Core.Storage;

namespace Pulse.Core.Providers;

/// <summary>
/// Codex multi-account adapter (parity with macOS v2.7.0 + v3.0.0):
/// - Syncs local rollout logs incrementally
/// - Discovers every signed-in Codex account (standard .codex, .config/codex, CODEX_HOME, WSL, AI Switcher, manual CredMan)
/// - Queries each account independently (failure in one never blocks others; signed-out accounts auto-hide)
/// - Reset cards are strictly GET-only, never redeemed, never retain grant IDs, and unknown stays null (never 0).
/// </summary>
public sealed class CodexProviderAdapter : IProviderAdapter
{
    private readonly PulseSqliteStore _store;
    private readonly IProviderPathResolver _paths;
    private readonly IPulseHttpClient _http;
    private readonly ICredentialStore _creds;
    private readonly Func<bool> _onlineEnabled;
    private readonly Func<bool> _autoAuthEnabled;

    private readonly Dictionary<string, ResetCacheEntry> _resetCaches = new(StringComparer.OrdinalIgnoreCase);
    private readonly Dictionary<string, DateTimeOffset> _backoffByAccount = new(StringComparer.OrdinalIgnoreCase);

    private sealed record ResetCacheEntry(
        int ExpectedCount,
        CodexResetCards Cards,
        DateTimeOffset CheckedAt,
        bool Complete);

    private sealed record AccountReadResult(
        IReadOnlyList<QuotaWindowSnapshot> Windows,
        TimeSpan? RetryAfter,
        string? Issue,
        bool AuthDenied);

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
        var errors = new List<string>();
        var latestQuotas = new Dictionary<string, QuotaWindowSnapshot>(StringComparer.Ordinal);

        Dictionary<string, FileCursor> known;
        try
        {
            known = await _store.FetchCursorsAsync(ProviderId.Codex, ct).ConfigureAwait(false);
        }
        catch (Exception ex)
        {
            return new ProviderSyncResult(ProviderId.Codex, files.Count, 0, 0, [], ex.Message);
        }

        var changed = files.Where(f => !CodexJsonlParser.IsUnchanged(f, known.GetValueOrDefault(f))).ToList();
        var maxConcurrency = Math.Max(1, Math.Min(4, Environment.ProcessorCount / 2));
        using var sem = new SemaphoreSlim(maxConcurrency, maxConcurrency);

        var parseTasks = changed.Select(async file =>
        {
            await sem.WaitAsync(ct).ConfigureAwait(false);
            try
            {
                var prev = known.GetValueOrDefault(file);
                var result = await Task.Run(() => CodexJsonlParser.ParseFile(file, prev, _paths), ct).ConfigureAwait(false);
                return (File: file, Result: result, Error: (string?)null);
            }
            catch (Exception ex)
            {
                return (File: file, Result: (CodexParseResult?)null, Error: $"{Path.GetFileName(file)}：{ex.Message}");
            }
            finally
            {
                sem.Release();
            }
        }).ToList();

        var parsedResults = await Task.WhenAll(parseTasks).ConfigureAwait(false);

        // Serial atomic ingestion into SQLite: never deletes unrelated sessions or session rows wholesale.
        foreach (var item in parsedResults)
        {
            ct.ThrowIfCancellationRequested();
            if (item.Error is not null) { errors.Add(item.Error); continue; }
            if (item.Result is not { } result) continue;
            try
            {
                var restating = result.ReadFromStart ? result.ResolvedNamedSessions : null;
                await _store.IngestAsync(result.Events, result.Quotas, result.NewCursor, restating, ct).ConfigureAwait(false);
                parsedCount++;
                eventsCount += result.Events.Count;
                foreach (var q in result.Quotas)
                {
                    var key = $"{q.AccountHash}:{q.PoolId}:{q.WindowId}";
                    if (!latestQuotas.TryGetValue(key, out var existing) || q.CapturedAt >= existing.CapturedAt)
                        latestQuotas[key] = q;
                }
            }
            catch (Exception ex)
            {
                errors.Add($"{Path.GetFileName(item.File)}：{ex.Message}");
            }
        }

        if (parsedCount > 5)
            await _store.ReleaseMemoryAsync(checkpointWal: true, ct).ConfigureAwait(false);

        return new ProviderSyncResult(ProviderId.Codex, files.Count, parsedCount, eventsCount, latestQuotas.Values.ToList(),
            UsageLogSummary.Issue("Codex", errors));
    }

    public async Task<ProviderFetchResult> FetchQuotaAsync(DateTimeOffset now, CancellationToken ct = default)
    {
        var sync = await SyncLocalSessionsAsync(ct).ConfigureAwait(false);
        var online = _onlineEnabled();
        var before = CodexAccountSource.Discover(_paths, _autoAuthEnabled(), _creds);

        var reads = new Dictionary<string, AccountReadResult>(StringComparer.OrdinalIgnoreCase);
        if (online && before.Directory.Accounts.Count > 0)
        {
            var tasks = before.Directory.Accounts.Select(async acct =>
            {
                if (!before.ById.TryGetValue(acct.Id, out var login)) return (acct.Id, (AccountReadResult?)null);
                var r = await FetchSingleAccountAsync(login, now, ct).ConfigureAwait(false);
                return (acct.Id, (AccountReadResult?)r);
            });
            foreach (var (id, res) in await Task.WhenAll(tasks).ConfigureAwait(false))
            {
                if (res is not null) reads[id] = res;
            }
        }

        // Reconcile after async suspension so signed-out accounts never re-appear
        var current = CodexAccountSource.Discover(_paths, _autoAuthEnabled(), _creds);
        var directory = current.Directory;
        var detail = $"已扫描 {sync.FilesDiscovered} 个会话文件，本次增量更新 {sync.FilesParsed} 个。";
        if (!string.IsNullOrEmpty(sync.ErrorMessage)) detail = sync.ErrorMessage + detail;
        var local = sync.LocalQuotas.Count > 0
            ? sync.LocalQuotas
            : await _store.FetchLatestQuotaSnapshotsAsync(ProviderId.Codex, ct).ConfigureAwait(false);

        if (directory.Accounts.Count == 0)
        {
            if (!_autoAuthEnabled() && before.ById.Count == 0 && local.Count > 0)
            {
                return new ProviderFetchResult(ProviderId.Codex, ProviderHealthStatus.Normal, "本地 Codex 会话日志", local, DiagnosticsJson: detail, UsageIssue: sync.ErrorMessage);
            }
            return new ProviderFetchResult(
                ProviderId.Codex, ProviderHealthStatus.Disconnected, "Codex 账号", [],
                ErrorMessage: "暂无已登录的 Codex 账号",
                DiagnosticsJson: detail,
                CodexAccounts: new CodexAccountReport(directory, new Dictionary<string, ProviderQuotaState>()),
                UsageIssue: sync.ErrorMessage);
        }

        var apiCached = await _store.FetchLatestQuotaSnapshotsAsync(ProviderId.Codex, ct).ConfigureAwait(false);
        var perAccount = new Dictionary<string, ProviderQuotaState>(StringComparer.OrdinalIgnoreCase);
        var allLiveWindows = new List<QuotaWindowSnapshot>();
        var available = 0;

        foreach (var acct in directory.Accounts)
        {
            var id = acct.Id;
            var sameToken = before.ById.TryGetValue(id, out var bLogin)
                            && current.ById.TryGetValue(id, out var cLogin)
                            && bLogin.Token == cLogin.Token;
            var read = online && sameToken && reads.TryGetValue(id, out var rr) ? rr : null;
            var windows = read?.Windows?.ToList() ?? [];
            var isLive = windows.Count > 0;
            if (isLive) allLiveWindows.AddRange(windows);

            if (!isLive)
            {
                var cached = apiCached.Where(w => string.Equals(w.AccountHash, id, StringComparison.OrdinalIgnoreCase) && w.SourceKind == "codex_wham_api").ToList();
                var logs = local.Where(w => string.Equals(w.AccountHash, id, StringComparison.OrdinalIgnoreCase)).ToList();
                var pool = cached.Count > 0 ? cached : logs;
                if (pool.Count > 0)
                {
                    var latestAt = pool.Max(w => w.CapturedAt);
                    windows = pool.Where(w => w.CapturedAt == latestAt).ToList();
                }
            }

            var ok = isLive || (!online && windows.Count > 0);
            if (ok) available++;
            var status = read?.AuthDenied == true
                ? ProviderHealthStatus.PermissionDenied
                : ok ? ProviderHealthStatus.Normal : ProviderHealthStatus.Stale;
            var srcLabel = isLive
                ? "ChatGPT 额度 · 本地用量"
                : windows.FirstOrDefault()?.SourceKind == "codex_wham_api" ? "上次同步（只读）" : "本地 Codex 日志";
            var errMsg = ok ? null : read?.Issue ?? (online ? "等待同步" : "尚无本地额度记录");

            var health = new ProviderHealthRecord(
                ProviderId.Codex, status, srcLabel, now,
                windows.FirstOrDefault()?.CapturedAt, ok ? 0 : 1,
                read?.RetryAfter is { } ra ? now + ra : null, errMsg, detail);
            perAccount[id] = new ProviderQuotaState(ProviderId.Codex, health, windows);
        }

        // Prune caches for signed-out accounts
        foreach (var staleId in _resetCaches.Keys.Where(k => !directory.Contains(k)).ToList())
            _resetCaches.Remove(staleId);
        foreach (var staleId in _backoffByAccount.Keys.Where(k => !directory.Contains(k)).ToList())
            _backoffByAccount.Remove(staleId);

        var overallOk = available > 0;
        var summarySource = online ? "ChatGPT 额度 · 本地用量" : "本地 Codex 会话日志";
        var firstErr = overallOk ? null : perAccount.Values.Select(s => s.Health.ErrorMessage).FirstOrDefault(m => !string.IsNullOrEmpty(m));
        var retryAt = overallOk ? null : perAccount.Values.Select(s => s.Health.RetryAfter).Where(r => r.HasValue).Min();
        TimeSpan? retryAfter = retryAt is { } rt && rt > now ? rt - now : null;

        return new ProviderFetchResult(
            ProviderId.Codex,
            overallOk ? ProviderHealthStatus.Normal : ProviderHealthStatus.Stale,
            summarySource,
            allLiveWindows.Count > 0 ? allLiveWindows : perAccount.Values.SelectMany(s => s.Windows).ToList(),
            retryAfter,
            firstErr,
            $"已同步 {available}/{directory.Accounts.Count} 个账号。{detail}",
            new CodexAccountReport(directory, perAccount),
            UsageIssue: sync.ErrorMessage);
    }

    private async Task<AccountReadResult> FetchSingleAccountAsync(CodexLogin login, DateTimeOffset now, CancellationToken ct)
    {
        if (_backoffByAccount.TryGetValue(login.Id, out var until) && now < until)
            return new AccountReadResult([], until - now, $"HTTP 429 退避中（{(until - now).TotalSeconds:F0}s）", false);

        try
        {
            var headers = BuildWhamHeaders(login.Token, login.AccountId);
            var resp = await _http.SendAsync(new PulseHttpRequest("GET", new Uri("https://chatgpt.com/backend-api/wham/usage"), headers, null, 12), ct).ConfigureAwait(false);
            if (resp.StatusCode == 429)
            {
                var retryAfter = TimeSpan.FromSeconds(120);
                if (resp.Headers.TryGetValue("Retry-After", out var ra) && int.TryParse(ra, out var secs) && secs > 0)
                    retryAfter = TimeSpan.FromSeconds(Math.Min(secs, 3600));
                _backoffByAccount[login.Id] = now + retryAfter;
                return new AccountReadResult([], retryAfter, $"HTTP 429，{retryAfter.TotalSeconds:F0}s 后重试", false);
            }
            if (resp.StatusCode is 401 or 403)
            {
                _resetCaches.Remove(login.Id);
                return new AccountReadResult([], null, $"HTTP {resp.StatusCode} 登录已失效", true);
            }
            if (resp.StatusCode is >= 200 and < 300)
            {
                _backoffByAccount.Remove(login.Id);
                var (initialWindows, embedded) = CodexQuotaMapper.FromWhamUsage(resp.Body, resp.Headers, login.Id, now);
                CodexResetCards? details = null;
                if (embedded is { Count: > 0 } && embedded.Dates.Count != embedded.Count)
                    details = await FetchResetDetailsCachedAsync(login.Id, embedded.Count, headers, now, ct).ConfigureAwait(false);
                if (details is not null)
                    (initialWindows, _) = CodexQuotaMapper.FromWhamUsage(resp.Body, resp.Headers, login.Id, now, details);
                if (initialWindows.Count > 0)
                    return new AccountReadResult(initialWindows, null, null, false);
                return new AccountReadResult([], null, "服务未返回有效额度窗口", false);
            }
            return new AccountReadResult([], null, $"HTTP {resp.StatusCode}", false);
        }
        catch (Exception ex)
        {
            return new AccountReadResult([], null, ex.Message, false);
        }
    }

    private async Task<CodexResetCards?> FetchResetDetailsCachedAsync(
        string accountHash, int expectedCount, Dictionary<string, string> headers, DateTimeOffset now, CancellationToken ct)
    {
        if (_resetCaches.TryGetValue(accountHash, out var cached) && cached.ExpectedCount == expectedCount)
        {
            var crossedExpiry = cached.Cards.Dates.Any(d => cached.CheckedAt < d && d <= now);
            var ttl = cached.Complete ? TimeSpan.FromHours(1) : TimeSpan.FromMinutes(5);
            if (!crossedExpiry && (now - cached.CheckedAt) < ttl)
                return cached.Cards;
        }

        try
        {
            var resp = await _http.SendAsync(new PulseHttpRequest("GET", new Uri("https://chatgpt.com/backend-api/wham/rate-limit-reset-credits"), headers, null, 8), ct).ConfigureAwait(false);
            if (resp.StatusCode is 401 or 403)
            {
                _resetCaches.Remove(accountHash);
                return null;
            }
            if (resp.StatusCode is >= 200 and < 300)
            {
                using var doc = JsonDocument.Parse(resp.Body);
                var parsed = CodexResetCards.Parse(doc.RootElement);
                if (parsed is not null && parsed.Count == expectedCount)
                {
                    var complete = parsed.Dates.Count == expectedCount;
                    _resetCaches[accountHash] = new ResetCacheEntry(expectedCount, parsed, now, complete);
                    return parsed;
                }
            }
        }
        catch { }

        if (_resetCaches.TryGetValue(accountHash, out var prev) && prev.ExpectedCount == expectedCount
            && prev.Cards.Dates.All(d => d > now))
        {
            return prev.Cards;
        }
        return null;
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
