using System.Globalization;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json.Serialization;

using Pulse.Core.Localization;

namespace Pulse.Core.Domain;

public static class PulseCrypto
{
    public static string AnonymousHash(string value)
    {
        var bytes = SHA256.HashData(Encoding.UTF8.GetBytes(value));
        return Convert.ToHexString(bytes.AsSpan(0, 8)).ToLowerInvariant();
    }
}

public enum ProviderId
{
    Codex,
    Antigravity,
    DeepSeek,
    Claude,
    Gemini,
    OpenCode,
    CommandCode,
    TokenHarbor,
    CustomCredits,
    Muse,
    Cursor,
    Copilot,
    Doubao
}

public static class ProviderIdExtensions
{
    public static readonly ProviderId[] All =
    [
        ProviderId.Codex, ProviderId.Antigravity, ProviderId.DeepSeek, ProviderId.Claude,
        ProviderId.Gemini, ProviderId.OpenCode, ProviderId.CommandCode, ProviderId.TokenHarbor,
        ProviderId.CustomCredits, ProviderId.Muse, ProviderId.Cursor, ProviderId.Copilot, ProviderId.Doubao
    ];

    public static string ToIdString(this ProviderId id) => id switch
    {
        ProviderId.Codex => "codex",
        ProviderId.Antigravity => "antigravity",
        ProviderId.DeepSeek => "deepseek",
        ProviderId.Claude => "claude",
        ProviderId.Gemini => "gemini",
        ProviderId.OpenCode => "opencode",
        ProviderId.CommandCode => "command_code",
        ProviderId.TokenHarbor => "token_harbor",
        ProviderId.CustomCredits => "custom_credits",
        ProviderId.Muse => "muse",
        ProviderId.Cursor => "cursor",
        ProviderId.Copilot => "copilot",
        ProviderId.Doubao => "doubao",
        _ => "codex"
    };

    public static ProviderId? Parse(string? raw) => raw?.Trim().ToLowerInvariant() switch
    {
        "codex" => ProviderId.Codex,
        "antigravity" => ProviderId.Antigravity,
        "deepseek" => ProviderId.DeepSeek,
        "claude" => ProviderId.Claude,
        "gemini" => ProviderId.Gemini,
        "opencode" => ProviderId.OpenCode,
        "command_code" or "commandcode" => ProviderId.CommandCode,
        "token_harbor" or "tokenharbor" => ProviderId.TokenHarbor,
        "custom_credits" or "customcredits" => ProviderId.CustomCredits,
        "muse" => ProviderId.Muse,
        "cursor" => ProviderId.Cursor,
        "copilot" => ProviderId.Copilot,
        "doubao" => ProviderId.Doubao,
        _ => null
    };

    public static string DisplayName(this ProviderId id) => id switch
    {
        ProviderId.Codex => "Codex",
        ProviderId.Antigravity => "Antigravity",
        ProviderId.DeepSeek => "DeepSeek",
        ProviderId.Claude => "Claude Code",
        ProviderId.Gemini => "Gemini CLI",
        ProviderId.OpenCode => "OpenCode",
        ProviderId.CommandCode => "Command Code",
        ProviderId.TokenHarbor => "Token Harbor",
        ProviderId.CustomCredits => PulseLocalization.L("自定义积分网关"),
        ProviderId.Muse => "Muse",
        ProviderId.Cursor => "Cursor",
        ProviderId.Copilot => "GitHub Copilot",
        ProviderId.Doubao => PulseLocalization.L("豆包"),
        _ => id.ToString()
    };

    public static string Abbreviation(this ProviderId id) => id switch
    {
        ProviderId.Codex => "CX",
        ProviderId.Antigravity => "AG",
        ProviderId.DeepSeek => "DS",
        ProviderId.Claude => "CC",
        ProviderId.Gemini => "GM",
        ProviderId.OpenCode => "OC",
        ProviderId.CommandCode => "CM",
        ProviderId.TokenHarbor => "TH",
        ProviderId.CustomCredits => "GW",
        ProviderId.Muse => "MS",
        ProviderId.Cursor => "CR",
        ProviderId.Copilot => "CP",
        ProviderId.Doubao => "DB",
        _ => "?"
    };

    public static string IconSlug(this ProviderId id) => id switch
    {
        ProviderId.Codex => "codex",
        ProviderId.Antigravity => "antigravity",
        ProviderId.DeepSeek => "deepseek",
        ProviderId.Claude => "claude",
        ProviderId.Gemini => "gemini",
        ProviderId.OpenCode => "opencode",
        ProviderId.CommandCode => "commandcode",
        ProviderId.TokenHarbor => "tokenharbor",
        ProviderId.CustomCredits => "devin",
        ProviderId.Muse => "muse",
        ProviderId.Cursor => "cursor",
        ProviderId.Copilot => "copilot",
        ProviderId.Doubao => "zai",
        _ => "codex"
    };

    /// <summary>DeepSeek is metered usage/cost only (never shows quotas); Doubao is unsupported.</summary>
    public static bool ShowsQuota(this ProviderId id) => id != ProviderId.DeepSeek && id != ProviderId.Doubao;

    /// <summary>Whether the tool's logs say when a conversation was compacted. For others, 0 means "not recorded".</summary>
    public static bool RecordsCompaction(this ProviderId id) => id == ProviderId.Codex;

    /// <summary>Whether the tool's logs record turn counts. For others, 0 means "not recorded".</summary>
    public static bool RecordsTurns(this ProviderId id) =>
        id is ProviderId.Codex or ProviderId.Antigravity or ProviderId.DeepSeek;
}

public enum ModelCompany
{
    OpenAI,
    Google,
    Anthropic,
    DeepSeek,
    Xai,
    Meta,
    Zai,
    Other
}

public static class ModelCompanyExtensions
{
    public static string DisplayName(this ModelCompany c) => c switch
    {
        ModelCompany.OpenAI => "OpenAI",
        ModelCompany.Google => "Google",
        ModelCompany.Anthropic => "Anthropic",
        ModelCompany.DeepSeek => "DeepSeek",
        ModelCompany.Xai => "xAI",
        ModelCompany.Meta => "Meta",
        ModelCompany.Zai => "Z.ai",
        _ => PulseLocalization.L("其他")
    };

    public static ModelCompany Classify(string modelId, ProviderId? provider = null)
    {
        var m = modelId.Trim().ToLowerInvariant();
        if (m.Contains("claude") || m.Contains("sonnet") || m.Contains("opus") || m.Contains("haiku") || m.Contains("fable") || m.Contains("mythos"))
            return ModelCompany.Anthropic;
        if (m.Contains("gemini") || m.Contains("gemma") || m.Contains("helium") || m.Contains("argon") || m.Contains("hydrogen") || m.Contains("carbon") || m.Contains("neon"))
            return ModelCompany.Google;
        if (m.Contains("deepseek"))
            return ModelCompany.DeepSeek;
        if (m.Contains("gpt") || m.Contains("codex") || m.Contains("astra") || m.StartsWith("o1") || m.StartsWith("o3") || m.StartsWith("o4"))
            return ModelCompany.OpenAI;
        if (m.Contains("grok"))
            return ModelCompany.Xai;
        if (m.Contains("llama") || m.Contains("muse"))
            return ModelCompany.Meta;
        if (m.Contains("glm") || m.Contains("chatglm") || m.Contains("zhipu"))
            return ModelCompany.Zai;
        return provider switch
        {
            ProviderId.Codex => ModelCompany.OpenAI,
            ProviderId.Antigravity or ProviderId.Gemini => ModelCompany.Google,
            ProviderId.Claude => ModelCompany.Anthropic,
            ProviderId.DeepSeek => ModelCompany.DeepSeek,
            ProviderId.Muse => ModelCompany.Meta,
            _ => ModelCompany.Other
        };
    }
}

public enum ProviderHealthStatus
{
    Normal,
    Stale,
    Disconnected,
    PermissionDenied,
    Unsupported,
    Error
}

public static class ProviderHealthStatusExtensions
{
    public static string ToIdString(this ProviderHealthStatus s) => s switch
    {
        ProviderHealthStatus.Normal => "normal",
        ProviderHealthStatus.Stale => "stale",
        ProviderHealthStatus.Disconnected => "disconnected",
        ProviderHealthStatus.PermissionDenied => "permission_denied",
        ProviderHealthStatus.Unsupported => "unsupported",
        ProviderHealthStatus.Error => "error",
        _ => "disconnected"
    };

    public static ProviderHealthStatus Parse(string? s) => s?.ToLowerInvariant() switch
    {
        "normal" => ProviderHealthStatus.Normal,
        "stale" => ProviderHealthStatus.Stale,
        "disconnected" => ProviderHealthStatus.Disconnected,
        "permission_denied" => ProviderHealthStatus.PermissionDenied,
        "unsupported" => ProviderHealthStatus.Unsupported,
        "error" => ProviderHealthStatus.Error,
        _ => ProviderHealthStatus.Disconnected
    };

    public static string Label(this ProviderHealthStatus s) => s switch
    {
        ProviderHealthStatus.Normal => PulseLocalization.L("正常"),
        ProviderHealthStatus.Stale => PulseLocalization.L("已过期"),
        ProviderHealthStatus.Disconnected => PulseLocalization.L("未连接"),
        ProviderHealthStatus.PermissionDenied => PulseLocalization.L("权限不足"),
        ProviderHealthStatus.Unsupported => PulseLocalization.L("不支持"),
        ProviderHealthStatus.Error => PulseLocalization.L("异常"),
        _ => PulseLocalization.L("未连接")
    };
}

public enum MenuBarMetricId
{
    Session,
    Weekly,
    SparkSession,
    SparkWeekly,
    ClaudePool,
    ClaudePoolWeekly,
    ArgonWeekly,
    Sonnet,
    Fable,
    Credits,
    ExtraUsage,
    Resets,
    Balance,
    TodayTokens
}

public static class MenuBarMetricExtensions
{
    public static string ToIdString(this MenuBarMetricId id) => id switch
    {
        MenuBarMetricId.Session => "session",
        MenuBarMetricId.Weekly => "weekly",
        MenuBarMetricId.SparkSession => "sparkSession",
        MenuBarMetricId.SparkWeekly => "sparkWeekly",
        MenuBarMetricId.ClaudePool => "claudePool",
        MenuBarMetricId.ClaudePoolWeekly => "claudePoolWeekly",
        MenuBarMetricId.ArgonWeekly => "argonWeekly",
        MenuBarMetricId.Sonnet => "sonnet",
        MenuBarMetricId.Fable => "fable",
        MenuBarMetricId.Credits => "credits",
        MenuBarMetricId.ExtraUsage => "extraUsage",
        MenuBarMetricId.Resets => "resets",
        MenuBarMetricId.Balance => "balance",
        MenuBarMetricId.TodayTokens => "todayTokens",
        _ => "session"
    };

    public static MenuBarMetricId? Parse(string? raw) => raw switch
    {
        "session" => MenuBarMetricId.Session,
        "weekly" => MenuBarMetricId.Weekly,
        "sparkSession" => MenuBarMetricId.SparkSession,
        "sparkWeekly" => MenuBarMetricId.SparkWeekly,
        "claudePool" => MenuBarMetricId.ClaudePool,
        "claudePoolWeekly" => MenuBarMetricId.ClaudePoolWeekly,
        "argonWeekly" => MenuBarMetricId.ArgonWeekly,
        "sonnet" => MenuBarMetricId.Sonnet,
        "fable" => MenuBarMetricId.Fable,
        "credits" => MenuBarMetricId.Credits,
        "extraUsage" => MenuBarMetricId.ExtraUsage,
        "resets" => MenuBarMetricId.Resets,
        "balance" => MenuBarMetricId.Balance,
        "todayTokens" => MenuBarMetricId.TodayTokens,
        _ => null
    };

    public static string Label(this MenuBarMetricId id) => id switch
    {
        MenuBarMetricId.Session => "5 小时额度",
        MenuBarMetricId.Weekly => "周额度",
        MenuBarMetricId.SparkSession => "Spark 5 小时",
        MenuBarMetricId.SparkWeekly => "Spark 周额度",
        MenuBarMetricId.ClaudePool => "Claude / GPT 5 小时",
        MenuBarMetricId.ClaudePoolWeekly => "Claude / GPT 周",
        MenuBarMetricId.ArgonWeekly => "Argon 周额度",
        MenuBarMetricId.Sonnet => "Sonnet 周额度",
        MenuBarMetricId.Fable => "Fable 周额度",
        MenuBarMetricId.Credits => "积分余额",
        MenuBarMetricId.ExtraUsage => "超额消费",
        MenuBarMetricId.Resets => "重置卡数量",
        MenuBarMetricId.Balance => "账户余额",
        MenuBarMetricId.TodayTokens => "今日用量",
        _ => id.ToString()
    };

    public static string MicroTag(this MenuBarMetricId id) => id switch
    {
        MenuBarMetricId.Session => "S",
        MenuBarMetricId.Weekly => "W",
        MenuBarMetricId.SparkSession => "Sp",
        MenuBarMetricId.SparkWeekly => "SpW",
        MenuBarMetricId.ClaudePool => "Cl",
        MenuBarMetricId.ClaudePoolWeekly => "ClW",
        MenuBarMetricId.ArgonWeekly => "ArW",
        MenuBarMetricId.Sonnet => "So",
        MenuBarMetricId.Fable => "F",
        MenuBarMetricId.Credits => "C",
        MenuBarMetricId.ExtraUsage => "E",
        MenuBarMetricId.Resets => "R",
        MenuBarMetricId.Balance => "¥",
        MenuBarMetricId.TodayTokens => "Tok",
        _ => ""
    };

    public static MenuBarMetricId[] SelectableFor(ProviderId provider) => provider switch
    {
        ProviderId.Codex => [MenuBarMetricId.Session, MenuBarMetricId.Weekly, MenuBarMetricId.SparkSession, MenuBarMetricId.SparkWeekly, MenuBarMetricId.Credits, MenuBarMetricId.Resets, MenuBarMetricId.TodayTokens],
        ProviderId.Antigravity => [MenuBarMetricId.Session, MenuBarMetricId.Weekly, MenuBarMetricId.ClaudePool, MenuBarMetricId.ClaudePoolWeekly, MenuBarMetricId.ArgonWeekly, MenuBarMetricId.TodayTokens],
        ProviderId.DeepSeek => [MenuBarMetricId.TodayTokens],
        ProviderId.Claude => [MenuBarMetricId.Session, MenuBarMetricId.Weekly, MenuBarMetricId.Sonnet, MenuBarMetricId.Fable, MenuBarMetricId.ExtraUsage, MenuBarMetricId.Resets, MenuBarMetricId.TodayTokens],
        ProviderId.Gemini or ProviderId.Muse => [MenuBarMetricId.Session, MenuBarMetricId.Weekly, MenuBarMetricId.TodayTokens],
        ProviderId.OpenCode => [MenuBarMetricId.TodayTokens],
        ProviderId.CommandCode => [MenuBarMetricId.Session, MenuBarMetricId.Weekly, MenuBarMetricId.Credits, MenuBarMetricId.TodayTokens],
        ProviderId.TokenHarbor => [MenuBarMetricId.Weekly, MenuBarMetricId.Session, MenuBarMetricId.Credits],
        ProviderId.Cursor => [MenuBarMetricId.Session, MenuBarMetricId.Weekly, MenuBarMetricId.ExtraUsage],
        ProviderId.Copilot => [MenuBarMetricId.Session, MenuBarMetricId.Weekly],
        ProviderId.CustomCredits => [MenuBarMetricId.Credits, MenuBarMetricId.Balance],
        _ => []
    };
}

public enum TokenUnitStyle
{
    English,
    Chinese,
    Full
}

public static class TokenUnitStyleExtensions
{
    public static string ToIdString(this TokenUnitStyle s) => s switch
    {
        TokenUnitStyle.English => "english",
        TokenUnitStyle.Chinese => "chinese",
        TokenUnitStyle.Full => "full",
        _ => "english"
    };

    public static TokenUnitStyle Parse(string? s) => s switch
    {
        "chinese" => TokenUnitStyle.Chinese,
        "full" => TokenUnitStyle.Full,
        _ => TokenUnitStyle.English
    };

    public static string Label(this TokenUnitStyle s) => s switch
    {
        TokenUnitStyle.English => "英文 (K/M/B)",
        TokenUnitStyle.Chinese => "中文 (万/亿)",
        TokenUnitStyle.Full => "完整数字",
        _ => "英文 (K/M/B)"
    };
}

public enum AppAppearanceMode
{
    System,
    Light,
    Dark
}

public enum CurrencyCode
{
    USD,
    CNY,
    EUR,
    GBP,
    JPY,
    HKD,
    TWD,
    KRW,
    SGD
}

public static class CurrencyCodeExtensions
{
    public static readonly CurrencyCode[] All =
    [
        CurrencyCode.USD, CurrencyCode.CNY, CurrencyCode.EUR, CurrencyCode.GBP,
        CurrencyCode.JPY, CurrencyCode.HKD, CurrencyCode.TWD, CurrencyCode.KRW, CurrencyCode.SGD
    ];

    public static string Symbol(this CurrencyCode c) => c switch
    {
        CurrencyCode.USD => "$",
        CurrencyCode.CNY => "¥",
        CurrencyCode.EUR => "€",
        CurrencyCode.GBP => "£",
        CurrencyCode.JPY => "¥",
        CurrencyCode.HKD => "HK$",
        CurrencyCode.TWD => "NT$",
        CurrencyCode.KRW => "₩",
        CurrencyCode.SGD => "S$",
        _ => "$"
    };

    public static double DefaultRateFromUsd(this CurrencyCode c) => c switch
    {
        CurrencyCode.USD => 1.0,
        CurrencyCode.CNY => 7.2,
        CurrencyCode.EUR => 0.92,
        CurrencyCode.GBP => 0.79,
        CurrencyCode.JPY => 155.0,
        CurrencyCode.HKD => 7.8,
        CurrencyCode.TWD => 32.0,
        CurrencyCode.KRW => 1380.0,
        CurrencyCode.SGD => 1.34,
        _ => 1.0
    };

    public static CurrencyCode Parse(string? raw) =>
        Enum.TryParse<CurrencyCode>(raw?.Trim(), ignoreCase: true, out var c) ? c : CurrencyCode.USD;
}

public enum TimeRangePreset
{
    Today,
    Hours24,
    Days7,
    Days30,
    Days90,
    All,
    Custom
}

public sealed record ActiveResetSummary(
    int RemainingCount,
    IReadOnlyList<DateTimeOffset> ActiveExpirations,
    DateTimeOffset? NextExpiration);

public sealed record QuotaWindowSnapshot(
    ProviderId Provider,
    string AccountHash,
    string PoolId,
    string PoolName,
    string WindowId,
    string WindowLabel,
    int? WindowMinutes,
    double? RemainingPercent,
    double? UsedPercent,
    DateTimeOffset? ResetsAt,
    string? PlanName,
    double? CreditsRemaining,
    double? CreditsUsd,
    int? ResetsAvailableCount,
    DateTimeOffset? NextResetExpiry,
    string SourceKind,
    DateTimeOffset CapturedAt,
    DateTimeOffset? StartsAt = null,
    string? BillingKind = null,
    double? BillingUsed = null,
    double? BillingLimit = null,
    string? BillingCurrency = null,
    IReadOnlyList<DateTimeOffset>? ResetExpirations = null)
{
    public string Id => $"{Provider.ToIdString()}:{AccountHash}:{PoolId}:{WindowId}";

    public bool IsEmptyPool =>
        !(Provider == ProviderId.CustomCredits && BillingCurrency == "Credit")
        && RemainingPercent is null && UsedPercent is null && CreditsRemaining is null && CreditsUsd is null && BillingUsed is null;

    public double? EffectiveUsedPercent =>
        UsedPercent ?? (RemainingPercent.HasValue ? Math.Clamp(100.0 - RemainingPercent.Value, 0, 100) : null);

    public double? EffectiveRemainingPercent =>
        RemainingPercent ?? (UsedPercent.HasValue ? Math.Clamp(100.0 - UsedPercent.Value, 0, 100) : null);

    /// <summary>
    /// Exact Antigravity ordering required by spec: Gemini first, then Claude / GPT (3p), then Argon.
    /// Within each pool: session (5h) before weekly.
    /// </summary>
    public (int PoolRank, int WindowRank, string PoolId, string WindowId) PresentationOrder
    {
        get
        {
            var poolRank = Provider == ProviderId.Antigravity
                ? PoolId switch
                {
                    "gemini" => 0,
                    "3p" => 1,
                    "argon" => 2,
                    _ => 3
                }
                : PoolId switch
                {
                    "codex" or "claude" => 0,
                    "spark" or "sonnet" => 1,
                    "fable" => 2,
                    _ => 3
                };
            var windowRank = WindowId switch
            {
                "session" => 0,
                "weekly" => 1,
                _ => 2
            };
            return (poolRank, windowRank, PoolId, WindowId);
        }
    }

    public double? ExpectedUsedFraction(DateTimeOffset now)
    {
        if (ResetsAt is null || WindowMinutes is null || WindowMinutes <= 0) return null;
        var length = TimeSpan.FromMinutes(WindowMinutes.Value);
        var start = StartsAt ?? ResetsAt.Value - length;
        var totalSec = (ResetsAt.Value - start).TotalSeconds;
        if (totalSec <= 0) return null;
        return Math.Clamp((now - start).TotalSeconds / totalSec, 0.0, 1.0);
    }

    /// <summary>
    /// Linear burn-rate forecast strictly for <= 24h windows once >= 10% elapsed and 0 &lt; used &lt; 100.
    /// </summary>
    public DateTimeOffset? ProjectedExhaustion(DateTimeOffset? measuredAt = null)
    {
        if (Provider == ProviderId.CustomCredits) return null;
        var at = measuredAt ?? CapturedAt;
        if (ResetsAt is null || WindowMinutes is null || WindowMinutes <= 0) return null;
        var totalSec = WindowMinutes.Value * 60.0;
        if (totalSec > 86_400.0) return null;
        var start = StartsAt ?? ResetsAt.Value.AddSeconds(-totalSec);
        var elapsed = (at - start).TotalSeconds;
        if (elapsed < totalSec * 0.10) return null;
        var used = EffectiveUsedPercent;
        if (used is null || used.Value <= 0 || used.Value >= 100) return null;
        var remainingSec = ((100.0 - used.Value) * elapsed) / used.Value;
        var exhaustion = at.AddSeconds(remainingSec);
        return exhaustion < ResetsAt.Value ? exhaustion : null;
    }

    public bool IsAtRisk(DateTimeOffset now, DateTimeOffset? measuredAt = null) =>
        ResetsAt is not null && now < ResetsAt.Value && ProjectedExhaustion(measuredAt) is not null;

    /// <summary>Live expiry filtering matching macOS QuotaWindowSnapshot.activeResets(at:).</summary>
    public ActiveResetSummary ActiveResets(DateTimeOffset now)
    {
        if (ResetsAvailableCount is null) return new ActiveResetSummary(0, [], null);
        var baseCount = ResetsAvailableCount.Value;
        if (baseCount <= 0) return new ActiveResetSummary(0, [], null);

        var exps = ResetExpirations ?? [];
        if (exps.Count > baseCount)
            return new ActiveResetSummary(baseCount, [], null);

        if (exps.Count == 0)
        {
            if (NextResetExpiry.HasValue)
            {
                return NextResetExpiry.Value <= now
                    ? new ActiveResetSummary(Math.Max(0, baseCount - 1), [], null)
                    : new ActiveResetSummary(baseCount, [NextResetExpiry.Value], NextResetExpiry.Value);
            }
            return new ActiveResetSummary(baseCount, [], null);
        }

        var active = exps.Where(d => d > now).OrderBy(d => d).ToList();
        var expiredCount = exps.Count - active.Count;
        var remaining = Math.Max(0, baseCount - expiredCount);
        return new ActiveResetSummary(remaining, active, active.Count > 0 ? active[0] : null);
    }
}

public sealed record ProviderHealthRecord(
    ProviderId Provider,
    ProviderHealthStatus Status,
    string SourceLabel,
    DateTimeOffset? LastAttemptAt = null,
    DateTimeOffset? LastSuccessAt = null,
    int MissedRefreshes = 0,
    DateTimeOffset? RetryAfter = null,
    string? ErrorMessage = null,
    string? DiagnosticsJson = null);

/// <summary>The 5-hour and weekly windows of a tool's main quota, for places with room for one line per tool.</summary>
public sealed record QuotaSummary(QuotaWindowSnapshot? Session, QuotaWindowSnapshot? Weekly);

public sealed record ProviderQuotaState(
    ProviderId Provider,
    ProviderHealthRecord Health,
    IReadOnlyList<QuotaWindowSnapshot> Windows)
{
    public IReadOnlyList<QuotaWindowSnapshot> DisplayWindows =>
        !Provider.ShowsQuota()
            ? []
            : Windows.Where(w => !w.IsEmptyPool).OrderBy(w => w.PresentationOrder).ToList();

    /// <summary>
    /// The main quota in one line, or null when neither percentage is known. The limit of a single model,
    /// such as Sonnet or Spark, never stands in for the tool's own.
    /// </summary>
    public QuotaSummary? SummaryWindows(string antigravityPool)
    {
        var known = DisplayWindows.Where(w => w.EffectiveRemainingPercent.HasValue).ToList();
        var pool = Provider switch
        {
            ProviderId.Codex => "codex",
            ProviderId.Claude => "claude",
            ProviderId.Antigravity => antigravityPool,
            _ => known.FirstOrDefault()?.PoolId
        };
        // A credit gateway calls its daily budget "session".
        var session = Provider == ProviderId.CustomCredits ? null : known.FirstOrDefault(w => w.PoolId == pool && w.WindowId == "session");
        var weekly = known.FirstOrDefault(w => w.PoolId == pool && w.WindowId == "weekly");
        return session is null && weekly is null ? null : new QuotaSummary(session, weekly);
    }

    /// <summary>Account-level single-balance Codex reset card accessor (never summed across pools/windows).</summary>
    public QuotaWindowSnapshot? ResetCardWindow =>
        DisplayWindows.FirstOrDefault(w =>
            (Provider != ProviderId.Codex || w.PoolId == "codex") && w.ResetsAvailableCount.HasValue);

    public bool RequiresConfirmation(DateTimeOffset now)
    {
        if (Health.Status is ProviderHealthStatus.Stale or ProviderHealthStatus.Error) return true;
        return DisplayWindows.Any(w => w.ResetsAt.HasValue && w.CapturedAt < w.ResetsAt.Value && w.ResetsAt.Value <= now);
    }

    public bool HasRefreshIssue =>
        Health.Status is ProviderHealthStatus.Error or ProviderHealthStatus.PermissionDenied or ProviderHealthStatus.Disconnected;
}

public sealed record UsageEvent(
    string EventId,
    ProviderId Provider,
    string AccountHash,
    string SourceKind,
    string SessionId,
    string? TurnId,
    string? ProjectPath,
    string ModelId,
    DateTimeOffset Timestamp,
    string LocalDay,
    int LocalHour,
    long InputTokens,
    long CachedInputTokens,
    long CacheWriteTokens,
    long OutputTokens,
    long ReasoningOutputTokens,
    long TotalTokens,
    bool ReasoningIncludedInOutput = true,
    double? ActualCostUsd = null,
    bool IsApiBilled = false,
    long CacheWrite1hTokens = 0,
    string? ReasoningEffort = null,
    string? ServiceTier = null,
    int CompactionCount = 0,
    int TurnCount = 0,
    long? TtftMs = null,
    long? GenerationMs = null)
{
    /// <summary>Everything the model produced. Tools differ on whether OutputTokens already includes reasoning.</summary>
    public long GeneratedTokens => ReasoningIncludedInOutput ? OutputTokens : OutputTokens + ReasoningOutputTokens;
}

public sealed record FileCursor(
    string FilePath,
    ProviderId Provider,
    long Dev,
    long Ino,
    long ByteOffset,
    long FileSize,
    long MtimeNs,
    bool HasTur,
    long LastTotalIn,
    long LastTotalCached,
    long LastTotalOut,
    long LastTotalReasoning,
    long LastTotalAll,
    string? LastModel,
    string? LastCwd,
    string? LastAccountHash,
    DateTimeOffset UpdatedAt,
    string? ResumeState = null);

public sealed record PricingRule(
    [property: JsonPropertyName("model")] string Model,
    [property: JsonPropertyName("aliases")] IReadOnlyList<string>? Aliases,
    [property: JsonPropertyName("inputPerMTok")] double InputPerMTok,
    [property: JsonPropertyName("outputPerMTok")] double OutputPerMTok,
    [property: JsonPropertyName("cacheReadPerMTok")] double CacheReadPerMTok,
    [property: JsonPropertyName("cacheWritePerMTok")] double CacheWritePerMTok = 0,
    [property: JsonPropertyName("cacheWrite5mPerMTok")] double? CacheWrite5mPerMTok = null,
    [property: JsonPropertyName("cacheWrite1hPerMTok")] double? CacheWrite1hPerMTok = null,
    [property: JsonPropertyName("longContextThresholdInputTokens")] long? LongContextThresholdInputTokens = null,
    [property: JsonPropertyName("longContextInputMultiplier")] double? LongContextInputMultiplier = null,
    [property: JsonPropertyName("longContextOutputMultiplier")] double? LongContextOutputMultiplier = null,
    [property: JsonPropertyName("deepSeekPeakOffPeak")] bool? DeepSeekPeakOffPeak = null,
    [property: JsonPropertyName("effectiveDate")] string EffectiveDate = "2026-01-01",
    [property: JsonPropertyName("endDate")] string? EndDate = null,
    [property: JsonPropertyName("source")] string Source = "");

public sealed record CustomPricingRecord(
    string Id,
    ProviderId? Provider,
    string ModelPattern,
    double InputPerMTok,
    double OutputPerMTok,
    double CacheReadPerMTok,
    double CacheWritePerMTok,
    string EffectiveDate,
    string SourceNote,
    DateTimeOffset UpdatedAt);

public sealed record ProjectGroup(
    string Id,
    string DisplayName,
    IReadOnlyList<string> Paths,
    DateTimeOffset CreatedAt);

public sealed record SubscriptionConfig(
    ProviderId Provider,
    string PlanName,
    double MonthlyAmount,
    CurrencyCode Currency,
    int BillingDay,
    bool Enabled);

public enum AlertKind
{
    Low20,
    Low5,
    Recovery,
    BurnRate,
    UnusualUsage
}

public static class AlertKindExtensions
{
    public static string ToIdString(this AlertKind k) => k switch
    {
        AlertKind.Low20 => "low20",
        AlertKind.Low5 => "low5",
        AlertKind.Recovery => "recovery",
        AlertKind.BurnRate => "burn_rate",
        AlertKind.UnusualUsage => "unusual_usage",
        _ => "low20"
    };

    public static AlertKind? Parse(string? raw) => (raw ?? "").Trim().ToLowerInvariant() switch
    {
        "low20" => AlertKind.Low20,
        "low5" => AlertKind.Low5,
        "recovery" => AlertKind.Recovery,
        "burn_rate" => AlertKind.BurnRate,
        "unusual_usage" => AlertKind.UnusualUsage,
        _ => null
    };

    public static string Title(this AlertKind k) => k switch
    {
        AlertKind.Low20 => PulseLocalization.L("额度偏低"),
        AlertKind.Low5 => PulseLocalization.L("额度告急"),
        AlertKind.Recovery => PulseLocalization.L("额度恢复"),
        AlertKind.BurnRate => PulseLocalization.L("预计提前用尽"),
        AlertKind.UnusualUsage => PulseLocalization.L("用量异常"),
        _ => PulseLocalization.L("额度偏低")
    };
}

public sealed record SentAlert(
    string Id,
    ProviderId Provider,
    AlertKind Kind,
    DateTimeOffset Date);

public enum ExhaustionLead
{
    Early,
    Late
}

public static class ExhaustionLeadExtensions
{
    public static string Title(this ExhaustionLead l) => l switch
    {
        ExhaustionLead.Late => PulseLocalization.L("临近用尽时"),
        _ => PulseLocalization.L("一旦预计会提前用尽")
    };
}

public enum UnusualUsageLevel
{
    High,
    Highest
}

public static class UnusualUsageLevelExtensions
{
    public static string Title(this UnusualUsageLevel l) => l switch
    {
        UnusualUsageLevel.Highest => PulseLocalization.L("超过近 28 天的最高值"),
        _ => PulseLocalization.L("高于平时 95% 的时段")
    };
}

public sealed record AlertsConfig(
    bool Enabled = false,
    bool Low20Enabled = false,
    bool Low5Enabled = false,
    bool ResetRecoveryEnabled = false,
    bool PredictiveBurnRateEnabled = false,
    bool RecoveryOnlyAfterLow = false,
    ExhaustionLead ExhaustionLead = ExhaustionLead.Early,
    bool UnusualUsageEnabled = false,
    UnusualUsageLevel UnusualUsageLevel = UnusualUsageLevel.High)
{
    public static readonly AlertsConfig DefaultOff = new(
        Enabled: false,
        Low20Enabled: false,
        Low5Enabled: false,
        ResetRecoveryEnabled: false,
        PredictiveBurnRateEnabled: false,
        RecoveryOnlyAfterLow: true,
        ExhaustionLead: ExhaustionLead.Late,
        UnusualUsageEnabled: false,
        UnusualUsageLevel: UnusualUsageLevel.High);
}

public enum TrayIconStyle
{
    Logo,
    Letters,
    None
}

public enum TrayTodayStatsMode
{
    TokensAndCost,
    Tokens,
    Cost
}

public enum TraySymbolStyle
{
    Bars,
    Wave,
    Gauge,
    Ring
}

/// <summary>Single place converting an estimated cost into text (uses "≥" when some usage is unpriced).</summary>
public static class EstimateText
{
    public static string Unpriced => PulseLocalization.L("未定价");

    public static string Label(
        double usd,
        long unpricedTokens,
        long totalTokens,
        CurrencyCode currency = CurrencyCode.USD,
        IReadOnlyDictionary<CurrencyCode, double>? rates = null)
    {
        if (totalTokens <= 0) return "—";
        if (unpricedTokens > 0 && unpricedTokens >= totalTokens) return Unpriced;
        return (unpricedTokens > 0 ? "≥" : "") + PulseDateHelpers.FormatCurrency(usd, currency, rates);
    }
}

/// <summary>Token & cost accumulation for one model inside a bucket, session, or period profile.</summary>
public struct ModelUse
{
    public long Tokens { get; set; }
    public double Usd { get; set; }
    public long UnpricedTokens { get; set; }

    public ModelUse(long tokens, double usd = 0, long unpricedTokens = 0)
    {
        Tokens = tokens;
        Usd = usd;
        UnpricedTokens = unpricedTokens;
    }

    public readonly string CostLabel(CurrencyCode currency = CurrencyCode.USD, IReadOnlyDictionary<CurrencyCode, double>? rates = null) =>
        EstimateText.Label(Usd, UnpricedTokens, Tokens, currency, rates);
}

public sealed record AlertNotificationPayload(
    string Id,
    ProviderId Provider,
    string AccountHash,
    string PoolId,
    string WindowId,
    string Kind,
    string Title,
    string Body);

public sealed record ResetBaselineRecord(
    string BaselineKey,
    ProviderId Provider,
    string AccountHash,
    string PoolId,
    string WindowId,
    double? LastUsedPercent,
    double? LastResetEpoch,
    double? LastAlertEpoch);

public sealed record CostBreakdown(
    long TotalTokens,
    long FreshInputTokens,
    long CachedInputTokens,
    long CacheWriteTokens,
    long OutputTokens,
    long ReasoningTokens,
    long PricedTokens,
    long UnpricedTokens,
    double EstimatedApiEquivalentUsd,
    double CacheSavingsUsd,
    double ActualApiBillUsd,
    double FixedSubscriptionMonthlyUsd,
    IReadOnlyList<string> UnpricedModels)
{
    public static readonly CostBreakdown Empty = new(0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, []);
    public bool HasUnpricedUsage => UnpricedTokens > 0;
    public double CoverageRatio => TotalTokens > 0 ? (double)PricedTokens / TotalTokens : 1.0;
    public double CacheHitRate
    {
        get
        {
            var denom = FreshInputTokens + CachedInputTokens + CacheWriteTokens;
            return denom > 0 ? (double)CachedInputTokens / denom : 0;
        }
    }

    public string FormatEstimateLabel(CurrencyCode currency, IReadOnlyDictionary<CurrencyCode, double>? rates = null)
    {
        if (TotalTokens <= 0) return "—";
        if (PricedTokens <= 0) return PulseLocalization.L("未定价");
        var formatted = PulseDateHelpers.FormatCurrency(EstimatedApiEquivalentUsd, currency, rates);
        return HasUnpricedUsage ? $"≥ {formatted}" : formatted;
    }
}

public sealed record ProviderTodaySummary(
    long TotalTokens,
    double EstimatedUsd,
    long CachedInputTokens,
    long InputTokens,
    string? TopModel,
    int EventCount,
    int UnpricedEvents)
{
    public double CacheHitRate => InputTokens > 0 ? (double)CachedInputTokens / InputTokens : 0;
}

public sealed record TodayMenuSummary(
    long TotalTokens,
    double EstimatedApiEquivalentUsd,
    bool HasUnpricedUsage,
    IReadOnlyList<string> UnpricedModels,
    int EventCount,
    IReadOnlyDictionary<ProviderId, ProviderTodaySummary> ByProvider,
    double CacheSavingsUsd,
    IReadOnlyList<long>? Hourly = null,
    IReadOnlyList<TopModelRank>? TopModels = null)
{
    public IReadOnlyList<long> ResolvedHourly => Hourly ?? [];
    public IReadOnlyList<TopModelRank> ResolvedTopModels => TopModels ?? [];
    public static readonly TodayMenuSummary Empty = new(0, 0, false, [], 0, new Dictionary<ProviderId, ProviderTodaySummary>(), 0, [], []);
}

public sealed record TimeBucketSummary(
    string Id,
    string Label,
    DateTimeOffset StartDate,
    long TotalTokens,
    long FreshInputTokens,
    long CachedInputTokens,
    long CacheWriteTokens,
    long OutputTokens,
    long ReasoningTokens,
    double EstimatedUsd,
    int EventCount,
    bool HasUnpriced);

public sealed record ModelSummary(
    ProviderId Provider,
    string ModelId,
    long TotalTokens,
    long FreshInputTokens,
    long CachedInputTokens,
    long CacheWriteTokens,
    long OutputTokens,
    long ReasoningTokens,
    double EstimatedUsd,
    double CacheSavingsUsd,
    int EventCount,
    bool IsPriced,
    string? PricingSource,
    double? InputRatePerMTok,
    double? OutputRatePerMTok,
    double? CacheReadRatePerMTok,
    long? UnpricedTokens = null)
{
    public long ResolvedUnpricedTokens => UnpricedTokens ?? (IsPriced ? 0 : TotalTokens);
    public string CostLabel(CurrencyCode currency = CurrencyCode.USD, IReadOnlyDictionary<CurrencyCode, double>? rates = null) =>
        EstimateText.Label(EstimatedUsd, ResolvedUnpricedTokens, TotalTokens, currency, rates);
    public double CacheHitRate
    {
        get
        {
            var denom = FreshInputTokens + CachedInputTokens + CacheWriteTokens;
            return denom > 0 ? (double)CachedInputTokens / denom : 0;
        }
    }
    public ModelCompany Company => ModelCompanyExtensions.Classify(ModelId, Provider);
}

public sealed record QuotaPace(
    QuotaWindowSnapshot Window,
    int Samples,
    double SpanSeconds,
    double Change)
{
    public double PointsPerHour => SpanSeconds > 0 ? Change * 3600.0 / SpanSeconds : 0;

    public bool IsFresh(DateTimeOffset now)
    {
        var age = (now - Window.CapturedAt).TotalSeconds;
        return age >= 0 && age <= 900 && Window.ResetsAt.HasValue && Window.ResetsAt.Value > now;
    }

    public DateTimeOffset? Exhaustion(DateTimeOffset now)
    {
        if (!IsFresh(now)) return null;
        var rem = Window.EffectiveRemainingPercent;
        var pph = PointsPerHour;
        if (!rem.HasValue || rem.Value <= 0 || !double.IsFinite(pph) || pph <= 0) return null;
        var end = Window.CapturedAt.AddSeconds(rem.Value * 3600.0 / pph);
        return end > now && Window.ResetsAt.HasValue && end < Window.ResetsAt.Value ? end : null;
    }
}

public sealed record ProjectChoice(string Id, string DisplayName)
{
    public string MenuLabel => Id.StartsWith("path:", StringComparison.Ordinal) ? Id[5..] : DisplayName;
}

public sealed record ProjectSummary(
    string Id,
    string DisplayName,
    bool IsUnclassified,
    bool IsGrouped,
    IReadOnlyList<string> Paths,
    long TotalTokens,
    long FreshInputTokens,
    long CachedInputTokens,
    long CacheWriteTokens,
    long OutputTokens,
    long ReasoningTokens,
    double EstimatedUsd,
    int EventCount,
    int SessionCount,
    int ActiveDays,
    int TurnCount,
    int CompactionCount,
    int UnpricedEvents = 0)
{
    public ProjectChoice Choice => new(Id, DisplayName);

    /// <summary>False for usage without a project, including the folder a tool uses when none is chosen.</summary>
    public bool IsChosenProject => !IsUnclassified && (IsGrouped || !Paths.All(ProjectFolder.IsDefault));

    /// <summary>A short name that tells the project apart. The name of a project group is the user's own.</summary>
    public string Headline => !IsGrouped && Paths.Count > 0 ? ProjectFolder.Name(Paths[0]) : DisplayName;

    public string CostLabel(CurrencyCode currency, IReadOnlyDictionary<CurrencyCode, double>? fxRates)
    {
        if (EventCount > 0 && UnpricedEvents >= EventCount) return PulseLocalization.L("未定价");
        return (UnpricedEvents > 0 ? "≥ " : "") + PulseDateHelpers.FormatCurrency(EstimatedUsd, currency, fxRates);
    }
    public double CacheHitRate
    {
        get
        {
            var denom = FreshInputTokens + CachedInputTokens + CacheWriteTokens;
            return denom > 0 ? (double)CachedInputTokens / denom : 0;
        }
    }
}

public sealed record SessionModelShare(string ModelId, long Tokens, double Share, double Usd = 0, long UnpricedTokens = 0)
{
    public ModelUse Use => new(Tokens, Usd, UnpricedTokens);
    public string CostLabel(CurrencyCode currency = CurrencyCode.USD, IReadOnlyDictionary<CurrencyCode, double>? rates = null) =>
        EstimateText.Label(Usd, UnpricedTokens, Tokens, currency, rates);
}

public sealed record SessionSummary(
    ProviderId Provider,
    string SessionId,
    string ProjectKey,
    string ProjectDisplayName,
    string? ProjectPath,
    string PrimaryModel,
    DateTimeOffset FirstActive,
    DateTimeOffset LastActive,
    long TotalTokens,
    long FreshInputTokens,
    long CachedInputTokens,
    long CacheWriteTokens,
    long OutputTokens,
    long ReasoningTokens,
    double EstimatedUsd,
    double CacheSavingsUsd,
    long UnpricedTokens,
    int EventCount,
    int TurnCount,
    int CompactionCount,
    double? AvgTtftMs,
    double? AvgTokensPerSec,
    IReadOnlyList<SessionModelShare> ModelsUsed)
{
    public string Id => $"{Provider.ToIdString()}:{SessionId}";

    /// <summary>The project the session belongs to, or its tool when it has none.</summary>
    public string Headline =>
        ProjectKey.StartsWith("group:", StringComparison.Ordinal) ? ProjectDisplayName
        : string.IsNullOrWhiteSpace(ProjectPath) || ProjectFolder.IsDefault(ProjectPath) ? Provider.DisplayName()
        : ProjectFolder.Name(ProjectPath);

    public double CacheHitRate
    {
        get
        {
            var denom = FreshInputTokens + CachedInputTokens + CacheWriteTokens;
            return denom > 0 ? (double)CachedInputTokens / denom : 0;
        }
    }
    public ModelCompany Company => ModelCompanyExtensions.Classify(PrimaryModel, Provider);
}

public sealed record ProviderShareSummary(
    ProviderId Provider,
    long TotalTokens,
    double EstimatedUsd,
    int EventCount,
    int ModelCount,
    double Share,
    bool HasUnpriced);

public sealed record CompanyShareSummary(
    ModelCompany Company,
    long TotalTokens,
    long CachedInputTokens,
    long InputTokens,
    double EstimatedUsd,
    int EventCount,
    int ModelCount,
    double Share,
    bool HasUnpriced)
{
    public double CacheHitRate => InputTokens > 0 ? (double)CachedInputTokens / InputTokens : 0;
}

public sealed record DailyHeatmapCell(
    string Day,
    DateTimeOffset Date,
    long TotalTokens,
    double EstimatedUsd,
    int EventCount,
    IReadOnlyDictionary<ProviderId, long> ProviderTotals,
    int Level);

public sealed record TopModelRank(string ModelId, long TotalTokens, double Share);

public sealed record LifetimeOverviewStats(
    long Tokens7d,
    long Tokens30d,
    long AllTimeTokens,
    long AvgDailyTokens,
    int TotalEvents,
    int TotalSessions,
    string? FirstUsedDay,
    int ActiveDays,
    IReadOnlyList<TopModelRank> TopModels,
    IReadOnlyList<string>? ModelRanking = null)
{
    public IReadOnlyList<string> ResolvedModelRanking => ModelRanking ?? [];
    public static readonly LifetimeOverviewStats Empty = new(0, 0, 0, 0, 0, 0, null, 0, [], []);
}

public sealed record SubscriptionRoiSummary(
    ProviderId Provider,
    string PlanName,
    double MonthlyFeeUsd,
    CurrencyCode OriginalCurrency,
    double OriginalMonthlyAmount,
    int BillingDay,
    DateTimeOffset CycleStart,
    DateTimeOffset CycleEnd,
    int DaysRemaining,
    double CycleProgress,
    double CycleApiEquivalentUsd)
{
    public double RoiMultiplier => MonthlyFeeUsd > 0 ? CycleApiEquivalentUsd / MonthlyFeeUsd : 0;
    public double SavedUsd => CycleApiEquivalentUsd - MonthlyFeeUsd;
}

public sealed record SessionPerfSummary(
    int TimedEventCount,
    double? AvgTtftMs,
    double? MedianTtftMs,
    double? AvgTokensPerSec,
    double? MedianTokensPerSec)
{
    public static readonly SessionPerfSummary Empty = new(0, null, null, null, null);
}

public sealed record ModelEffortSummary(
    ProviderId Provider,
    string ModelId,
    string Effort,
    int SessionCount,
    int ProjectCount,
    long TotalTokens,
    long AvgPerSession,
    long P50Tokens,
    long P90Tokens,
    long MaxTokens,
    long FreshInputTokens,
    long CachedInputTokens,
    long OutputTokens,
    long ReasoningTokens,
    double EstimatedUsd,
    double CostPerSessionUsd,
    long UnpricedTokens = 0)
{
    public string CostPerSessionLabel(CurrencyCode currency = CurrencyCode.USD, IReadOnlyDictionary<CurrencyCode, double>? rates = null) =>
        EstimateText.Label(CostPerSessionUsd, UnpricedTokens, TotalTokens, currency, rates);
}

public enum CompactionRiskLevel
{
    Frequent,
    LongRunning,
    WellSplit,
    Healthy
}

public sealed record ProjectHabitSummary(
    string ProjectId,
    string DisplayName,
    int SessionCount,
    int TotalTurns,
    int CompactionCount,
    double AvgTurnsPerSession,
    double CompactionRate,
    long TotalTokens,
    CompactionRiskLevel RiskLevel,
    string Recommendation,
    int CompactionSessions = 0,
    int TurnSessions = 0);

public sealed record CircadianBucket(string Label, string RangeLabel, long Tokens, double Share);

public sealed record StackedBucketSeries(string BucketId, string Label, IReadOnlyDictionary<string, long> ByModel);

public sealed record AnalyticsReport(
    DateTimeOffset StartDate,
    DateTimeOffset EndDate,
    bool IsHourly,
    CostBreakdown Cost,
    int EventCount,
    int ActiveDays,
    int CurrentStreak,
    int LongestStreak,
    IReadOnlyList<TimeBucketSummary> Buckets,
    IReadOnlyList<StackedBucketSeries> StackedByModel,
    IReadOnlyList<string> StackedModelKeys,
    IReadOnlyList<ModelSummary> Models,
    IReadOnlyList<ProviderShareSummary> ProviderShares,
    IReadOnlyList<CompanyShareSummary> CompanyShares,
    IReadOnlyList<ProjectSummary> Projects,
    IReadOnlyList<SessionSummary> Sessions,
    IReadOnlyList<long> Hourly24,
    IReadOnlyList<long> Weekday7,
    IReadOnlyList<CircadianBucket> CircadianPeriods,
    IReadOnlyList<SubscriptionRoiSummary> SubscriptionRois,
    SessionPerfSummary SessionPerf,
    IReadOnlyList<ModelEffortSummary> EffortSummaries,
    IReadOnlyList<ProjectHabitSummary> ProjectHabits,
    IReadOnlyList<ProjectChoice>? ProjectOptions = null,
    IReadOnlyList<DailyHeatmapCell>? FilteredDays = null,
    IReadOnlyDictionary<DateTimeOffset, Pulse.Core.Aggregation.TrendSample>? TrendSamples = null)
{
    public IReadOnlyList<ProjectChoice> ResolvedProjectOptions => ProjectOptions ?? [];
    public IReadOnlyList<DailyHeatmapCell> ResolvedFilteredDays => FilteredDays ?? [];
    public IReadOnlyDictionary<DateTimeOffset, Pulse.Core.Aggregation.TrendSample> ResolvedTrendSamples =>
        TrendSamples ?? new Dictionary<DateTimeOffset, Pulse.Core.Aggregation.TrendSample>();
    public static readonly AnalyticsReport Empty = new(
        DateTimeOffset.MinValue, DateTimeOffset.MinValue, false, CostBreakdown.Empty,
        0, 0, 0, 0, [], [], [], [], [], [], [], [],
        new long[24], new long[7], [], [], SessionPerfSummary.Empty, [], []);
}

public sealed record UsageSelection(
    ProviderId? Provider = null,
    string? BucketId = null,
    string? ProjectId = null,
    string? Query = null,
    IReadOnlySet<string>? SessionIds = null,
    ModelCompany? Company = null,
    string? ModelId = null)
{
    public bool IsFiltered =>
        Provider.HasValue || !string.IsNullOrEmpty(BucketId) || !string.IsNullOrEmpty(ProjectId)
        || !string.IsNullOrWhiteSpace(Query) || (SessionIds is { Count: > 0 })
        || Company.HasValue || !string.IsNullOrEmpty(ModelId);
}

public sealed record ProviderSyncResult(
    ProviderId Provider,
    int FilesDiscovered,
    int FilesParsed,
    int EventsIngested,
    IReadOnlyList<QuotaWindowSnapshot> LocalQuotas,
    string? ErrorMessage = null);

public sealed record ProviderFetchResult(
    ProviderId Provider,
    ProviderHealthStatus Status,
    string SourceLabel,
    IReadOnlyList<QuotaWindowSnapshot> Windows,
    TimeSpan? RetryAfter = null,
    string? ErrorMessage = null,
    string? DiagnosticsJson = null,
    Pulse.Core.Providers.CodexAccountReport? CodexAccounts = null,
    string? UsageIssue = null,
    bool PacesItself = false);

public sealed record ProviderServiceStatus(
    string Id,
    string Name,
    string Status, // operational | degraded | outage | maintenance | unknown
    string Detail,
    string PageUrl,
    DateTimeOffset CheckedAt);

public sealed record NetworkDisclosure(
    string Provider,
    string Endpoint,
    string Purpose,
    string Nature);

public static class NetworkDisclosures
{
    public static readonly NetworkDisclosure[] All =
    [
        new("Codex (OpenAI)", "https://chatgpt.com/backend-api/wham/usage", "只读查询 5 小时 / 周额度与积分余额", "需用户开启联网查询"),
        new("Codex (OpenAI)", "https://chatgpt.com/backend-api/wham/rate-limit-reset-credits", "只读查询可用重置卡张数与到期时间（不兑换）", "按需 / 缓存 1 小时"),
        new("Antigravity", "https://daily-cloudcode-pa.googleapis.com/v1internal:retrieveUserQuotaSummary", "只读查询 Gemini / Claude-GPT 独立额度池", "官方 CLI 不可用时的兼容路径"),
        new("Claude Code", "https://api.anthropic.com/api/oauth/usage", "只读查询 Claude 5h/7d/Sonnet/Fable 额度", "15 分钟最小间隔"),
        new("Command Code", "https://api.commandcode.ai/alpha/whoami & /billing/credits", "可选查询限额与积分", "仅用户填写 API Key 后"),
        new("Token Harbor", "https://tokenharbor.ai/api/cli/free-tier", "可选查询免费/订阅周期用量", "仅用户填写 API Key 后"),
        new("OpenRouter", "https://openrouter.ai/api/v1/models", "同步模型公开 API 单价", "24 小时缓存"),
        new("ExchangeRate API", "https://open.er-api.com/v6/latest/USD", "同步多货币参考汇率", "24 小时缓存"),
        new("服务状态页", "status.openai.com / status.claude.com / status.deepseek.com / status.cloud.google.com", "检测上游服务可用性", "5 分钟缓存"),
        new("Pulse 更新源", "GitHub Releases / 自定义 HTTPS Velopack 源", "检查并下载经数字签名校验的 Windows 更新", "独立于 macOS Sparkle")
    ];
}

public static class PulseDateHelpers
{
    public static DateTimeOffset LocalMidnight(DateTime localDate, TimeZoneInfo tz)
    {
        var d = DateTime.SpecifyKind(localDate.Date, DateTimeKind.Unspecified);
        return new DateTimeOffset(d, tz.GetUtcOffset(d));
    }

    public static (DateTimeOffset Start, DateTimeOffset End, bool IsHourly) DateRange(
        TimeRangePreset preset,
        DateTimeOffset? now = null,
        DateTimeOffset? customStart = null,
        DateTimeOffset? customEnd = null,
        TimeZoneInfo? tz = null,
        bool exclusiveEnd = false)
    {
        var zone = tz ?? TimeZoneInfo.Local;
        var current = TimeZoneInfo.ConvertTime(now ?? DateTimeOffset.Now, zone);
        var todayStart = LocalMidnight(current.Date, zone);
        var todayEnd = LocalMidnight(current.Date.AddDays(1), zone);

        return preset switch
        {
            TimeRangePreset.Today => (todayStart, todayEnd, true),
            TimeRangePreset.Hours24 => (current.AddHours(-24), current, true),
            TimeRangePreset.Days7 => (LocalMidnight(current.Date.AddDays(-6), zone), todayEnd, false),
            TimeRangePreset.Days30 => (LocalMidnight(current.Date.AddDays(-29), zone), todayEnd, false),
            TimeRangePreset.Days90 => (LocalMidnight(current.Date.AddDays(-89), zone), todayEnd, false),
            TimeRangePreset.All => (LocalMidnight(new DateTime(2020, 1, 1), zone), todayEnd, false),
            TimeRangePreset.Custom => ComputeCustom(customStart, customEnd, todayStart, todayEnd, zone, exclusiveEnd),
            _ => (LocalMidnight(current.Date.AddDays(-29), zone), todayEnd, false)
        };
    }

    private static (DateTimeOffset Start, DateTimeOffset End, bool IsHourly) ComputeCustom(
        DateTimeOffset? s, DateTimeOffset? e, DateTimeOffset fallbackStart, DateTimeOffset fallbackEnd, TimeZoneInfo zone, bool exclusiveEnd)
    {
        if (exclusiveEnd && s.HasValue && e.HasValue)
        {
            var endEx = e.Value > s.Value ? e.Value : s.Value;
            return (s.Value, endEx, (endEx - s.Value).TotalHours <= 48.0);
        }
        var start = s.HasValue ? LocalMidnight(TimeZoneInfo.ConvertTime(s.Value, zone).Date, zone) : LocalMidnight(fallbackStart.Date.AddDays(-29), zone);
        var end = e.HasValue ? LocalMidnight(TimeZoneInfo.ConvertTime(e.Value, zone).Date.AddDays(1), zone) : fallbackEnd;
        if (end <= start) end = LocalMidnight(start.Date.AddDays(1), zone);
        var days = (end - start).TotalDays;
        return (start, end, days <= 2.1);
    }

    public static string ToLocalDay(DateTimeOffset ts, TimeZoneInfo? tz = null) =>
        TimeZoneInfo.ConvertTime(ts, tz ?? TimeZoneInfo.Local).ToString("yyyy-MM-dd", CultureInfo.InvariantCulture);

    public static int ToLocalHour(DateTimeOffset ts, TimeZoneInfo? tz = null) =>
        TimeZoneInfo.ConvertTime(ts, tz ?? TimeZoneInfo.Local).Hour;

    public static DateTimeOffset? ParseIso8601(string? raw)
    {
        if (string.IsNullOrWhiteSpace(raw)) return null;
        return DateTimeOffset.TryParse(raw, CultureInfo.InvariantCulture, DateTimeStyles.AssumeUniversal | DateTimeStyles.AdjustToUniversal, out var dt)
            ? dt
            : null;
    }

    public static string FormatCompactTokens(long value, TokenUnitStyle style = TokenUnitStyle.English)
    {
        var abs = Math.Abs((double)value);
        var sign = value < 0 ? "-" : "";
        if (style == TokenUnitStyle.Full)
            return $"{value:N0}";
        if (style == TokenUnitStyle.Chinese)
        {
            if (abs >= 100_000_000) return $"{sign}{abs / 100_000_000:F2}亿";
            if (abs >= 10_000) return abs >= 1_000_000 ? $"{sign}{abs / 10_000:F0}万" : $"{sign}{abs / 10_000:F1}万";
            return $"{value}";
        }
        if (abs >= 1_000_000_000) return $"{sign}{abs / 1_000_000_000:F2}B";
        if (abs >= 1_000_000) return abs >= 10_000_000 ? $"{sign}{abs / 1_000_000:F1}M" : $"{sign}{abs / 1_000_000:F2}M";
        if (abs >= 1_000) return $"{sign}{abs / 1_000:F1}K";
        return $"{value}";
    }

    public static string FormatCurrency(double usd, CurrencyCode currency = CurrencyCode.USD, IReadOnlyDictionary<CurrencyCode, double>? rates = null)
    {
        var rate = currency == CurrencyCode.USD
            ? 1.0
            : (rates is not null && rates.TryGetValue(currency, out var r) && r > 0 ? r : currency.DefaultRateFromUsd());
        var amount = usd * rate;
        var sym = currency.Symbol();
        var abs = Math.Abs(amount);
        var sign = amount < 0 ? "-" : "";
        if (currency is CurrencyCode.JPY or CurrencyCode.KRW)
            return $"{sign}{sym}{Math.Round(abs):N0}";
        if (abs >= 1000)
            return $"{sign}{sym}{abs:N2}";
        return $"{sign}{sym}{abs:F2}";
    }

    public static string? CompactCountdown(DateTimeOffset? target, DateTimeOffset? from = null)
    {
        if (target is null) return null;
        var now = from ?? DateTimeOffset.UtcNow;
        var diff = target.Value - now;
        if (diff <= TimeSpan.Zero) return null;
        var totalMin = (int)Math.Ceiling(diff.TotalMinutes);
        if (totalMin < 60) return $"{Math.Max(1, totalMin)}m";
        var totalHr = totalMin / 60;
        var remMin = totalMin % 60;
        if (totalHr < 24) return remMin > 0 ? $"{totalHr}h {remMin}m" : $"{totalHr}h";
        var days = totalHr / 24;
        var remHr = totalHr % 24;
        return remHr > 0 ? $"{days}d {remHr}h" : $"{days}d";
    }

    public static string RelativeTimeLabel(DateTimeOffset? target, DateTimeOffset? now = null)
    {
        if (target is null) return PulseLocalization.L("未同步");
        var diff = (now ?? DateTimeOffset.UtcNow) - target.Value;
        if (diff.TotalSeconds < 60) return PulseLocalization.L("刚刚");
        if (diff.TotalMinutes < 60) return PulseLocalization.L("%@ 分钟前", (int)diff.TotalMinutes);
        if (diff.TotalHours < 24) return PulseLocalization.L("%@ 小时前", (int)diff.TotalHours);
        return PulseLocalization.L("%@ 天前", (int)diff.TotalDays);
    }

    /// <summary>"刚刚", "12 分钟前", "3 小时前", then local clock once older than 12 hours.</summary>
    public static string Age(DateTimeOffset date, DateTimeOffset? now = null, TimeZoneInfo? tz = null)
    {
        var cur = now ?? DateTimeOffset.Now;
        var minutes = (int)((cur - date).TotalMinutes);
        if (minutes < 1) return PulseLocalization.L("刚刚");
        if (minutes < 60) return PulseLocalization.L("%@ 分钟前", minutes);
        if (minutes < 12 * 60) return PulseLocalization.L("%@ 小时前", minutes / 60);
        return FormatLocalClock(date, cur, tz);
    }

    public static string FormatLocalClock(DateTimeOffset? date, DateTimeOffset? now = null, TimeZoneInfo? tz = null)
    {
        if (date is null) return PulseLocalization.L("未知");
        var zone = tz ?? TimeZoneInfo.Local;
        var local = TimeZoneInfo.ConvertTime(date.Value, zone);
        var cur = TimeZoneInfo.ConvertTime(now ?? DateTimeOffset.Now, zone);
        if (local.Date == cur.Date)
            return local.ToString("HH:mm", PulseLocalization.Culture);
        return local.ToString(PulseLocalization.IsEnglish ? "MMM d, HH:mm" : "MM-dd HH:mm", PulseLocalization.Culture);
    }

    /// <summary>
    /// The stretch of equal length right before [start, end). An unfinished period is compared with the
    /// same elapsed stretch of the previous period so a half-day is never compared against a full day.
    /// </summary>
    public static (DateTimeOffset Start, DateTimeOffset End)? PreviousPeriod(
        DateTimeOffset start, DateTimeOffset end, DateTimeOffset? now = null, TimeZoneInfo? tz = null)
    {
        var cur = now ?? DateTimeOffset.Now;
        var clampedEnd = end < cur ? end : (cur > start ? cur : start);
        if (clampedEnd <= start) return null;
        var zone = tz ?? TimeZoneInfo.Local;
        var localStart = TimeZoneInfo.ConvertTime(start, zone);
        var localEnd = TimeZoneInfo.ConvertTime(end, zone);
        var wholeDays = (localEnd.Date - localStart.Date).Days;
        if (wholeDays > 0 && localStart.TimeOfDay == TimeSpan.Zero && localEnd.TimeOfDay == TimeSpan.Zero)
        {
            var prevStart = LocalMidnight(localStart.Date.AddDays(-wholeDays), zone);
            var localClamped = TimeZoneInfo.ConvertTime(clampedEnd, zone);
            var prevEndLocal = localClamped.AddDays(-wholeDays);
            var prevEnd = new DateTimeOffset(DateTime.SpecifyKind(prevEndLocal.DateTime, DateTimeKind.Unspecified),
                zone.GetUtcOffset(prevEndLocal.DateTime));
            return (prevStart, prevEnd > prevStart ? prevEnd : prevStart);
        }
        var span = end - start;
        return (start - span, clampedEnd - span);
    }
}

public enum TrayDisplayDensity
{
    Standard,
    Compact,
    Minimal
}

public static class TrayDisplayDensityExtensions
{
    public static TrayDisplayDensity Parse(string? raw) => (raw ?? "").Trim().ToLowerInvariant() switch
    {
        "compact" => TrayDisplayDensity.Compact,
        "minimal" => TrayDisplayDensity.Minimal,
        _ => TrayDisplayDensity.Standard
    };

    public static string ToIdString(this TrayDisplayDensity d) => d switch
    {
        TrayDisplayDensity.Compact => "compact",
        TrayDisplayDensity.Minimal => "minimal",
        _ => "standard"
    };

    public static string Label(this TrayDisplayDensity d) => d switch
    {
        TrayDisplayDensity.Compact => "精简",
        TrayDisplayDensity.Minimal => "极简",
        _ => "标准"
    };

    public static bool DefaultShowCodexAccountLabel(this TrayDisplayDensity d) => d == TrayDisplayDensity.Standard;
}

public static class CustomRangeFormatter
{
    public static string FormatCompact(DateTimeOffset start, DateTimeOffset end, bool exclusiveEnd, DateTimeOffset? now = null)
    {
        var zone = TimeZoneInfo.Local;
        var s = TimeZoneInfo.ConvertTime(start, zone);
        var eRaw = TimeZoneInfo.ConvertTime(end, zone);
        var eInc = exclusiveEnd ? eRaw.AddSeconds(-1) : eRaw;
        if (eInc < s) eInc = s;

        var fullDayStart = s.TimeOfDay == TimeSpan.Zero;
        var fullDayEnd = !exclusiveEnd || eRaw.TimeOfDay == TimeSpan.Zero;
        var sameDay = s.Date == eInc.Date;
        var currentYear = TimeZoneInfo.ConvertTime(now ?? DateTimeOffset.UtcNow, zone).Year;
        var sameYearAsNow = s.Year == currentYear && eInc.Year == currentYear;
        var dateFmt = sameYearAsNow ? "M/d" : "yy/M/d";

        if (fullDayStart && fullDayEnd)
        {
            return sameDay
                ? s.ToString(dateFmt, CultureInfo.InvariantCulture)
                : $"{s.ToString(dateFmt, CultureInfo.InvariantCulture)}-{eInc.ToString(dateFmt, CultureInfo.InvariantCulture)}";
        }
        if (sameDay)
        {
            var endClock = fullDayEnd && exclusiveEnd ? "24:00" : eRaw.ToString("HH:mm", CultureInfo.InvariantCulture);
            return $"{s.ToString(dateFmt, CultureInfo.InvariantCulture)} {s.ToString("HH:mm", CultureInfo.InvariantCulture)}-{endClock}";
        }
        return $"{s.ToString(dateFmt, CultureInfo.InvariantCulture)}-{eInc.ToString(dateFmt, CultureInfo.InvariantCulture)}";
    }

    public static string FormatFullInterval(DateTimeOffset start, DateTimeOffset end, bool exclusiveEnd)
    {
        var zone = TimeZoneInfo.Local;
        var s = TimeZoneInfo.ConvertTime(start, zone);
        var eRaw = TimeZoneInfo.ConvertTime(end, zone);
        var eInc = exclusiveEnd ? eRaw.AddSeconds(-1) : eRaw;
        if (eInc < s) eInc = s;
        if (s.Date == eInc.Date)
        {
            if (s.TimeOfDay == TimeSpan.Zero && (!exclusiveEnd || eRaw.TimeOfDay == TimeSpan.Zero))
                return s.ToString("yyyy-MM-dd", CultureInfo.InvariantCulture);
            var endClock = exclusiveEnd && eRaw.TimeOfDay == TimeSpan.Zero ? "24:00" : eRaw.ToString("HH:mm", CultureInfo.InvariantCulture);
            return $"{s.ToString("yyyy-MM-dd HH:mm", CultureInfo.InvariantCulture)} — {endClock}";
        }
        return $"{s.ToString("yyyy-MM-dd", CultureInfo.InvariantCulture)} — {eInc.ToString("yyyy-MM-dd", CultureInfo.InvariantCulture)}";
    }
}

public sealed record TrayTooltipEntry(
    string ProviderLabel,
    string? AccountLabel,
    double? RemainingPercent,
    DateTimeOffset? ResetsAt,
    DateTimeOffset? ExhaustionAt,
    bool IsAtRisk,
    bool IsStale);

public static class TrayTooltipFormatter
{
    public const int MaxWin32TooltipLength = 127;

    public static string FormatMultiline(
        string todayTokensLabel,
        IReadOnlyList<TrayTooltipEntry> entries,
        TrayDisplayDensity density,
        bool showRemaining,
        bool showCodexAccountLabel,
        DateTimeOffset now)
    {
        var lines = new List<string> { $"Pulse · 今日 {todayTokensLabel}" };
        foreach (var e in entries)
        {
            if (!e.RemainingPercent.HasValue) continue;
            var rem = Math.Clamp(e.RemainingPercent.Value, 0, 100);
            var pct = showRemaining ? rem : 100.0 - rem;
            var mode = showRemaining ? "余" : "用";
            var name = showCodexAccountLabel && !string.IsNullOrWhiteSpace(e.AccountLabel)
                ? $"{e.ProviderLabel}({e.AccountLabel})"
                : e.ProviderLabel;
            var valText = density == TrayDisplayDensity.Minimal
                ? $"{mode}{pct:F0}"
                : $"{mode}{pct:F0}%";

            var line = $"{name} {valText}";
            if (e.IsStale)
            {
                line += " (待同步)";
            }
            else
            {
                var resetCd = PulseDateHelpers.CompactCountdown(e.ResetsAt, now);
                if (resetCd is not null)
                    line += $" · 重置 {resetCd}";
                if (e.IsAtRisk)
                {
                    if (density == TrayDisplayDensity.Standard)
                    {
                        var exCd = PulseDateHelpers.CompactCountdown(e.ExhaustionAt, now);
                        line += exCd is not null ? $" ⏳预计{exCd}用完" : " ⏳";
                    }
                    else
                    {
                        line += " •";
                    }
                }
            }
            lines.Add(line);
        }

        var full = string.Join("\n", lines);
        if (full.Length <= MaxWin32TooltipLength) return full;
        var cut = MaxWin32TooltipLength - 1;
        if (cut > 0 && char.IsHighSurrogate(full[cut - 1])) cut--;
        return full[..cut] + "…";
    }
}
