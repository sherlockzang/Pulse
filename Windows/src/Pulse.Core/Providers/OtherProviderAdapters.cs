using System.Text.Json;
using Pulse.Core.Abstractions;
using Pulse.Core.Domain;
using Pulse.Core.Parsing;
using Pulse.Core.Quota;
using Pulse.Core.Storage;

namespace Pulse.Core.Providers;

public sealed class ClaudeProviderAdapter : IProviderAdapter
{
    private readonly PulseSqliteStore _store;
    private readonly IProviderPathResolver _paths;
    private readonly IPulseHttpClient _http;
    private readonly Func<bool> _autoAuthEnabled;
    private DateTimeOffset? _lastOAuthAt;

    public ProviderId ProviderId => ProviderId.Claude;

    public ClaudeProviderAdapter(PulseSqliteStore store, IProviderPathResolver paths, IPulseHttpClient http, Func<bool> autoAuthEnabled)
    {
        _store = store;
        _paths = paths;
        _http = http;
        _autoAuthEnabled = autoAuthEnabled;
    }

    public async Task<ProviderFetchResult> FetchQuotaAsync(DateTimeOffset now, CancellationToken ct = default)
    {
        // 1. Local JSONL logs
        var opts = new EnumerationOptions { RecurseSubdirectories = true, IgnoreInaccessible = true };
        var filesFound = 0;
        foreach (var root in _paths.GetClaudeProjectRoots())
        {
            if (!Directory.Exists(root)) continue;
            foreach (var file in Directory.EnumerateFiles(root, "*.jsonl", opts))
            {
                filesFound++;
                try
                {
                    var prev = await _store.FetchCursorAsync(file, ct).ConfigureAwait(false);
                    var res = ClaudeJsonlParser.ParseFile(file, prev, _paths);
                    if (res is null) continue;
                    if (res.Value.Events.Count > 0) await _store.UpsertUsageEventsAsync(res.Value.Events, ct).ConfigureAwait(false);
                    await _store.UpsertCursorAsync(res.Value.NewCursor, ct).ConfigureAwait(false);
                }
                catch { }
            }
        }

        // 2. Read-only OAuth usage (strict 15-minute floor)
        if (_autoAuthEnabled() && (_lastOAuthAt is null || (now - _lastOAuthAt.Value).TotalSeconds >= 900))
        {
            var token = ReadClaudeAccessToken();
            if (!string.IsNullOrEmpty(token))
            {
                _lastOAuthAt = now;
                try
                {
                    var headers = new Dictionary<string, string>
                    {
                        ["Authorization"] = $"Bearer {token}",
                        ["anthropic-beta"] = "oauth-2025-04-20",
                        ["User-Agent"] = "claude-cli/2.1.318 (external, cli)"
                    };
                    var resp = await _http.SendAsync(new PulseHttpRequest("GET", new Uri("https://api.anthropic.com/api/oauth/usage?cedar_ember=1"), headers, null, 12), ct).ConfigureAwait(false);
                    if (resp.StatusCode is >= 200 and < 300)
                    {
                        var wins = OtherQuotaMappers.FromClaudeOAuth(resp.Body, now);
                        if (wins.Count > 0)
                            return new ProviderFetchResult(ProviderId.Claude, ProviderHealthStatus.Normal, "Claude OAuth 实时额度", wins);
                    }
                }
                catch { }
            }
        }

        var cached = await _store.FetchLatestQuotaSnapshotsAsync(ProviderId.Claude, ct).ConfigureAwait(false);
        if (cached.Count > 0)
            return new ProviderFetchResult(ProviderId.Claude, ProviderHealthStatus.Normal, "Claude 额度快照", cached);

        return new ProviderFetchResult(
            ProviderId.Claude,
            filesFound > 0 ? ProviderHealthStatus.Normal : ProviderHealthStatus.Disconnected,
            filesFound > 0 ? "本地 JSONL 日志" : "未检测到 Claude Code 数据",
            []);
    }

    private string? ReadClaudeAccessToken()
    {
        foreach (var path in _paths.GetClaudeCredentialFiles())
        {
            if (!File.Exists(path)) continue;
            try
            {
                using var doc = JsonDocument.Parse(File.ReadAllBytes(path));
                if (doc.RootElement.TryGetProperty("claudeAiOauth", out var oa) && oa.ValueKind == JsonValueKind.Object)
                {
                    var t = CodexQuotaMapper.GetString(oa, "accessToken");
                    if (!string.IsNullOrEmpty(t)) return t;
                }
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
        var found = 0;
        foreach (var root in _paths.GetGeminiCliRoots())
        {
            if (!Directory.Exists(root)) continue;
            foreach (var file in Directory.EnumerateFiles(root, "session-*", opts))
            {
                if (!file.EndsWith(".json", StringComparison.OrdinalIgnoreCase) && !file.EndsWith(".jsonl", StringComparison.OrdinalIgnoreCase)) continue;
                found++;
                try
                {
                    var prev = await _store.FetchCursorAsync(file, ct).ConfigureAwait(false);
                    var res = GeminiCliSessionParser.ParseFile(file, prev, _paths);
                    if (res is null) continue;
                    if (res.Value.Events.Count > 0) await _store.UpsertUsageEventsAsync(res.Value.Events, ct).ConfigureAwait(false);
                    await _store.UpsertCursorAsync(res.Value.NewCursor, ct).ConfigureAwait(false);
                }
                catch { }
            }
        }
        return new ProviderFetchResult(
            ProviderId.Gemini,
            found > 0 ? ProviderHealthStatus.Normal : ProviderHealthStatus.Disconnected,
            found > 0 ? "Gemini CLI 本地日志" : "未检测到 Gemini CLI 数据",
            []);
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
        foreach (var db in _paths.GetOpenCodeDatabaseFiles())
        {
            if (!File.Exists(db)) continue;
            found++;
            var prev = await _store.FetchCursorAsync(db, ct).ConfigureAwait(false);
            var res = OpenCodeSqliteScanner.ScanDatabase(db, prev, _paths);
            if (res is null) continue;
            if (res.Value.Events.Count > 0) await _store.UpsertUsageEventsAsync(res.Value.Events, ct).ConfigureAwait(false);
            await _store.UpsertCursorAsync(res.Value.NewCursor, ct).ConfigureAwait(false);
        }
        return new ProviderFetchResult(
            ProviderId.OpenCode,
            found > 0 ? ProviderHealthStatus.Normal : ProviderHealthStatus.Disconnected,
            found > 0 ? "OpenCode 本地数据库" : "未检测到 OpenCode 数据",
            []);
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
        foreach (var root in _paths.GetCommandCodeProjectRoots())
        {
            if (!Directory.Exists(root)) continue;
            foreach (var file in Directory.EnumerateFiles(root, "*.jsonl", opts))
            {
                if (file.Contains(".prompts.", StringComparison.OrdinalIgnoreCase) || file.EndsWith(".checkpoints.jsonl", StringComparison.OrdinalIgnoreCase))
                    continue;
                var prev = await _store.FetchCursorAsync(file, ct).ConfigureAwait(false);
                var res = CommandCodeJsonlParser.ParseFile(file, prev, _paths);
                if (res is null) continue;
                if (res.Value.Events.Count > 0) await _store.UpsertUsageEventsAsync(res.Value.Events, ct).ConfigureAwait(false);
                await _store.UpsertCursorAsync(res.Value.NewCursor, ct).ConfigureAwait(false);
            }
        }

        var apiKey = Environment.GetEnvironmentVariable("COMMAND_CODE_API_KEY") ?? _creds.Read("commandCode.apiKey");
        if (string.IsNullOrWhiteSpace(apiKey))
            return new ProviderFetchResult(ProviderId.CommandCode, ProviderHealthStatus.Disconnected, "未配置 API Key", []);

        try
        {
            var headers = new Dictionary<string, string> { ["Authorization"] = $"Bearer {apiKey}" };
            var resp = await _http.SendAsync(new PulseHttpRequest("GET", new Uri("https://api.commandcode.ai/alpha/whoami?limits=1"), headers, null, 10), ct).ConfigureAwait(false);
            if (resp.StatusCode is >= 200 and < 300)
            {
                var wins = OtherQuotaMappers.FromCommandCode(resp.Body, now);
                return new ProviderFetchResult(ProviderId.CommandCode, ProviderHealthStatus.Normal, "Command Code API", wins);
            }
        }
        catch { }
        return new ProviderFetchResult(ProviderId.CommandCode, ProviderHealthStatus.Stale, "Command Code API 暂不可用", []);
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
