using System.Text.Json;
using System.Text.Json.Serialization;
using Pulse.Core.Abstractions;
using Pulse.Core.Domain;

namespace Pulse.Core.Widgets;

/// <summary>
/// Shared schema v2 widget snapshot contract matching Pulse macOS PulseWidgetSnapshot.swift.
/// Consumed by BOTH Windows 11 Native Widgets Board (Adaptive Cards) and optional Floating Desktop Widgets.
/// Zero duplicate log scans or API calls.
/// </summary>
public enum PulseWidgetKind
{
    Summary,
    Quotas,
    AntigravityQuotas,
    DailyModels,
    TopModels,
    Heatmap
}

public static class PulseWidgetKindExtensions
{
    public static string ToIdString(this PulseWidgetKind k) => k switch
    {
        PulseWidgetKind.Summary => "PulseSummary",
        PulseWidgetKind.Quotas => "PulseQuotas",
        PulseWidgetKind.AntigravityQuotas => "PulseAntigravityQuotas",
        PulseWidgetKind.DailyModels => "PulseDailyModels",
        PulseWidgetKind.TopModels => "PulseTopModels",
        PulseWidgetKind.Heatmap => "PulseHeatmap",
        _ => "PulseSummary"
    };

    public static PulseWidgetKind Parse(string? raw) => raw switch
    {
        "PulseQuotas" => PulseWidgetKind.Quotas,
        "PulseAntigravityQuotas" => PulseWidgetKind.AntigravityQuotas,
        "PulseDailyModels" => PulseWidgetKind.DailyModels,
        "PulseTopModels" => PulseWidgetKind.TopModels,
        "PulseHeatmap" => PulseWidgetKind.Heatmap,
        _ => PulseWidgetKind.Summary
    };

    public static string DisplayName(this PulseWidgetKind k) => k switch
    {
        PulseWidgetKind.Summary => "今日用量",
        PulseWidgetKind.Quotas => "实时配额",
        PulseWidgetKind.AntigravityQuotas => "Antigravity 额度",
        PulseWidgetKind.DailyModels => "今日模型",
        PulseWidgetKind.TopModels => "热门模型",
        PulseWidgetKind.Heatmap => "活跃热力图",
        _ => "今日用量"
    };

    public static string DeepLink(this PulseWidgetKind k, string? topPeriodLabel = null) => k switch
    {
        PulseWidgetKind.Summary => "pulse://today",
        PulseWidgetKind.Quotas => "pulse://quotas",
        PulseWidgetKind.AntigravityQuotas => "pulse://quotas",
        PulseWidgetKind.DailyModels => "pulse://models-today",
        PulseWidgetKind.TopModels => topPeriodLabel == "近 30 天" ? "pulse://models-month" : "pulse://models",
        PulseWidgetKind.Heatmap => "pulse://activity",
        _ => "pulse://overview"
    };
}

public sealed record PulseWidgetQuotaEntry(
    string Id, string ProviderId, string ProviderName, string Abbreviation,
    string PoolName, string WindowLabel, double RemainingPercent, double UsedPercent,
    DateTimeOffset? ResetsAt, bool IsStale, bool IsAtRisk,
    int? ResetsAvailableCount = null, DateTimeOffset? NextResetExpiry = null);

public sealed record PulseWidgetDailyPoint(string Day, long Tokens);
public sealed record PulseWidgetModelEntry(string Id, string Name, string ProviderId, long Tokens, double SharePercent);
public sealed record PulseWidgetProviderEntry(string Id, string Name, long Tokens, double SharePercent);
public sealed record PulseWidgetHeatmap(IReadOnlyList<int[]> Weeks, int ActiveDays, int StreakDays)
{
    public static readonly PulseWidgetHeatmap Empty = new([], 0, 0);
}

public sealed record PulseWidgetSnapshot(
    int Version,
    DateTimeOffset UpdatedAt,
    string CurrencySymbol,
    double CurrencyRate,
    string TokenUnitStyle,
    bool ShowRemainingMode,
    long TodayTotalTokens,
    long YesterdayTotalTokens,
    double? TodayDeltaPercent,
    double TodayEstimatedApiEquivalentUsd,
    double TodayCacheSavingsUsd,
    bool TodayHasUnpricedUsage,
    long Last7dTokens,
    double Last7dEstimatedUsd,
    long Last30dTokens,
    double Last30dEstimatedUsd,
    long AllTimeTokens,
    IReadOnlyList<PulseWidgetDailyPoint> DailyTrend,
    IReadOnlyList<PulseWidgetProviderEntry> TodayProviders,
    IReadOnlyList<PulseWidgetModelEntry> TodayModels,
    string TopModelsPeriodLabel,
    IReadOnlyList<PulseWidgetModelEntry> TopModels,
    IReadOnlyList<PulseWidgetQuotaEntry> Quotas,
    PulseWidgetHeatmap Heatmap)
{
    public const int SchemaVersion = 2;

    public static readonly PulseWidgetSnapshot Empty = new(
        SchemaVersion, DateTimeOffset.MinValue, "$", 1.0, "english", true,
        0, 0, null, 0, 0, false, 0, 0, 0, 0, 0,
        [], [], [], "近 7 天", [], [], PulseWidgetHeatmap.Empty);

    public bool IsCurrentDay(DateTimeOffset now) =>
        UpdatedAt != DateTimeOffset.MinValue && UpdatedAt.ToLocalTime().Date == now.ToLocalTime().Date;

    public string FormatTokens(long val) =>
        PulseDateHelpers.FormatCompactTokens(val, TokenUnitStyleExtensions.Parse(TokenUnitStyle));

    public string FormatCost(double usd, bool hasUnpriced = false)
    {
        var converted = usd * (CurrencyRate > 0 ? CurrencyRate : 1.0);
        var formatted = converted >= 1000 ? $"{CurrencySymbol}{Math.Round(converted):N0}" : $"{CurrencySymbol}{converted:F2}";
        return hasUnpriced ? $"≥ {formatted}" : formatted;
    }
}

public static class PulseWidgetSnapshotStore
{
    private static readonly JsonSerializerOptions JsonOpts = new()
    {
        PropertyNamingPolicy = JsonNamingPolicy.CamelCase,
        DefaultIgnoreCondition = JsonIgnoreCondition.WhenWritingNull
    };

    public static bool Write(PulseWidgetSnapshot snapshot, string? path = null)
    {
        try
        {
            var target = path ?? PulseDataPaths.WidgetSnapshotPath();
            var dir = Path.GetDirectoryName(target);
            if (!string.IsNullOrEmpty(dir)) Directory.CreateDirectory(dir);
            var tmp = target + ".tmp";
            File.WriteAllBytes(tmp, JsonSerializer.SerializeToUtf8Bytes(snapshot, JsonOpts));
            File.Move(tmp, target, true);
            return true;
        }
        catch { return false; }
    }

    public static PulseWidgetSnapshot? Read(string? path = null)
    {
        try
        {
            var target = path ?? PulseDataPaths.WidgetSnapshotPath();
            if (!File.Exists(target)) return null;
            var snap = JsonSerializer.Deserialize<PulseWidgetSnapshot>(File.ReadAllBytes(target), JsonOpts);
            return snap is { Version: PulseWidgetSnapshot.SchemaVersion } ? snap : null;
        }
        catch { return null; }
    }
}

/// <summary>Builds native Windows 11 Adaptive Card v1.5 JSON for all 6 Pulse widgets.</summary>
public static class AdaptiveCardTemplateBuilder
{
    public static string BuildCardJson(PulseWidgetKind kind, PulseWidgetSnapshot snap, string size = "medium", DateTimeOffset? nowOverride = null)
    {
        var now = nowOverride ?? DateTimeOffset.Now;
        var isSmall = string.Equals(size, "small", StringComparison.OrdinalIgnoreCase);
        var isLarge = string.Equals(size, "large", StringComparison.OrdinalIgnoreCase);
        var deepLink = kind.DeepLink(snap.TopModelsPeriodLabel);

        var body = kind switch
        {
            PulseWidgetKind.Summary => BuildSummaryBody(snap, isSmall, isLarge, now),
            PulseWidgetKind.Quotas => BuildQuotasBody(snap, false, isSmall, isLarge, now),
            PulseWidgetKind.AntigravityQuotas => BuildQuotasBody(snap, true, isSmall, isLarge, now),
            PulseWidgetKind.DailyModels => BuildModelsBody(snap, true, isSmall, isLarge),
            PulseWidgetKind.TopModels => BuildModelsBody(snap, false, isSmall, isLarge),
            PulseWidgetKind.Heatmap => BuildHeatmapBody(snap, isLarge, now),
            _ => BuildSummaryBody(snap, isSmall, isLarge, now)
        };

        var card = new Dictionary<string, object>
        {
            ["type"] = "AdaptiveCard",
            ["$schema"] = "http://adaptivecards.io/schemas/adaptive-card.json",
            ["version"] = "1.5",
            ["selectAction"] = new Dictionary<string, object>
            {
                ["type"] = "Action.Execute",
                ["verb"] = "open",
                ["data"] = new Dictionary<string, object> { ["action"] = "open", ["url"] = deepLink }
            },
            ["body"] = body
        };
        return JsonSerializer.Serialize(card);
    }

    private static List<object> BuildSummaryBody(PulseWidgetSnapshot s, bool small, bool large, DateTimeOffset now)
    {
        var today = s.IsCurrentDay(now) ? s.TodayTotalTokens : 0;
        var deltaText = s.TodayDeltaPercent.HasValue
            ? (Math.Round(s.TodayDeltaPercent.Value) == 0 ? "持平" : $"{(s.TodayDeltaPercent.Value > 0 ? "▲" : "▼")} {Math.Abs(Math.Round(s.TodayDeltaPercent.Value)):F0}%")
            : "—";
        var apiText = today <= 0 ? "—" : (s.TodayEstimatedApiEquivalentUsd <= 0 && s.TodayHasUnpricedUsage ? "未定价" : s.FormatCost(s.TodayEstimatedApiEquivalentUsd, s.TodayHasUnpricedUsage));

        var items = new List<object>
        {
            Text("今日用量", "Small", true, true),
            Text(today > 0 ? s.FormatTokens(today) : "—", small ? "ExtraLarge" : "Large", true, false),
            Text($"{deltaText} · API {apiText}", "Small", false, true)
        };

        if (!small)
        {
            items.Add(Text($"近 7 天 {s.FormatTokens(s.Last7dTokens)} ({s.FormatCost(s.Last7dEstimatedUsd)})", "Small", false, true));
        }
        if (large)
        {
            items.Add(Text($"近 30 天 {s.FormatTokens(s.Last30dTokens)} ({s.FormatCost(s.Last30dEstimatedUsd)})", "Small", false, true));
            foreach (var m in s.TopModels.Take(3))
                items.Add(Text($"• {m.Name}  {s.FormatTokens(m.Tokens)} ({m.SharePercent:F0}%)", "Small", false, false));
        }
        return items;
    }

    private static List<object> BuildQuotasBody(PulseWidgetSnapshot s, bool agOnly, bool small, bool large, DateTimeOffset now)
    {
        var title = agOnly ? "Antigravity 额度" : "实时配额";
        var items = new List<object> { Text(title, "Small", true, true) };
        var filtered = s.Quotas
            .Where(q => !agOnly || string.Equals(q.ProviderId, "antigravity", StringComparison.OrdinalIgnoreCase))
            .Where(q => !string.Equals(q.ProviderId, "deepseek", StringComparison.OrdinalIgnoreCase))
            .Take(small ? 2 : (large ? 8 : 4))
            .ToList();

        if (filtered.Count == 0)
        {
            items.Add(Text(agOnly ? "暂无 Antigravity 额度快照" : "暂无实时配额数据", "Small", false, true));
            return items;
        }
        foreach (var q in filtered)
        {
            var val = s.ShowRemainingMode ? q.RemainingPercent : q.UsedPercent;
            var word = s.ShowRemainingMode ? "余" : "用";
            var cd = PulseDateHelpers.CompactCountdown(q.ResetsAt, now);
            var warn = q.IsAtRisk ? " ⏳" : "";
            var pool = agOnly ? q.PoolName : $"{q.ProviderName} · {q.PoolName}";
            items.Add(Text($"{pool} {q.WindowLabel}{warn}   {word} {val:F0}%{(cd is not null ? $" · {cd}" : "")}", "Small", true, false));
        }
        return items;
    }

    private static List<object> BuildModelsBody(PulseWidgetSnapshot s, bool today, bool small, bool large)
    {
        var list = (today ? s.TodayModels : s.TopModels).Take(small ? 3 : (large ? 6 : 4)).ToList();
        var items = new List<object> { Text(today ? "今日模型 · 按用量" : $"热门模型 · {s.TopModelsPeriodLabel}", "Small", true, true) };
        if (list.Count == 0)
        {
            items.Add(Text("暂无模型用量记录", "Small", false, true));
            return items;
        }
        foreach (var m in list)
            items.Add(Text($"{m.Name}   {s.FormatTokens(m.Tokens)} ({m.SharePercent:F0}%)", "Small", false, false));
        return items;
    }

    private static List<object> BuildHeatmapBody(PulseWidgetSnapshot s, bool large, DateTimeOffset now)
    {
        var items = new List<object>
        {
            Text($"活跃热力图 · 连续 {s.Heatmap.StreakDays} 天", "Small", true, true),
            Text($"{s.FormatTokens(s.AllTimeTokens > 0 ? s.AllTimeTokens : s.Last30dTokens)} 总计 · {s.Heatmap.ActiveDays} 活跃天", "Medium", true, false)
        };
        if (large)
            items.Add(Text($"近 30 天 {s.FormatTokens(s.Last30dTokens)} · 今日 {(s.IsCurrentDay(now) ? s.FormatTokens(s.TodayTotalTokens) : "0")}", "Small", false, true));
        items.Add(Text($"已记录 {s.Heatmap.Weeks.Count} 周热力分布（点击打开详情）", "Small", false, true));
        return items;
    }

    private static Dictionary<string, object> Text(string text, string size, bool bold, bool subtle) => new()
    {
        ["type"] = "TextBlock",
        ["text"] = text,
        ["size"] = size,
        ["weight"] = bold ? "Bolder" : "Default",
        ["isSubtle"] = subtle,
        ["wrap"] = false
    };
}
