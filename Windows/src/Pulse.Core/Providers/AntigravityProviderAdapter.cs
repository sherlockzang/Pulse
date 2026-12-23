using System.Text;
using System.Text.Json;
using Pulse.Core.Abstractions;
using Pulse.Core.Domain;
using Pulse.Core.Parsing;
using Pulse.Core.Quota;
using Pulse.Core.Storage;

namespace Pulse.Core.Providers;

/// <summary>
/// Antigravity adapter:
/// - Syncs brain transcript.jsonl + conversation_summaries.db workspace attribution
/// - Live quota priority chain: (1) official `agy usage --json`, (2) Google Cloud Code API
///   (`daily-cloudcode-pa.googleapis.com` FIRST with outage guard so prod never shows fake 100%),
///   (3) user-watched/imported JSON or statusline JSON.
/// - Exposes independent Gemini and Claude / GPT (3p) pools, never averaged.
/// </summary>
public sealed class AntigravityProviderAdapter : IProviderAdapter
{
    private readonly PulseSqliteStore _store;
    private readonly IProviderPathResolver _paths;
    private readonly ICommandRunner _runner;
    private readonly IPulseHttpClient _http;
    private readonly ICredentialStore _creds;
    private readonly Func<bool> _autoAuthEnabled;
    private readonly Func<string> _watchedFilePath;

    private DateTimeOffset? _lastCliAttempt;
    private IReadOnlyList<QuotaWindowSnapshot>? _lastCliWindows;
    private DateTimeOffset? _lastWatchedMtime;
    private string? _cachedProjectId;
    private string? _cachedPlanName;
    private DateTimeOffset? _cachedProjectAt;

    public ProviderId ProviderId => ProviderId.Antigravity;

    public AntigravityProviderAdapter(
        PulseSqliteStore store,
        IProviderPathResolver paths,
        ICommandRunner runner,
        IPulseHttpClient http,
        ICredentialStore creds,
        Func<bool> autoAuthEnabled,
        Func<string>? watchedFilePath = null)
    {
        _store = store;
        _paths = paths;
        _runner = runner;
        _http = http;
        _creds = creds;
        _autoAuthEnabled = autoAuthEnabled;
        _watchedFilePath = watchedFilePath ?? (() => "");
    }

    public async Task<ProviderSyncResult> SyncLocalTranscriptsAsync(CancellationToken ct = default)
    {
        var brains = _paths.GetAntigravityBrainRoots();
        var transcripts = AntigravityScanner.DiscoverTranscripts(brains);
        var workspaces = AntigravityScanner.LoadWorkspaceMap(_paths.GetAntigravitySummaryDbs(), _paths);
        var parsed = 0;
        var eventsCount = 0;
        var errors = new List<string>();
        Dictionary<string, FileCursor> known;
        try { known = await _store.FetchCursorsAsync(ProviderId.Antigravity, ct).ConfigureAwait(false); }
        catch (Exception ex) { return new ProviderSyncResult(ProviderId.Antigravity, transcripts.Count, 0, 0, [], ex.Message); }

        foreach (var (sessionId, filePath) in transcripts)
        {
            ct.ThrowIfCancellationRequested();
            try
            {
                var prev = known.GetValueOrDefault(filePath);
                workspaces.TryGetValue(sessionId, out var ws);
                var result = AntigravityScanner.ParseTranscript(sessionId, filePath, ws, prev);
                if (result is null) continue;
                await _store.IngestAsync(result.Value.Events, [], result.Value.NewCursor, ct: ct).ConfigureAwait(false);
                parsed++;
                eventsCount += result.Value.Events.Count;
            }
            catch (Exception ex) { errors.Add($"{Path.GetFileName(filePath)}：{ex.Message}"); }
        }

        return new ProviderSyncResult(ProviderId.Antigravity, transcripts.Count, parsed, eventsCount, [], UsageLogSummary.Issue("Antigravity", errors));
    }

    public async Task<ProviderFetchResult> FetchQuotaAsync(DateTimeOffset now, CancellationToken ct = default)
    {
        var sync = await SyncLocalTranscriptsAsync(ct).ConfigureAwait(false);
        var res = await FetchQuotaInternalAsync(now, ct).ConfigureAwait(false);
        return string.IsNullOrEmpty(sync.ErrorMessage) ? res : res with { UsageIssue = sync.ErrorMessage };
    }

    private async Task<ProviderFetchResult> FetchQuotaInternalAsync(DateTimeOffset now, CancellationToken ct)
    {

        // Priority 1: Official `agy usage --json` CLI (if user enabled local auth & binary present)
        if (_autoAuthEnabled())
        {
            var agyExe = _runner.FindExecutable("agy", _paths.GetAntigravityCliDirs());
            if (!string.IsNullOrEmpty(agyExe))
            {
                var passedReset = _lastCliWindows?.Any(w => w.ResetsAt.HasValue && w.CapturedAt < w.ResetsAt.Value && w.ResetsAt.Value <= now) ?? false;
                var minInterval = passedReset ? TimeSpan.FromSeconds(90) : TimeSpan.FromSeconds(480);
                if (_lastCliAttempt.HasValue && (now - _lastCliAttempt.Value) < minInterval && _lastCliWindows is { Count: > 0 })
                {
                    return new ProviderFetchResult(ProviderId.Antigravity, ProviderHealthStatus.Normal, "Google 官方 agy CLI（缓存）", _lastCliWindows);
                }
                _lastCliAttempt = now;
                var env = new Dictionary<string, string> { ["BROWSER"] = "", ["NO_COLOR"] = "1" };
                var res = await _runner.RunAsync(agyExe, ["usage", "--json"], env, 15, ct).ConfigureAwait(false);
                if (res.ExitCode == 0 && !string.IsNullOrWhiteSpace(res.Stdout))
                {
                    var windows = AntigravityQuotaMapper.FromOfficialCliJson(Encoding.UTF8.GetBytes(res.Stdout), now);
                    if (windows.Count > 0)
                    {
                        _lastCliWindows = windows;
                        return new ProviderFetchResult(ProviderId.Antigravity, ProviderHealthStatus.Normal, "Google 官方 agy CLI", windows);
                    }
                }
            }

            // Priority 2: Google Cloud Code API (if user provided token in Credential Manager)
            var ccToken = _creds.Read("antigravity.oauth.accessToken");
            if (!string.IsNullOrWhiteSpace(ccToken))
            {
                var ccRes = await FetchCloudCodeAsync(ccToken, now, ct).ConfigureAwait(false);
                if (ccRes is not null) return ccRes;
            }
        }

        // Priority 3: Watched / imported JSON file
        var watchPath = _watchedFilePath();
        if (!string.IsNullOrWhiteSpace(watchPath) && File.Exists(watchPath))
        {
            try
            {
                var mtime = new DateTimeOffset(File.GetLastWriteTimeUtc(watchPath), TimeSpan.Zero);
                var data = await File.ReadAllBytesAsync(watchPath, ct).ConfigureAwait(false);
                var wins = AntigravityQuotaMapper.FromOfficialCliJson(data, mtime);
                if (wins.Count == 0) wins = AntigravityQuotaMapper.FromStatuslineJson(data, mtime);
                if (wins.Count == 0) wins = AntigravityQuotaMapper.FromCloudCodeSummaries(data, null, PulseCrypto.AnonymousHash("antigravity-file"), mtime);
                if (wins.Count > 0)
                {
                    _lastWatchedMtime = mtime;
                    return new ProviderFetchResult(ProviderId.Antigravity, ProviderHealthStatus.Normal, "持续读取的额度文件", wins);
                }
            }
            catch { }
        }

        // Cached SQLite snapshot (mark stale if >30m old or past reset)
        var cached = await _store.FetchLatestQuotaSnapshotsAsync(ProviderId.Antigravity, ct).ConfigureAwait(false);
        if (cached.Count > 0)
        {
            var isStale = cached.Any(w => (now - w.CapturedAt).TotalMinutes > 30 || (w.ResetsAt.HasValue && w.ResetsAt.Value <= now));
            return new ProviderFetchResult(
                ProviderId.Antigravity,
                isStale ? ProviderHealthStatus.Stale : ProviderHealthStatus.Normal,
                isStale ? "历史额度快照（待刷新）" : "历史额度快照",
                cached);
        }

        return new ProviderFetchResult(
            ProviderId.Antigravity, ProviderHealthStatus.Disconnected, "仅本地用量日志", [],
            ErrorMessage: "未检测到 agy CLI 或已导入额度快照；本地日志无法推导订阅额度");
    }

    private async Task<ProviderFetchResult?> FetchCloudCodeAsync(string accessToken, DateTimeOffset now, CancellationToken ct)
    {
        var ua = $"antigravity/hub/2.24.0 (aidev_client; os_type=windows; arch={(Environment.Is64BitOperatingSystem ? "amd64" : "x86")})";
        var headers = new Dictionary<string, string>
        {
            ["Authorization"] = $"Bearer {accessToken}",
            ["Content-Type"] = "application/json",
            ["User-Agent"] = ua
        };

        // LoadCodeAssist (cached 1h)
        if (_cachedProjectAt is null || (now - _cachedProjectAt.Value).TotalHours >= 1)
        {
            var lcaPayload = Encoding.UTF8.GetBytes("""{"metadata":{"ideType":"ANTIGRAVITY","platform":"PLATFORM_UNSPECIFIED","pluginType":"GEMINI"}}""");
            foreach (var host in new[] { "https://cloudcode-pa.googleapis.com", "https://daily-cloudcode-pa.googleapis.com" })
            {
                try
                {
                    var resp = await _http.SendAsync(new PulseHttpRequest("POST", new Uri($"{host}/v1internal:loadCodeAssist"), headers, lcaPayload, 10), ct).ConfigureAwait(false);
                    if (resp.StatusCode is >= 200 and < 300)
                    {
                        using var doc = JsonDocument.Parse(resp.Body);
                        _cachedProjectId = CodexQuotaMapper.GetString(doc.RootElement, "cloudaicompanionProject");
                        var tier = doc.RootElement.TryGetProperty("paidTier", out var pt) ? pt : doc.RootElement.TryGetProperty("currentTier", out var ctEl) ? ctEl : default;
                        if (tier.ValueKind == JsonValueKind.Object)
                            _cachedPlanName = AntigravityQuotaMapper.MapPlanName(CodexQuotaMapper.GetString(tier, "id"));
                        _cachedProjectAt = now;
                        break;
                    }
                }
                catch { }
            }
        }

        var bodyBytes = string.IsNullOrWhiteSpace(_cachedProjectId)
            ? Encoding.UTF8.GetBytes("{}")
            : Encoding.UTF8.GetBytes(JsonSerializer.Serialize(new { project = _cachedProjectId }));
        var acctHash = PulseCrypto.AnonymousHash("antigravity-cloud-code");

        // DAILY host FIRST with outage guard (never fall back to prod's false-100% windows on daily outage)
        try
        {
            var daily = await _http.SendAsync(new PulseHttpRequest("POST", new Uri("https://daily-cloudcode-pa.googleapis.com/v1internal:retrieveUserQuotaSummary"), headers, bodyBytes, 10), ct).ConfigureAwait(false);
            if (daily.StatusCode is 401 or 403)
                return new ProviderFetchResult(ProviderId.Antigravity, ProviderHealthStatus.PermissionDenied, "Cloud Code 授权已过期", [], ErrorMessage: "HTTP " + daily.StatusCode);
            if (daily.StatusCode is >= 200 and < 300)
            {
                var wins = AntigravityQuotaMapper.FromCloudCodeSummaries(daily.Body, _cachedPlanName, acctHash, now);
                if (wins.Count > 0)
                    return new ProviderFetchResult(ProviderId.Antigravity, ProviderHealthStatus.Normal, "Google Cloud Code", wins);
            }
            else
            {
                return new ProviderFetchResult(ProviderId.Antigravity, ProviderHealthStatus.Stale, "Cloud Code Daily 暂不可用", [], ErrorMessage: "HTTP " + daily.StatusCode);
            }
        }
        catch (Exception ex)
        {
            return new ProviderFetchResult(ProviderId.Antigravity, ProviderHealthStatus.Stale, "Cloud Code Daily 连接失败", [], ErrorMessage: ex.Message);
        }

        return null;
    }
}
