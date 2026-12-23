using System.Diagnostics;
using System.Text;
using Pulse.Core.Abstractions;

namespace Pulse.Windows.Services.Paths;

public enum WslScanMode
{
    AutoUnion,
    WindowsOnly,
    WslOnly
}

public sealed class CustomDataPaths
{
    public string? CodexHome { get; set; }
    public string? AntigravityHome { get; set; }
    public string? DeepSeekHome { get; set; }
    public string? ClaudeHome { get; set; }
    public string? GeminiHome { get; set; }
    public string? OpenCodeHome { get; set; }
    public string? AgyCliPath { get; set; }
}

/// <summary>
/// Unified Windows + custom + WSL path resolver.
/// Implements safe local SQLite snapshot copying for databases on WSL UNC shares
/// to prevent WAL corruption and file-locking hangs.
/// </summary>
public sealed class WindowsPathDiscovery : IProviderPathResolver
{
    private readonly Func<WslScanMode> _wslMode;
    private readonly Func<CustomDataPaths> _customPaths;
    private IReadOnlyList<WslPathHelpers.WslDistroInfo>? _cachedDistros;
    private DateTimeOffset _distroCacheAt = DateTimeOffset.MinValue;
    private readonly object _lock = new();

    public WindowsPathDiscovery(Func<WslScanMode> wslMode, Func<CustomDataPaths> customPaths)
    {
        _wslMode = wslMode;
        _customPaths = customPaths;
    }

    public IReadOnlyList<WslPathHelpers.WslDistroInfo> DiscoverWslDistros(bool force = false)
    {
        if (_wslMode() == WslScanMode.WindowsOnly || !OperatingSystem.IsWindows()) return [];
        lock (_lock)
        {
            if (!force && _cachedDistros is not null && (DateTimeOffset.UtcNow - _distroCacheAt).TotalMinutes < 10)
                return _cachedDistros;
        }

        var result = new List<WslPathHelpers.WslDistroInfo>();
        try
        {
            var psi = new ProcessStartInfo("wsl.exe", "-l -v")
            {
                RedirectStandardOutput = true,
                RedirectStandardError = true,
                UseShellExecute = false,
                CreateNoWindow = true
            };
            using var p = Process.Start(psi);
            if (p is not null)
            {
                using var ms = new MemoryStream();
                using var cts = new CancellationTokenSource(TimeSpan.FromSeconds(3));
                var copyTask = p.StandardOutput.BaseStream.CopyToAsync(ms, cts.Token);
                var waitTask = p.WaitForExitAsync(cts.Token);
                try
                {
                    Task.WhenAll(copyTask, waitTask).GetAwaiter().GetResult();
                }
                catch
                {
                    try { p.Kill(entireProcessTree: true); } catch { }
                }
                var parsed = WslPathHelpers.ParseWslListVerbose(ms.ToArray(), runningOnly: true);
                foreach (var d in parsed)
                {
                    var home = QueryWslUserHome(d.Name);
                    if (!string.IsNullOrWhiteSpace(home))
                        result.Add(d with { UserHome = home });
                }
            }
        }
        catch { /* wsl.exe absent or disabled */ }

        lock (_lock)
        {
            _cachedDistros = result;
            _distroCacheAt = DateTimeOffset.UtcNow;
        }
        return result;
    }

    private static string? QueryWslUserHome(string distro)
    {
        try
        {
            var psi = new ProcessStartInfo("wsl.exe")
            {
                RedirectStandardOutput = true,
                RedirectStandardError = true,
                UseShellExecute = false,
                CreateNoWindow = true,
                StandardOutputEncoding = Encoding.UTF8
            };
            psi.ArgumentList.Add("-d");
            psi.ArgumentList.Add(distro);
            psi.ArgumentList.Add("-e");
            psi.ArgumentList.Add("sh");
            psi.ArgumentList.Add("-c");
            psi.ArgumentList.Add("printf %s \"$HOME\"");
            using var p = Process.Start(psi);
            if (p is null) return null;
            using var cts = new CancellationTokenSource(TimeSpan.FromSeconds(2.5));
            var readTask = p.StandardOutput.ReadToEndAsync(cts.Token);
            var waitTask = p.WaitForExitAsync(cts.Token);
            try
            {
                Task.WhenAll(readTask, waitTask).GetAwaiter().GetResult();
                var home = readTask.GetAwaiter().GetResult().Trim();
                return home.StartsWith('/') ? home : null;
            }
            catch
            {
                try { p.Kill(entireProcessTree: true); } catch { }
                return null;
            }
        }
        catch { return null; }
    }

    private string UserProfile => Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
    private string LocalAppData => Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);
    private string AppData => Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData);

    private IEnumerable<string> BuildNativeAndWsl(
        string relativePosix,
        Func<CustomDataPaths, string?> customSelector,
        string? envVar = null,
        string? envRelativeSubpath = null,
        bool splitEnvComma = false)
    {
        var seen = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        var mode = _wslMode();
        var custom = customSelector(_customPaths());

        if (!string.IsNullOrWhiteSpace(custom) && seen.Add(custom))
            yield return custom;

        if (mode != WslScanMode.WslOnly)
        {
            if (!string.IsNullOrWhiteSpace(envVar))
            {
                var rawEnv = Environment.GetEnvironmentVariable(envVar);
                if (!string.IsNullOrWhiteSpace(rawEnv))
                {
                    var entries = splitEnvComma
                        ? rawEnv.Split(',', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries)
                        : [rawEnv.Trim()];
                    foreach (var entry in entries)
                    {
                        var resolved = string.IsNullOrEmpty(envRelativeSubpath)
                            ? entry
                            : Path.Combine(entry, envRelativeSubpath.Replace('/', Path.DirectorySeparatorChar));
                        if (!string.IsNullOrWhiteSpace(resolved) && seen.Add(resolved))
                            yield return resolved;
                    }
                }
            }
            var native = Path.Combine(UserProfile, relativePosix.Replace('/', Path.DirectorySeparatorChar));
            if (seen.Add(native)) yield return native;
        }

        if (mode != WslScanMode.WindowsOnly)
        {
            foreach (var d in DiscoverWslDistros())
            {
                if (string.IsNullOrWhiteSpace(d.UserHome)) continue;
                var posix = d.UserHome.TrimEnd('/') + "/" + relativePosix.TrimStart('/');
                var unc1 = WslPathHelpers.BuildUncPath(d, posix, preferWslLocalhost: true);
                if (Directory.Exists(unc1) || File.Exists(unc1))
                {
                    if (seen.Add(unc1)) yield return unc1;
                    continue;
                }
                var unc2 = WslPathHelpers.BuildUncPath(d, posix, preferWslLocalhost: false);
                if ((Directory.Exists(unc2) || File.Exists(unc2)) && seen.Add(unc2))
                    yield return unc2;
            }
        }
    }

    public IReadOnlyList<string> GetCodexSessionRoots()
    {
        var outList = new List<string>();
        foreach (var home in BuildNativeAndWsl(".codex", c => c.CodexHome, "CODEX_HOME"))
        {
            outList.Add(Path.Combine(home, "sessions"));
            outList.Add(Path.Combine(home, "archived_sessions"));
        }
        var apiHome = Path.Combine(UserProfile, ".codex-api");
        if (Directory.Exists(apiHome))
        {
            outList.Add(Path.Combine(apiHome, "sessions"));
            outList.Add(Path.Combine(apiHome, "archived_sessions"));
        }
        return outList.Distinct(StringComparer.OrdinalIgnoreCase).ToList();
    }

    public IReadOnlyList<string> GetCodexAuthFiles()
    {
        var outList = new List<string>();
        foreach (var home in BuildNativeAndWsl(".codex", c => c.CodexHome, "CODEX_HOME"))
            outList.Add(Path.Combine(home, "auth.json"));
        foreach (var cfgHome in BuildNativeAndWsl(".config/codex", _ => null))
            outList.Add(Path.Combine(cfgHome, "auth.json"));
        return outList.Distinct(StringComparer.OrdinalIgnoreCase).ToList();
    }

    public IReadOnlyList<string> GetAntigravityBrainRoots()
    {
        var outList = new List<string>();
        foreach (var b in BuildNativeAndWsl(".gemini/antigravity/brain", c => string.IsNullOrWhiteSpace(c.AntigravityHome) ? null : Path.Combine(c.AntigravityHome!, "brain"), "TOKENTRACKER_ANTIGRAVITY_HOME", "brain"))
            outList.Add(b);
        foreach (var b in BuildNativeAndWsl(".gemini/antigravity-ide/brain", _ => null))
            outList.Add(b);
        foreach (var b in BuildNativeAndWsl(".gemini/antigravity-cli/brain", _ => null))
            outList.Add(b);

        // Orca & T3 Code external hosts on Windows
        foreach (var sub in new[] { "agy-sessions", "antigravity-chat" })
        {
            var orcaRoot = Path.Combine(AppData, "orca", sub);
            if (!Directory.Exists(orcaRoot)) continue;
            try
            {
                foreach (var dir in Directory.EnumerateDirectories(orcaRoot))
                    outList.Add(Path.Combine(dir, "brain"));
            }
            catch { }
        }
        foreach (var t3Root in new[]
        {
            Path.Combine(UserProfile, ".t3", "userdata", "providers", "antigravity"),
            Path.Combine(AppData, "T3 Code", "providers", "antigravity")
        })
        {
            if (!Directory.Exists(t3Root)) continue;
            try
            {
                foreach (var dir in Directory.EnumerateDirectories(t3Root))
                {
                    var brain = Path.Combine(dir, "brain");
                    if (Directory.Exists(brain)) outList.Add(brain);
                }
            }
            catch { }
        }
        return outList.Distinct(StringComparer.OrdinalIgnoreCase).ToList();
    }

    public IReadOnlyList<string> GetAntigravitySummaryDbs() =>
        BuildNativeAndWsl(".gemini/antigravity/conversation_summaries.db", _ => null)
            .Concat(BuildNativeAndWsl(".gemini/antigravity-ide/conversation_summaries.db", _ => null))
            .Concat(BuildNativeAndWsl(".gemini/antigravity-cli/conversation_summaries.db", _ => null))
            .Distinct(StringComparer.OrdinalIgnoreCase).ToList();

    public IReadOnlyList<string> GetAntigravityCliDirs()
    {
        var list = new List<string>();
        var custom = _customPaths().AgyCliPath;
        if (!string.IsNullOrWhiteSpace(custom))
        {
            var dir = File.Exists(custom) ? Path.GetDirectoryName(custom) : custom;
            if (!string.IsNullOrEmpty(dir)) list.Add(dir);
        }
        list.Add(Path.Combine(PulseDataPaths.DefaultDataDirectory(), "Tools"));
        list.Add(Path.Combine(LocalAppData, "agy", "bin"));
        list.Add(Path.Combine(UserProfile, ".local", "bin"));
        return list;
    }

    public IReadOnlyList<string> GetDeepSeekSessionRoots() =>
        BuildNativeAndWsl(".dsh/sessions", c => string.IsNullOrWhiteSpace(c.DeepSeekHome) ? null : Path.Combine(c.DeepSeekHome!, "sessions"), "DSH_HOME", "sessions")
            .ToList();

    public IReadOnlyList<string> GetClaudeProjectRoots() =>
        BuildNativeAndWsl(".claude/projects", c => string.IsNullOrWhiteSpace(c.ClaudeHome) ? null : Path.Combine(c.ClaudeHome!, "projects"), "CLAUDE_CONFIG_DIR", "projects", splitEnvComma: true)
            .ToList();

    public IReadOnlyList<string> GetClaudeCredentialFiles() =>
        BuildNativeAndWsl(".claude/.credentials.json", c => string.IsNullOrWhiteSpace(c.ClaudeHome) ? null : Path.Combine(c.ClaudeHome!, ".credentials.json"), "CLAUDE_CONFIG_DIR", ".credentials.json", splitEnvComma: true)
            .ToList();

    public IReadOnlyList<string> GetClaudeDesktopSessionsRoots()
    {
        var list = new List<string>();
        var mode = _wslMode();
        if (mode != WslScanMode.WslOnly && !string.IsNullOrWhiteSpace(AppData))
            list.Add(Path.Combine(AppData, "Claude", "claude-code-sessions"));
        if (mode != WslScanMode.WindowsOnly)
            list.AddRange(BuildNativeAndWsl(".config/Claude/claude-code-sessions", _ => null).Where(WslPathHelpers.IsUncPath));
        return list.Distinct(StringComparer.OrdinalIgnoreCase).ToList();
    }

    public IReadOnlyList<string> GetClaudeDesktopUsageHistoryFiles()
    {
        var list = new List<string>();
        var mode = _wslMode();
        if (mode != WslScanMode.WslOnly && !string.IsNullOrWhiteSpace(AppData))
            list.Add(Path.Combine(AppData, "Claude", "plan-usage-history.json"));
        if (mode != WslScanMode.WindowsOnly)
            list.AddRange(BuildNativeAndWsl(".config/Claude/plan-usage-history.json", _ => null).Where(WslPathHelpers.IsUncPath));
        return list.Distinct(StringComparer.OrdinalIgnoreCase).ToList();
    }

    public IReadOnlyList<string> GetClaudeProfileFiles() =>
        BuildNativeAndWsl(".claude.json", c => string.IsNullOrWhiteSpace(c.ClaudeHome) ? null : Path.Combine(c.ClaudeHome!, ".claude.json"))
            .ToList();

    public bool IsClaudeDesktopInstalled()
    {
        if (!OperatingSystem.IsWindows()) return false;
        string[] candidates =
        [
            Path.Combine(LocalAppData, "AnthropicClaude"),
            Path.Combine(LocalAppData, "Programs", "claude-desktop"),
            Path.Combine(AppData, "Claude")
        ];
        return candidates.Any(Directory.Exists);
    }

    public IReadOnlyList<string> GetGeminiCliRoots() =>
        BuildNativeAndWsl(".gemini/tmp", c => string.IsNullOrWhiteSpace(c.GeminiHome) ? null : Path.Combine(c.GeminiHome!, "tmp"), "GEMINI_HOME", "tmp")
            .ToList();

    public IReadOnlyList<string> GetOpenCodeDatabaseFiles() =>
        BuildNativeAndWsl(".local/share/opencode/opencode.db", c => string.IsNullOrWhiteSpace(c.OpenCodeHome) ? null : Path.Combine(c.OpenCodeHome!, "opencode.db"), "OPENCODE_HOME", "opencode.db")
            .ToList();

    public IReadOnlyList<string> GetCommandCodeProjectRoots() =>
        BuildNativeAndWsl(".commandcode/projects", _ => null).ToList();

    public IReadOnlyList<string> GetCommandCodeAuthFiles() =>
        BuildNativeAndWsl(".commandcode/auth.json", _ => null).ToList();

    public IReadOnlyList<string> GetTokenHarborConfigFiles() =>
        BuildNativeAndWsl(".tokenharbor/config.json", _ => null).ToList();

    public string? NormalizeProjectPath(string? rawPath, string sourceFilePath) =>
        WslPathHelpers.MapWslCwdToUnc(rawPath, sourceFilePath);

    public IDisposable OpenSafeLocalSqliteCopy(string dbPath, out string localDbPath)
    {
        if (!WslPathHelpers.IsUncPath(dbPath))
        {
            localDbPath = dbPath;
            return NoopDisposable.Instance;
        }
        var tempDir = Path.Combine(Path.GetTempPath(), $"pulse-sqlite-snap-{Guid.NewGuid():N}");
        Directory.CreateDirectory(tempDir);
        localDbPath = Path.Combine(tempDir, Path.GetFileName(dbPath));
        File.Copy(dbPath, localDbPath, true);
        foreach (var suf in new[] { "-wal", "-shm", "-journal" })
        {
            if (File.Exists(dbPath + suf))
                File.Copy(dbPath + suf, localDbPath + suf, true);
        }
        return new TempDirLease(tempDir);
    }

    private sealed class NoopDisposable : IDisposable
    {
        public static readonly NoopDisposable Instance = new();
        public void Dispose() { }
    }

    private sealed class TempDirLease(string dir) : IDisposable
    {
        public void Dispose()
        {
            try { if (Directory.Exists(dir)) Directory.Delete(dir, true); } catch { }
        }
    }
}
