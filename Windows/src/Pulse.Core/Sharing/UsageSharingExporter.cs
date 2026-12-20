using System.Text.Json;
using Pulse.Core.Abstractions;
using Pulse.Core.Domain;

namespace Pulse.Core.Sharing;

public sealed record SharedWindowDto(
    string PoolId, string PoolName, string WindowId, string WindowLabel,
    double? RemainingPercent, double? UsedPercent, DateTimeOffset? ResetsAt,
    DateTimeOffset? RunsOutAt, double? CreditsRemaining, double? CreditsUsd, int? ResetsAvailableCount);

public sealed record SharedProviderDto(
    string Id, string DisplayName, string Status, string? PlanName, string SourceLabel,
    IReadOnlyList<SharedWindowDto> Windows, string? Error);

public sealed record UsageShareDocument(
    int SchemaVersion, DateTimeOffset UpdatedAt, long TodayTotalTokens,
    double TodayEstimatedApiEquivalentUsd, double TodayCacheSavingsUsd,
    IReadOnlyList<SharedProviderDto> Providers);

public static class UsageSharingExporter
{
    public static void Write(UsageShareDocument doc, string? path = null)
    {
        var target = path ?? PulseDataPaths.SharedUsageJsonPath();
        var dir = Path.GetDirectoryName(target)!;
        Directory.CreateDirectory(dir);
        var tmp = target + ".tmp";
        var json = JsonSerializer.SerializeToUtf8Bytes(doc, new JsonSerializerOptions { WriteIndented = true, PropertyNamingPolicy = JsonNamingPolicy.CamelCase });
        File.WriteAllBytes(tmp, json);
        TryRestrictToCurrentUser(tmp);
        File.Move(tmp, target, true);
        TryRestrictToCurrentUser(target);
    }

    /// <summary>Optional platform hook (e.g. Windows NTFS ACL restriction) applied to the written file.</summary>
    public static Action<string>? RestrictFileHandler { get; set; }

    private static void TryRestrictToCurrentUser(string filePath)
    {
        try { RestrictFileHandler?.Invoke(filePath); } catch { }
    }

    public static void Remove(string? path = null)
    {
        var target = path ?? PulseDataPaths.SharedUsageJsonPath();
        try { if (File.Exists(target)) File.Delete(target); } catch { }
    }
}
