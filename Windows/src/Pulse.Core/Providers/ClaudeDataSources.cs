using System.Text.Json;
using Pulse.Core.Abstractions;
using Pulse.Core.Domain;
using Pulse.Core.Localization;
using Pulse.Core.Quota;

namespace Pulse.Core.Providers;

/// <summary>User-controlled options for Claude Code local discovery (CLI + opt-in Desktop & cache).</summary>
public sealed record ClaudeSourceOptions(
    bool DetectDesktop = false,
    bool ReadUsageCache = false,
    IReadOnlyList<string>? ExtraRoots = null)
{
    public IReadOnlyList<string> ResolvedExtraRoots => ExtraRoots ?? [];
}

public enum ClaudeLocalSourceState
{
    Ready,
    NoLogs,
    DesktopTranscriptsNotFound,
    PermissionDenied,
    NotInstalled
}

public sealed class ClaudeSourceProbe
{
    public List<string> ScannedRoots { get; } = [];
    public List<string> UnreadableRoots { get; } = [];
    public List<string> JsonlFiles { get; } = [];
    public bool CliConfigFound { get; set; }
    public bool DesktopChecked { get; set; }
    public bool DesktopAppFound { get; set; }
    public int DesktopSessionCount { get; set; }
    public int DesktopSessionsWithoutTranscript { get; set; }

    public ClaudeLocalSourceState State
    {
        get
        {
            if (JsonlFiles.Count > 0) return ClaudeLocalSourceState.Ready;
            if (UnreadableRoots.Count > 0) return ClaudeLocalSourceState.PermissionDenied;
            if (DesktopSessionCount > 0 && DesktopSessionsWithoutTranscript > 0) return ClaudeLocalSourceState.DesktopTranscriptsNotFound;
            if (CliConfigFound || DesktopAppFound || DesktopSessionCount > 0) return ClaudeLocalSourceState.NoLogs;
            return ClaudeLocalSourceState.NotInstalled;
        }
    }

    /// <summary>Stored/diagnostic summary in Chinese (translated at display time via PulseLocalization.Display).</summary>
    public string Summary
    {
        get
        {
            var parts = new List<string> { $"本地日志 {JsonlFiles.Count} 个" };
            if (DesktopChecked)
            {
                parts.Add(DesktopAppFound || DesktopSessionCount > 0
                    ? $"Claude Desktop 会话 {DesktopSessionCount} 个"
                    : "未发现 Claude Desktop");
            }
            if (UnreadableRoots.Count > 0)
                parts.Add($"无法读取 {UnreadableRoots.Count} 个目录");
            return string.Join(" · ", parts);
        }
    }
}

public static class ClaudeSourceDiscovery
{
    public static IReadOnlyList<string> ProjectRoots(IProviderPathResolver paths, ClaudeSourceOptions options)
    {
        var roots = new List<string>(paths.GetClaudeProjectRoots());
        foreach (var raw in options.ResolvedExtraRoots)
        {
            var trimmed = raw?.Trim() ?? "";
            if (trimmed.Length == 0) continue;
            var projects = Path.Combine(trimmed, "projects");
            roots.Add(Directory.Exists(projects) ? projects : trimmed);
        }
        return roots.Distinct(StringComparer.OrdinalIgnoreCase).ToList();
    }

    public static ClaudeSourceProbe Probe(IProviderPathResolver paths, ClaudeSourceOptions options)
    {
        var probe = new ClaudeSourceProbe();
        var baseRoots = paths.GetClaudeProjectRoots();
        var customConfig = Environment.GetEnvironmentVariable("CLAUDE_CONFIG_DIR");
        probe.CliConfigFound = baseRoots.Any(r => Directory.Exists(Path.GetDirectoryName(r) ?? r))
                               || (!string.IsNullOrWhiteSpace(customConfig) && customConfig.Split(',').Any(d => Directory.Exists(d.Trim())));

        var seenRoots = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        var seenFiles = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        var opts = new EnumerationOptions { RecurseSubdirectories = true, IgnoreInaccessible = true };

        foreach (var root in ProjectRoots(paths, options))
        {
            if (!seenRoots.Add(root) || !Directory.Exists(root)) continue;
            try
            {
                // Verify readability up front
                _ = Directory.EnumerateFileSystemEntries(root).Take(1).ToList();
                probe.ScannedRoots.Add(root);
                foreach (var file in Directory.EnumerateFiles(root, "*.jsonl", opts))
                {
                    if (seenFiles.Add(file)) probe.JsonlFiles.Add(file);
                }
            }
            catch (UnauthorizedAccessException)
            {
                probe.UnreadableRoots.Add(root);
            }
            catch
            {
                probe.UnreadableRoots.Add(root);
            }
        }
        probe.JsonlFiles.Sort(StringComparer.OrdinalIgnoreCase);

        if (options.DetectDesktop)
        {
            probe.DesktopChecked = true;
            probe.DesktopAppFound = paths.IsClaudeDesktopInstalled();
            var transcriptIds = new HashSet<string>(
                probe.JsonlFiles.Select(f => Path.GetFileNameWithoutExtension(f)),
                StringComparer.OrdinalIgnoreCase);

            foreach (var sessionsRoot in paths.GetClaudeDesktopSessionsRoots())
            {
                if (!Directory.Exists(sessionsRoot)) continue;
                try
                {
                    var ids = DesktopCliSessionIds(sessionsRoot);
                    probe.DesktopSessionCount += ids.Count;
                    probe.DesktopSessionsWithoutTranscript += ids.Count(id => !string.IsNullOrEmpty(id) && !transcriptIds.Contains(id));
                }
                catch (UnauthorizedAccessException)
                {
                    probe.UnreadableRoots.Add(sessionsRoot);
                }
                catch { }
            }
        }

        return probe;
    }

    public static List<string?> DesktopCliSessionIds(string sessionsRoot)
    {
        var ids = new List<string?>();
        foreach (var account in Directory.EnumerateDirectories(sessionsRoot))
        {
            foreach (var org in Directory.EnumerateDirectories(account))
            {
                foreach (var entry in Directory.EnumerateFiles(org, "local_*.json"))
                    ids.Add(ParseDesktopCliSessionId(entry));
            }
        }
        return ids;
    }

    public static string? ParseDesktopCliSessionId(string path)
    {
        try
        {
            using var doc = JsonDocument.Parse(File.ReadAllBytes(path));
            if (doc.RootElement.ValueKind == JsonValueKind.Object
                && doc.RootElement.TryGetProperty("cliSessionId", out var el)
                && el.ValueKind == JsonValueKind.String)
            {
                var id = el.GetString();
                return string.IsNullOrEmpty(id) ? null : id;
            }
        }
        catch { }
        return null;
    }
}

public enum ClaudeQuotaOutcomeKind
{
    Disabled,
    NoCredential,
    Expired,
    Throttled,
    RateLimited,
    Unauthorized,
    HttpError,
    NetworkError,
    UnrecognizedPayload,
    Success
}

public sealed record ClaudeQuotaOutcome(ClaudeQuotaOutcomeKind Kind, DateTimeOffset? Timestamp = null, int? StatusCode = null)
{
    public string Message => Kind switch
    {
        ClaudeQuotaOutcomeKind.Disabled => "在线查询未开启，只能等 Claude 写入新的本地记录",
        ClaudeQuotaOutcomeKind.NoCredential => "未找到 Claude Code CLI 登录。桌面版会话日志不含订阅额度，可在设置中启用额度缓存或登录 CLI。",
        ClaudeQuotaOutcomeKind.Expired => $"Claude Code 登录凭据已于 {PulseDateHelpers.FormatLocalClock(Timestamp)} 过期，在终端使用一次 Claude Code 即可续期",
        ClaudeQuotaOutcomeKind.Throttled => $"在线额度 1 分钟内已查询过，下次 {PulseDateHelpers.FormatLocalClock(Timestamp)}",
        ClaudeQuotaOutcomeKind.RateLimited => $"额度接口限流（HTTP 429），{PulseDateHelpers.FormatLocalClock(Timestamp)} 后重试",
        ClaudeQuotaOutcomeKind.Unauthorized => $"Claude 登录已过期或无权限（HTTP {StatusCode ?? 401}），请重新登录 Claude Code",
        ClaudeQuotaOutcomeKind.HttpError => $"额度接口返回 HTTP {StatusCode ?? 0}",
        ClaudeQuotaOutcomeKind.NetworkError => "无法连接额度接口（网络错误或超时）",
        ClaudeQuotaOutcomeKind.UnrecognizedPayload => "额度接口返回格式无法识别（待验证）",
        ClaudeQuotaOutcomeKind.Success => "在线额度已更新",
        _ => ""
    };
}

public static class ClaudeStatusResolver
{
    public static readonly TimeSpan CacheFreshness = TimeSpan.FromMinutes(30);

    public static (ProviderHealthStatus Status, string Message) Unavailable(
        ClaudeSourceProbe probe, ClaudeQuotaOutcome quota, ClaudeSourceOptions options) => probe.State switch
    {
        ClaudeLocalSourceState.Ready => (ProviderHealthStatus.Normal, quota.Message),
        ClaudeLocalSourceState.PermissionDenied => (ProviderHealthStatus.PermissionDenied,
            $"无法读取 {probe.UnreadableRoots.FirstOrDefault() ?? ""}（权限不足）。请检查该目录权限"),
        ClaudeLocalSourceState.DesktopTranscriptsNotFound => (ProviderHealthStatus.Unsupported,
            "检测到 Claude Desktop 内置 Claude Code 会话，但在已知目录中未找到对应日志。可在设置 › 数据源 › Claude Code 中添加日志目录"),
        ClaudeLocalSourceState.NoLogs => (ProviderHealthStatus.Disconnected,
            $"已检测到 Claude Code，但还没有本地会话日志。{quota.Message}"),
        _ => (ProviderHealthStatus.Disconnected,
            options.DetectDesktop
                ? "未检测到 Claude Code CLI 或 Claude Desktop"
                : "未检测到 Claude Code CLI（~/.claude）。如使用 Claude Desktop，请在设置 › 数据源 › Claude Code 中开启桌面版检测")
    };
}

/// <summary>Picks the newest valid reading per window regardless of source, borrowing reset times when safe.</summary>
public static class ClaudeQuotaMerge
{
    public static IReadOnlyList<QuotaWindowSnapshot> Newest(IEnumerable<QuotaWindowSnapshot> readings, DateTimeOffset now)
    {
        return readings
            .Where(w => IsCurrent(w, now))
            .GroupBy(w => $"{w.PoolId}:{w.WindowId}", StringComparer.OrdinalIgnoreCase)
            .Select(group =>
            {
                var sorted = group.OrderByDescending(w => w.CapturedAt).ToList();
                var best = sorted[0];
                if (best.ResetsAt is null)
                {
                    foreach (var earlier in sorted.Skip(1))
                    {
                        var borrowed = BorrowReset(earlier, best);
                        if (borrowed is not null) { best = borrowed; break; }
                    }
                }
                return best.AccountHash == "default" ? best : best with { AccountHash = "default" };
            })
            .OrderBy(w => w.PoolId != "claude" ? 1 : 0)
            .ThenBy(w => w.WindowMinutes ?? 0)
            .ThenBy(w => w.PoolId, StringComparer.Ordinal)
            .ToList();
    }

    private static bool IsCurrent(QuotaWindowSnapshot w, DateTimeOffset now)
    {
        if (!w.UsedPercent.HasValue || w.CapturedAt > now) return false;
        if (w.ResetsAt.HasValue) return w.ResetsAt.Value > now;
        return (now - w.CapturedAt).TotalMinutes < (w.WindowMinutes ?? 0);
    }

    private static QuotaWindowSnapshot? BorrowReset(QuotaWindowSnapshot earlier, QuotaWindowSnapshot window)
    {
        if (!earlier.ResetsAt.HasValue || !window.WindowMinutes.HasValue || !window.UsedPercent.HasValue || !earlier.UsedPercent.HasValue)
            return null;
        var reset = earlier.ResetsAt.Value;
        var start = reset.AddMinutes(-window.WindowMinutes.Value);
        if (start > window.CapturedAt || window.UsedPercent.Value < earlier.UsedPercent.Value - 1.0)
            return null;
        return window with
        {
            ResetsAt = reset,
            StartsAt = start,
            PlanName = window.PlanName ?? earlier.PlanName
        };
    }
}

public static class ClaudeUsageCache
{
    public static IReadOnlyList<QuotaWindowSnapshot> Windows(byte[] data, DateTimeOffset now)
    {
        try
        {
            using var doc = JsonDocument.Parse(data);
            var root = doc.RootElement;
            if (!root.TryGetProperty("oauthAccount", out var profile) || profile.ValueKind != JsonValueKind.Object) return [];
            var account = CodexQuotaMapper.GetString(profile, "accountUuid");
            if (string.IsNullOrEmpty(account)) return [];
            if (!root.TryGetProperty("cachedUsageUtilization", out var cache) || cache.ValueKind != JsonValueKind.Object) return [];
            if (!string.Equals(CodexQuotaMapper.GetString(cache, "accountUuid"), account, StringComparison.Ordinal)) return [];
            var ms = CodexQuotaMapper.GetNullableDouble(cache, "fetchedAtMs");
            if (!ms.HasValue || !cache.TryGetProperty("utilization", out var body) || body.ValueKind != JsonValueKind.Object) return [];
            var captured = DateTimeOffset.FromUnixTimeMilliseconds((long)ms.Value);
            if (captured > now) return [];
            var payload = JsonSerializer.SerializeToUtf8Bytes(body);
            return OtherQuotaMappers.FromClaudeOAuth(payload, captured, "claude_usage_cache")
                .Where(w => w.ResetsAt.HasValue && w.ResetsAt.Value > now && w.UsedPercent is >= 0 and <= 100)
                .ToList();
        }
        catch { return []; }
    }
}

public static class ClaudeDesktopUsage
{
    public static IReadOnlyList<QuotaWindowSnapshot> Windows(string historyPath, byte[] profileData, DateTimeOffset now)
    {
        if (!File.Exists(historyPath)) return [];
        try
        {
            var fi = new FileInfo(historyPath);
            if (fi.Length > 4_194_304) return [];
            using var pDoc = JsonDocument.Parse(profileData);
            if (!pDoc.RootElement.TryGetProperty("oauthAccount", out var oa)) return [];
            var org = CodexQuotaMapper.GetString(oa, "organizationUuid");
            if (string.IsNullOrEmpty(org)) return [];

            using var hDoc = JsonDocument.Parse(File.ReadAllBytes(historyPath));
            var hRoot = hDoc.RootElement;
            if (!hRoot.TryGetProperty("version", out var vEl) || vEl.GetInt32() != 2) return [];
            if (!hRoot.TryGetProperty("samples", out var samples) || samples.ValueKind != JsonValueKind.Array) return [];

            var nowMs = now.ToUnixTimeMilliseconds();
            double? bestT = null;
            double? bestFh = null;
            double? bestSd = null;
            foreach (var s in samples.EnumerateArray())
            {
                if (!string.Equals(CodexQuotaMapper.GetString(s, "org"), org, StringComparison.Ordinal)) continue;
                var t = CodexQuotaMapper.GetNullableDouble(s, "t");
                if (!t.HasValue || t.Value > nowMs) continue;
                if (bestT.HasValue && t.Value <= bestT.Value) continue;
                if (!s.TryGetProperty("u", out var u) || u.ValueKind != JsonValueKind.Object) continue;
                bestT = t.Value;
                bestFh = CodexQuotaMapper.GetNullableDouble(u, "fh");
                bestSd = CodexQuotaMapper.GetNullableDouble(u, "sd");
            }
            if (!bestT.HasValue) return [];
            var captured = DateTimeOffset.FromUnixTimeMilliseconds((long)bestT.Value);
            var list = new List<QuotaWindowSnapshot>();
            void Add(double? used, string id, string label, int mins)
            {
                if (!used.HasValue || used.Value < 0 || used.Value > 100) return;
                if ((now - captured).TotalMinutes >= mins) return;
                list.Add(new QuotaWindowSnapshot(
                    ProviderId.Claude, "desktop", "claude", "Claude", id, label, mins,
                    100 - used.Value, used.Value, null, null, null, null, null, null,
                    "claude_desktop_history", captured));
            }
            Add(bestFh, "session", "5 小时窗口", 300);
            Add(bestSd, "weekly", "周窗口", 10_080);
            return list;
        }
        catch { return []; }
    }
}

/// <summary>Official Claude Code StatusLine receiver: persists only 5h/7d percentages and reset epochs.</summary>
public static class ClaudeStatusLine
{
    private sealed record StoredWindow(double Used, double Reset);
    private sealed record StoredSnapshot(double Captured, StoredWindow? FiveHour, StoredWindow? SevenDay);

    public static string DirectoryPath(string? dataDir = null) =>
        Path.Combine(dataDir ?? PulseDataPaths.DefaultDataDirectory(), "ClaudeStatusLine");

    public static string QuotaFilePath(string? dataDir = null) =>
        Path.Combine(DirectoryPath(dataDir), "quota.json");

    public static string Capture(byte[] input, DateTimeOffset now, string? dataDir = null)
    {
        using var doc = JsonDocument.Parse(input);
        var root = doc.RootElement;
        if (root.ValueKind != JsonValueKind.Object) return "";
        var nowSec = now.ToUnixTimeMilliseconds() / 1000.0;

        StoredWindow? Read(string name)
        {
            if (!root.TryGetProperty("rate_limits", out var limits) || limits.ValueKind != JsonValueKind.Object) return null;
            if (!limits.TryGetProperty(name, out var w) || w.ValueKind != JsonValueKind.Object) return null;
            var used = CodexQuotaMapper.GetNullableDouble(w, "used_percentage");
            var reset = CodexQuotaMapper.GetNullableDouble(w, "resets_at");
            if (!used.HasValue || !reset.HasValue || used.Value < 0 || used.Value > 100 || reset.Value <= nowSec) return null;
            return new StoredWindow(used.Value, reset.Value);
        }

        var snap = new StoredSnapshot(nowSec, Read("five_hour"), Read("seven_day"));
        var dir = DirectoryPath(dataDir);
        Directory.CreateDirectory(dir);
        var file = QuotaFilePath(dataDir);
        var tmp = file + ".tmp";
        File.WriteAllBytes(tmp, JsonSerializer.SerializeToUtf8Bytes(snap));
        File.Move(tmp, file, true);

        var parts = new List<string>();
        if (snap.FiveHour is not null) parts.Add($"5h {100 - snap.FiveHour.Used:F1}%");
        if (snap.SevenDay is not null) parts.Add($"7d {100 - snap.SevenDay.Used:F1}%");
        return string.Join(" · ", parts);
    }

    public static IReadOnlyList<QuotaWindowSnapshot> Windows(DateTimeOffset now, string? dataDir = null)
    {
        var file = QuotaFilePath(dataDir);
        if (!File.Exists(file)) return [];
        try
        {
            var fi = new FileInfo(file);
            if (fi.Length >= 4096) return [];
            var snap = JsonSerializer.Deserialize<StoredSnapshot>(File.ReadAllBytes(file));
            if (snap is null) return [];
            var nowSec = now.ToUnixTimeMilliseconds() / 1000.0;
            if (snap.Captured > nowSec) return [];
            var captured = DateTimeOffset.FromUnixTimeMilliseconds((long)(snap.Captured * 1000.0));

            QuotaWindowSnapshot? Map(StoredWindow? w, string id, string label, int mins)
            {
                if (w is null || w.Used < 0 || w.Used > 100 || w.Reset <= nowSec) return null;
                var reset = DateTimeOffset.FromUnixTimeMilliseconds((long)(w.Reset * 1000.0));
                return new QuotaWindowSnapshot(
                    ProviderId.Claude, "statusline", "claude", "Claude", id, label, mins,
                    100 - w.Used, w.Used, reset, null, null, null, null, null,
                    "claude_statusline", captured, reset.AddMinutes(-mins));
            }

            var list = new List<QuotaWindowSnapshot>();
            if (Map(snap.FiveHour, "session", "5 小时窗口", 300) is { } w5) list.Add(w5);
            if (Map(snap.SevenDay, "weekly", "周窗口", 10_080) is { } w7) list.Add(w7);
            return list;
        }
        catch { return []; }
    }
}
