using System.Text.Json;
using Pulse.Core.Abstractions;
using Pulse.Core.Domain;
using Pulse.Core.Parsing;
using Pulse.Core.Quota;
using Pulse.Core.Storage;

namespace Pulse.Core.Providers;

public sealed class ClaudeProviderAdapter : IProviderAdapter
{
    private static readonly TimeSpan MinOAuthInterval = TimeSpan.FromSeconds(60);
    private static readonly int[] ErrorBackoffSeconds = [60, 120, 300, 900];

    private readonly PulseSqliteStore _store;
    private readonly IProviderPathResolver _paths;
    private readonly IPulseHttpClient _http;
    private readonly Func<bool> _onlineEnabled;
    private readonly Func<ClaudeSourceOptions> _sourceOptions;
    private readonly string? _statusLineDataDir;

    private DateTimeOffset? _lastOAuthAttempt;
    private DateTimeOffset? _backoffUntil;
    private int _failures;
    private (string Token, int Status)? _rejected;

    public ProviderId ProviderId => ProviderId.Claude;

    public ClaudeProviderAdapter(
        PulseSqliteStore store,
        IProviderPathResolver paths,
        IPulseHttpClient http,
        Func<bool> onlineEnabled,
        Func<ClaudeSourceOptions>? sourceOptions = null,
        string? statusLineDataDir = null)
    {
        _store = store;
        _paths = paths;
        _http = http;
        _onlineEnabled = onlineEnabled;
        _sourceOptions = sourceOptions ?? (() => new ClaudeSourceOptions());
        _statusLineDataDir = statusLineDataDir;
    }

    public async Task<ProviderFetchResult> FetchQuotaAsync(DateTimeOffset now, CancellationToken ct = default)
    {
        var options = _sourceOptions();
        var probe = await Task.Run(() => ClaudeSourceDiscovery.Probe(_paths, options), ct).ConfigureAwait(false);
        var sync = await UsageLogSync.ReadAsync(probe.JsonlFiles, ProviderId.Claude, _store, path =>
        {
            var res = ClaudeJsonlParser.ParseFile(path, null, _paths);
            return res?.Events ?? [];
        }, ct).ConfigureAwait(false);

        var issue = UsageLogSummary.Issue("Claude", sync.Errors);
        var localNote = $"{probe.Summary}，本次更新 {sync.Parsed} 个（解析 {sync.Events} 条）。{issue ?? ""}本地统计仅用于用量与估算费用，不代表订阅额度。";
        var result = await ReadQuotaAsync(now, options, probe, localNote, ct).ConfigureAwait(false);
        return result with { UsageIssue = issue, PacesItself = true };
    }

    private async Task<ProviderFetchResult> ReadQuotaAsync(
        DateTimeOffset now, ClaudeSourceOptions options, ClaudeSourceProbe probe, string localNote, CancellationToken ct)
    {
        var readings = new List<QuotaWindowSnapshot>();
        readings.AddRange(ClaudeStatusLine.Windows(now, _statusLineDataDir));

        if (options.ReadUsageCache)
        {
            foreach (var profilePath in _paths.GetClaudeProfileFiles())
            {
                if (!File.Exists(profilePath)) continue;
                try
                {
                    var profileBytes = await File.ReadAllBytesAsync(profilePath, ct).ConfigureAwait(false);
                    readings.AddRange(ClaudeUsageCache.Windows(profileBytes, now));
                    foreach (var histPath in _paths.GetClaudeDesktopUsageHistoryFiles())
                        readings.AddRange(ClaudeDesktopUsage.Windows(histPath, profileBytes, now));
                }
                catch { }
            }
        }

        var (outcome, onlineWindows) = await FetchOnlineQuotaAsync(now, ct).ConfigureAwait(false);
        readings.AddRange(onlineWindows);

        var stored = await _store.FetchLatestQuotaSnapshotsAsync(ProviderId.Claude, ct).ConfigureAwait(false);
        readings.AddRange(stored);

        var note = localNote + " 在线额度：" + outcome.Message + "。";
        var windows = ClaudeQuotaMerge.Newest(readings, now);
        var main = windows.Where(w => w.PoolId == "claude").ToList();
        var refPool = main.Count > 0 ? main : windows;

        if (refPool.Count > 0)
        {
            var latest = refPool.OrderByDescending(w => w.CapturedAt).First();
            var oldest = refPool.Min(w => w.CapturedAt);
            var fresh = (now - oldest) <= ClaudeStatusResolver.CacheFreshness;
            TimeSpan? retry = outcome.Kind == ClaudeQuotaOutcomeKind.RateLimited && outcome.Timestamp.HasValue && outcome.Timestamp.Value > now
                ? outcome.Timestamp.Value - now
                : null;
            var errMsg = fresh ? null : await BuildStaleMessageAsync(latest, outcome, ct).ConfigureAwait(false);
            return new ProviderFetchResult(
                ProviderId.Claude,
                fresh ? ProviderHealthStatus.Normal : ProviderHealthStatus.Stale,
                BuildSourceLabel(latest, fresh, probe.State == ClaudeLocalSourceState.Ready),
                windows,
                retry,
                errMsg,
                note);
        }

        if (outcome.Kind == ClaudeQuotaOutcomeKind.Unauthorized)
            return new ProviderFetchResult(ProviderId.Claude, ProviderHealthStatus.PermissionDenied, "Claude OAuth", [], ErrorMessage: outcome.Message, DiagnosticsJson: note);

        if (probe.State == ClaudeLocalSourceState.Ready)
            return new ProviderFetchResult(ProviderId.Claude, ProviderHealthStatus.Normal, "Claude Code 本地日志（仅用量统计）", [], ErrorMessage: outcome.Message, DiagnosticsJson: note);

        var (status, msg) = ClaudeStatusResolver.Unavailable(probe, outcome, options);
        return new ProviderFetchResult(ProviderId.Claude, status, "Claude Code", [], ErrorMessage: msg, DiagnosticsJson: note);
    }

    private async Task<(ClaudeQuotaOutcome Outcome, IReadOnlyList<QuotaWindowSnapshot> Windows)> FetchOnlineQuotaAsync(DateTimeOffset now, CancellationToken ct)
    {
        if (!_onlineEnabled()) return (new ClaudeQuotaOutcome(ClaudeQuotaOutcomeKind.Disabled), []);
        if (_backoffUntil.HasValue && now < _backoffUntil.Value)
            return (new ClaudeQuotaOutcome(ClaudeQuotaOutcomeKind.RateLimited, _backoffUntil.Value), []);
        if (_lastOAuthAttempt.HasValue && (now - _lastOAuthAttempt.Value) < MinOAuthInterval)
            return (new ClaudeQuotaOutcome(ClaudeQuotaOutcomeKind.Throttled, _lastOAuthAttempt.Value + MinOAuthInterval), []);

        var login = ReadClaudeLogin();
        if (login is null) return (new ClaudeQuotaOutcome(ClaudeQuotaOutcomeKind.NoCredential), []);
        if (login.Value.Expiry.HasValue && login.Value.Expiry.Value <= now)
            return (new ClaudeQuotaOutcome(ClaudeQuotaOutcomeKind.Expired, login.Value.Expiry.Value), []);
        if (_rejected.HasValue && string.Equals(_rejected.Value.Token, login.Value.Token, StringComparison.Ordinal))
            return (new ClaudeQuotaOutcome(ClaudeQuotaOutcomeKind.Unauthorized, StatusCode: _rejected.Value.Status), []);

        _rejected = null;
        _lastOAuthAttempt = now;
        try
        {
            var headers = new Dictionary<string, string>
            {
                ["Authorization"] = $"Bearer {login.Value.Token}",
                ["anthropic-beta"] = "oauth-2025-04-20",
                ["User-Agent"] = "claude-cli/2.1.318 (external, cli)",
                ["Accept"] = "application/json"
            };
            var resp = await _http.SendAsync(new PulseHttpRequest("GET", new Uri("https://api.anthropic.com/api/oauth/usage?cedar_ember=1"), headers, null, 10), ct).ConfigureAwait(false);
            if (resp.StatusCode is >= 200 and < 300)
            {
                _failures = 0;
                var wins = OtherQuotaMappers.FromClaudeOAuth(resp.Body, now, "claude_oauth_api");
                return wins.Count == 0
                    ? (new ClaudeQuotaOutcome(ClaudeQuotaOutcomeKind.UnrecognizedPayload), [])
                    : (new ClaudeQuotaOutcome(ClaudeQuotaOutcomeKind.Success), wins);
            }
            if (resp.StatusCode == 429)
            {
                var retrySecs = 300;
                var ra = resp.GetHeader("Retry-After");
                if (int.TryParse(ra, out var parsed) && parsed > 0) retrySecs = Math.Min(parsed, 3600);
                var until = now.AddSeconds(retrySecs);
                _backoffUntil = until;
                return (new ClaudeQuotaOutcome(ClaudeQuotaOutcomeKind.RateLimited, until), []);
            }
            if (resp.StatusCode is 401 or 403)
            {
                _rejected = (login.Value.Token, resp.StatusCode);
                return (new ClaudeQuotaOutcome(ClaudeQuotaOutcomeKind.Unauthorized, StatusCode: resp.StatusCode), []);
            }
            ApplyErrorBackoff(now);
            return (new ClaudeQuotaOutcome(ClaudeQuotaOutcomeKind.HttpError, StatusCode: resp.StatusCode), []);
        }
        catch
        {
            ApplyErrorBackoff(now);
            return (new ClaudeQuotaOutcome(ClaudeQuotaOutcomeKind.NetworkError), []);
        }
    }

    private void ApplyErrorBackoff(DateTimeOffset now)
    {
        var delay = ErrorBackoffSeconds[Math.Min(_failures, ErrorBackoffSeconds.Length - 1)];
        _lastOAuthAttempt = now.AddSeconds(delay - MinOAuthInterval.TotalSeconds);
        _failures++;
    }

    private static string BuildSourceLabel(QuotaWindowSnapshot w, bool fresh, bool hasLogs)
    {
        var time = " · " + PulseDateHelpers.FormatLocalClock(w.CapturedAt);
        return w.SourceKind switch
        {
            "claude_statusline" => "Claude StatusLine" + time,
            "claude_usage_cache" => "Claude Code 额度缓存" + time,
            "claude_desktop_history" => "Claude Desktop 本地额度" + time,
            _ => (fresh ? "Claude 官方额度" : "Claude 官方额度缓存") + (hasLogs ? " + 本地日志" : "")
        };
    }

    private async Task<string> BuildStaleMessageAsync(QuotaWindowSnapshot w, ClaudeQuotaOutcome outcome, CancellationToken ct)
    {
        long sinceTokens = 0;
        try
        {
            var totals = await _store.FetchProviderRecentTotalsAsync(w.CapturedAt, ct).ConfigureAwait(false);
            if (totals.TryGetValue(ProviderId.Claude, out var entry)) sinceTokens = entry.Tokens;
        }
        catch { }
        var activity = sinceTokens > 0 ? $"此后本机又用了 {PulseDateHelpers.FormatCompactTokens(sinceTokens)} Token。" : "";
        return $"{PulseDateHelpers.FormatLocalClock(w.CapturedAt)} 的记录，非实时。{activity}{outcome.Message}";
    }

    private (string Token, DateTimeOffset? Expiry)? ReadClaudeLogin()
    {
        foreach (var path in _paths.GetClaudeCredentialFiles())
        {
            if (!File.Exists(path)) continue;
            try
            {
                using var doc = JsonDocument.Parse(File.ReadAllBytes(path));
                var root = doc.RootElement;
                var oa = root.TryGetProperty("claudeAiOauth", out var nested) && nested.ValueKind == JsonValueKind.Object ? nested : root;
                var t = CodexQuotaMapper.GetString(oa, "accessToken");
                if (string.IsNullOrEmpty(t)) continue;
                var expMs = CodexQuotaMapper.GetNullableDouble(oa, "expiresAt");
                DateTimeOffset? exp = expMs is > 0 ? DateTimeOffset.FromUnixTimeMilliseconds((long)expMs.Value) : null;
                return (t, exp);
            }
            catch { }
        }
        return null;
    }
}

public sealed class GeminiCliProviderAdapter : IProviderAdapter
{
    private readonly PulseSqliteStore _store;
    private readonly IProviderPathResolver _paths;
    public ProviderId ProviderId => ProviderId.Gemini;

    public GeminiCliProviderAdapter(PulseSqliteStore store, IProviderPathResolver paths)
    {
        _store = store;
        _paths = paths;
    }

    public async Task<ProviderFetchResult> FetchQuotaAsync(DateTimeOffset now, CancellationToken ct = default)
    {
        var opts = new EnumerationOptions { RecurseSubdirectories = true, IgnoreInaccessible = true };
        var files = new List<string>();
        foreach (var root in _paths.GetGeminiCliRoots())
        {
            if (!Directory.Exists(root)) continue;
            foreach (var file in Directory.EnumerateFiles(root, "session-*", opts))
            {
                if (file.EndsWith(".json", StringComparison.OrdinalIgnoreCase) || file.EndsWith(".jsonl", StringComparison.OrdinalIgnoreCase))
                    files.Add(file);
            }
        }
        if (files.Count == 0)
            return new ProviderFetchResult(ProviderId.Gemini, ProviderHealthStatus.Disconnected, "Gemini CLI 本地日志", [], ErrorMessage: "未检测到 Gemini CLI 会话日志");

        var sync = await UsageLogSync.ReadAsync(files, ProviderId.Gemini, _store, path =>
            GeminiCliSessionParser.ParseFile(path, null, _paths)?.Events ?? [], ct).ConfigureAwait(false);
        return new ProviderFetchResult(
            ProviderId.Gemini,
            ProviderHealthStatus.Normal,
            "Gemini CLI 本地日志",
            [],
            DiagnosticsJson: $"已扫描 {sync.Files} 个会话文件，更新 {sync.Parsed} 个（新增 {sync.Events} 条）。",
            UsageIssue: UsageLogSummary.Issue("Gemini CLI", sync.Errors));
    }
}

public sealed class OpenCodeProviderAdapter : IProviderAdapter
{
    private readonly PulseSqliteStore _store;
    private readonly IProviderPathResolver _paths;
    public ProviderId ProviderId => ProviderId.OpenCode;

    public OpenCodeProviderAdapter(PulseSqliteStore store, IProviderPathResolver paths)
    {
        _store = store;
        _paths = paths;
    }

    public async Task<ProviderFetchResult> FetchQuotaAsync(DateTimeOffset now, CancellationToken ct = default)
    {
        var found = 0;
        var errors = new List<string>();
        foreach (var db in _paths.GetOpenCodeDatabaseFiles())
        {
            if (!File.Exists(db)) continue;
            found++;
            try
            {
                var prev = await _store.FetchCursorAsync(db, ct).ConfigureAwait(false);
                var res = OpenCodeSqliteScanner.ScanDatabase(db, prev, _paths);
                if (res is null) continue;
                await _store.IngestAsync(res.Value.Events, [], res.Value.NewCursor, ct: ct).ConfigureAwait(false);
            }
            catch (Exception ex)
            {
                errors.Add($"{Path.GetFileName(db)}：{ex.Message}");
            }
        }
        return new ProviderFetchResult(
            ProviderId.OpenCode,
            found > 0 ? (errors.Count > 0 ? ProviderHealthStatus.Stale : ProviderHealthStatus.Normal) : ProviderHealthStatus.Disconnected,
            found > 0 ? "OpenCode 本地数据库" : "未检测到 OpenCode 数据",
            [],
            UsageIssue: UsageLogSummary.Issue("OpenCode", errors));
    }
}

public sealed class CommandCodeProviderAdapter : IProviderAdapter
{
    private readonly PulseSqliteStore _store;
    private readonly IProviderPathResolver _paths;
    private readonly IPulseHttpClient _http;
    private readonly ICredentialStore _creds;
    public ProviderId ProviderId => ProviderId.CommandCode;

    public CommandCodeProviderAdapter(PulseSqliteStore store, IProviderPathResolver paths, IPulseHttpClient http, ICredentialStore creds)
    {
        _store = store;
        _paths = paths;
        _http = http;
        _creds = creds;
    }

    public async Task<ProviderFetchResult> FetchQuotaAsync(DateTimeOffset now, CancellationToken ct = default)
    {
        var opts = new EnumerationOptions { RecurseSubdirectories = true, IgnoreInaccessible = true };
        var files = new List<string>();
        foreach (var root in _paths.GetCommandCodeProjectRoots())
        {
            if (!Directory.Exists(root)) continue;
            foreach (var file in Directory.EnumerateFiles(root, "*.jsonl", opts))
            {
                if (file.Contains(".prompts.", StringComparison.OrdinalIgnoreCase) || file.EndsWith(".checkpoints.jsonl", StringComparison.OrdinalIgnoreCase))
                    continue;
                files.Add(file);
            }
        }
        var sync = await UsageLogSync.ReadAsync(files, ProviderId.CommandCode, _store, path =>
            CommandCodeJsonlParser.ParseFile(path, null, _paths)?.Events ?? [], ct).ConfigureAwait(false);
        var issue = UsageLogSummary.Issue("Command Code", sync.Errors);

        var apiKey = Environment.GetEnvironmentVariable("COMMAND_CODE_API_KEY") ?? _creds.Read("commandCode.apiKey");
        if (string.IsNullOrWhiteSpace(apiKey))
            return new ProviderFetchResult(ProviderId.CommandCode, files.Count > 0 ? ProviderHealthStatus.Normal : ProviderHealthStatus.Disconnected, files.Count > 0 ? "Command Code 本地日志" : "未配置 API Key", [], UsageIssue: issue);

        try
        {
            var headers = new Dictionary<string, string> { ["Authorization"] = $"Bearer {apiKey}" };
            var resp = await _http.SendAsync(new PulseHttpRequest("GET", new Uri("https://api.commandcode.ai/alpha/whoami?limits=1"), headers, null, 10), ct).ConfigureAwait(false);
            if (resp.StatusCode is >= 200 and < 300)
            {
                var wins = OtherQuotaMappers.FromCommandCode(resp.Body, now);
                return new ProviderFetchResult(ProviderId.CommandCode, ProviderHealthStatus.Normal, "Command Code API", wins, UsageIssue: issue);
            }
        }
        catch { }
        return new ProviderFetchResult(ProviderId.CommandCode, ProviderHealthStatus.Stale, "Command Code API 暂不可用", [], UsageIssue: issue);
    }
}

public sealed class TokenHarborProviderAdapter : IProviderAdapter
{
    private readonly IPulseHttpClient _http;
    private readonly ICredentialStore _creds;
    public ProviderId ProviderId => ProviderId.TokenHarbor;

    public TokenHarborProviderAdapter(IPulseHttpClient http, ICredentialStore creds)
    {
        _http = http;
        _creds = creds;
    }

    public async Task<ProviderFetchResult> FetchQuotaAsync(DateTimeOffset now, CancellationToken ct = default)
    {
        var key = Environment.GetEnvironmentVariable("TOKENHARBOR_API_KEY") ?? _creds.Read("tokenHarbor.apiKey");
        if (string.IsNullOrWhiteSpace(key))
            return new ProviderFetchResult(ProviderId.TokenHarbor, ProviderHealthStatus.Disconnected, "未配置 API Key", []);
        try
        {
            var resp = await _http.SendAsync(new PulseHttpRequest("GET", new Uri("https://tokenharbor.ai/api/cli/free-tier"),
                new Dictionary<string, string> { ["Authorization"] = $"Bearer {key}" }, null, 10), ct).ConfigureAwait(false);
            if (resp.StatusCode is >= 200 and < 300)
                return new ProviderFetchResult(ProviderId.TokenHarbor, ProviderHealthStatus.Normal, "Token Harbor API", OtherQuotaMappers.FromTokenHarbor(resp.Body, now));
        }
        catch { }
        return new ProviderFetchResult(ProviderId.TokenHarbor, ProviderHealthStatus.Stale, "Token Harbor 暂不可用", []);
    }
}

public sealed record CustomCreditsGatewayConfig(
    string BaseUrl,
    string DisplayName,
    double? DailyLimit,
    double? WeeklyLimit = null,
    double? MonthlyLimit = null,
    bool DeriveLimits = false,
    int WeekStart = 2,
    int MonthStart = 1,
    string TimeZoneId = "UTC+8")
{
    public TimeZoneInfo ResolveTimeZone() =>
        string.Equals(TimeZoneId, "local", StringComparison.OrdinalIgnoreCase)
            ? TimeZoneInfo.Local
            : TimeZoneInfo.CreateCustomTimeZone("UTC+8", TimeSpan.FromHours(8), "UTC+8", "UTC+8");
}

public sealed class CustomCreditsProviderAdapter : IProviderAdapter
{
    private readonly IPulseHttpClient _http;
    private readonly ICredentialStore _creds;
    private readonly Func<CustomCreditsGatewayConfig> _config;
    public ProviderId ProviderId => ProviderId.CustomCredits;

    public CustomCreditsProviderAdapter(IPulseHttpClient http, ICredentialStore creds, Func<CustomCreditsGatewayConfig> config)
    {
        _http = http;
        _creds = creds;
        _config = config;
    }

    public async Task<ProviderFetchResult> FetchQuotaAsync(DateTimeOffset now, CancellationToken ct = default)
    {
        var cfg = _config();
        var key = _creds.Read("customCredits.apiKey");
        if (string.IsNullOrWhiteSpace(cfg.BaseUrl) || string.IsNullOrWhiteSpace(key))
            return new ProviderFetchResult(ProviderId.CustomCredits, ProviderHealthStatus.Disconnected, cfg.DisplayName, [], ErrorMessage: "请在 设置 → 数据源 配置网关地址与 API Key");

        var baseUrl = cfg.BaseUrl.Trim().TrimEnd('/');
        var label = $"{cfg.DisplayName} · {cfg.ResolveTimeZone().DisplayName}";
        if (new[] { cfg.DailyLimit, cfg.WeeklyLimit, cfg.MonthlyLimit }.Any(v => v.HasValue && (!double.IsFinite(v.Value) || v.Value < 0)))
            return new ProviderFetchResult(ProviderId.CustomCredits, ProviderHealthStatus.Disconnected, label, [], ErrorMessage: "预算须为非负数字或留空");

        try
        {
            var headers = new Dictionary<string, string> { ["Authorization"] = $"Bearer {key}", ["Accept"] = "application/json" };
            var url = new Uri($"{baseUrl}/v1/usage/by-model?window=today");
            var resp = await _http.SendAsync(new PulseHttpRequest("GET", url, headers, null, 10), ct).ConfigureAwait(false);
            if (resp.StatusCode is < 200 or >= 300)
                return new ProviderFetchResult(ProviderId.CustomCredits, ProviderHealthStatus.Stale, label, [], ErrorMessage: $"网关连接失败 · HTTP {resp.StatusCode}");

            using var doc = JsonDocument.Parse(resp.Body);
            var root = doc.RootElement;
            if (root.ValueKind != JsonValueKind.Object
                || (root.TryGetProperty("mock", out var mockEl) && mockEl.ValueKind == JsonValueKind.True)
                || (root.TryGetProperty("window", out var wEl) && wEl.ValueKind == JsonValueKind.String && wEl.GetString() != "today"))
            {
                return new ProviderFetchResult(ProviderId.CustomCredits, ProviderHealthStatus.Stale, label, [], ErrorMessage: "无法确认网关返回的今日用量");
            }

            var today = GatewayBudget.Today(root);
            var reportedLimit = root.TryGetProperty("limit", out var limEl) ? GatewayBudget.Amount(limEl) : null;
            Dictionary<string, double> history = new(StringComparer.Ordinal);
            if (cfg.WeeklyLimit.HasValue || cfg.MonthlyLimit.HasValue || (cfg.DeriveLimits && cfg.DailyLimit.HasValue))
            {
                try
                {
                    var hResp = await _http.SendAsync(new PulseHttpRequest("GET", new Uri($"{baseUrl}/v1/usage/daily-credit?days=31"), headers, null, 10), ct).ConfigureAwait(false);
                    if (hResp.StatusCode is >= 200 and < 300)
                        history = GatewayBudget.History(hResp.Body);
                }
                catch { }
            }

            var acctHash = PulseCrypto.AnonymousHash($"{baseUrl}|{key}");
            var windows = GatewayBudget.Windows(cfg, now, acctHash, today, reportedLimit, history);
            return new ProviderFetchResult(ProviderId.CustomCredits, ProviderHealthStatus.Normal, label, windows);
        }
        catch (Exception ex)
        {
            return new ProviderFetchResult(ProviderId.CustomCredits, ProviderHealthStatus.Stale, label, [], ErrorMessage: $"网关连接失败 · {ex.Message}");
        }
    }
}

public sealed class MuseProviderAdapter : IProviderAdapter
{
    private readonly ICommandRunner _runner;
    public ProviderId ProviderId => ProviderId.Muse;
    public MuseProviderAdapter(ICommandRunner runner) => _runner = runner;

    public async Task<ProviderFetchResult> FetchQuotaAsync(DateTimeOffset now, CancellationToken ct = default)
    {
        var exe = _runner.FindExecutable("muse");
        if (string.IsNullOrEmpty(exe))
            return new ProviderFetchResult(ProviderId.Muse, ProviderHealthStatus.Disconnected, "未检测到 muse CLI", []);
        var res = await _runner.RunAsync(exe, ["usage", "--json"], null, 10, ct).ConfigureAwait(false);
        if (res.ExitCode == 0 && !string.IsNullOrWhiteSpace(res.Stdout))
        {
            var wins = OtherQuotaMappers.FromMuseCli(System.Text.Encoding.UTF8.GetBytes(res.Stdout), now);
            if (wins.Count > 0) return new ProviderFetchResult(ProviderId.Muse, ProviderHealthStatus.Normal, "Muse CLI", wins);
        }
        return new ProviderFetchResult(ProviderId.Muse, ProviderHealthStatus.Stale, "Muse CLI 调用失败", []);
    }
}

public sealed class PlaceholderProviderAdapter : IProviderAdapter
{
    public ProviderId ProviderId { get; }
    private readonly ProviderHealthStatus _status;
    private readonly string _source;
    private readonly string _message;

    public PlaceholderProviderAdapter(ProviderId id, ProviderHealthStatus status, string source, string message)
    {
        ProviderId = id;
        _status = status;
        _source = source;
        _message = message;
    }

    public Task<ProviderFetchResult> FetchQuotaAsync(DateTimeOffset now, CancellationToken ct = default) =>
        Task.FromResult(new ProviderFetchResult(ProviderId, _status, _source, [], ErrorMessage: _message));
}
