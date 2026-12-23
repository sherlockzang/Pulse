using Pulse.Core.Domain;

namespace Pulse.Core.Abstractions;

public sealed record PulseHttpRequest(
    string Method,
    Uri Url,
    IReadOnlyDictionary<string, string>? Headers = null,
    byte[]? Body = null,
    double TimeoutSeconds = 15.0);

public sealed record PulseHttpResponse(
    int StatusCode,
    IReadOnlyDictionary<string, string> Headers,
    byte[] Body)
{
    public string? GetHeader(string name)
    {
        foreach (var kv in Headers)
        {
            if (string.Equals(kv.Key, name, StringComparison.OrdinalIgnoreCase))
                return kv.Value;
        }
        return null;
    }
}

public interface IPulseHttpClient
{
    Task<PulseHttpResponse> SendAsync(PulseHttpRequest request, CancellationToken ct = default);
}

public interface ICredentialStore
{
    string? Read(string account);
    void Write(string account, string secret);
    void Delete(string account);
}

public sealed record CommandResult(int ExitCode, string Stdout, string Stderr);

public interface ICommandRunner
{
    Task<CommandResult> RunAsync(
        string executable,
        IReadOnlyList<string> arguments,
        IReadOnlyDictionary<string, string>? environment = null,
        double timeoutSeconds = 15.0,
        CancellationToken ct = default);

    string? FindExecutable(string name, IReadOnlyList<string>? extraDirectories = null);
}

public interface IProviderPathResolver
{
    IReadOnlyList<string> GetCodexSessionRoots();
    IReadOnlyList<string> GetCodexAuthFiles();
    IReadOnlyList<string> GetAntigravityBrainRoots();
    IReadOnlyList<string> GetAntigravitySummaryDbs();
    IReadOnlyList<string> GetAntigravityCliDirs();
    IReadOnlyList<string> GetDeepSeekSessionRoots();
    IReadOnlyList<string> GetClaudeProjectRoots();
    IReadOnlyList<string> GetClaudeCredentialFiles();
    IReadOnlyList<string> GetClaudeDesktopSessionsRoots() => [];
    IReadOnlyList<string> GetClaudeDesktopUsageHistoryFiles() => [];
    IReadOnlyList<string> GetClaudeProfileFiles() => [];
    bool IsClaudeDesktopInstalled() => false;
    IReadOnlyList<string> GetGeminiCliRoots();
    IReadOnlyList<string> GetOpenCodeDatabaseFiles();
    IReadOnlyList<string> GetCommandCodeProjectRoots();
    IReadOnlyList<string> GetCommandCodeAuthFiles();
    IReadOnlyList<string> GetTokenHarborConfigFiles();

    /// <summary>Re-anchors POSIX WSL paths (e.g. /home/u/repo) onto the originating UNC root.</summary>
    string? NormalizeProjectPath(string? rawPath, string sourceFilePath);

    /// <summary>Returns a safe local snapshot path for SQLite files located over WSL UNC shares.</summary>
    IDisposable OpenSafeLocalSqliteCopy(string dbPath, out string localDbPath);
}

public interface IProviderAdapter
{
    ProviderId ProviderId { get; }
    Task<ProviderFetchResult> FetchQuotaAsync(DateTimeOffset now, CancellationToken ct = default);
}

public static class PulseDataPaths
{
    public static string DefaultDataDirectory()
    {
        var env = Environment.GetEnvironmentVariable("PULSE_DATA_DIR");
        if (!string.IsNullOrWhiteSpace(env)) return env;
        var local = Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);
        if (string.IsNullOrWhiteSpace(local))
            local = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), ".local", "share");
        return Path.Combine(local, "Pulse");
    }

    public static string DefaultDatabasePath()
    {
        var env = Environment.GetEnvironmentVariable("PULSE_DB_PATH");
        if (!string.IsNullOrWhiteSpace(env)) return env;
        return Path.Combine(DefaultDataDirectory(), "pulse.sqlite");
    }

    public static string BackupsDirectory() => Path.Combine(DefaultDataDirectory(), "backups");
    public static string OpenRouterCachePath() => Path.Combine(DefaultDataDirectory(), "openrouter-pricing.json");
    public static string FxRatesCachePath() => Path.Combine(DefaultDataDirectory(), "fx-rates.json");
    public static string WidgetSnapshotPath() => Path.Combine(DefaultDataDirectory(), "pulse-widget-snapshot.json");
    public static string SharedUsageJsonPath() => Path.Combine(DefaultDataDirectory(), "Shared", "usage.json");
    public static string SettingsPath() => Path.Combine(DefaultDataDirectory(), "settings.json");
}
