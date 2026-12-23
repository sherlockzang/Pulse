using Pulse.Core.Domain;
using Pulse.Core.Localization;
using Pulse.Core.Pricing;

namespace Pulse.Core.Aggregation;

public sealed class UsageProfile
{
    public sealed class Part
    {
        public ModelUse Use { get; set; }
        public int Calls { get; set; }
        public string Name { get; set; } = "";
    }

    public ModelUse Use { get; private set; }
    public int Calls { get; private set; }
    public long InputTokens { get; private set; }
    public long CachedTokens { get; private set; }
    public Dictionary<string, Part> Models { get; } = new(StringComparer.Ordinal);
    public Dictionary<string, Part> Projects { get; } = new(StringComparer.Ordinal);
    public Dictionary<string, Part> Sessions { get; } = new(StringComparer.Ordinal);
    public int LongContextCalls { get; private set; }
    public double LongContextUsd { get; private set; }

    public double TokensPerCall => Calls > 0 ? (double)Use.Tokens / Calls : 0;
    public double CallsPerSession => Sessions.Count > 0 ? (double)Calls / Sessions.Count : 0;

    public void Add(UsageEvent ev, PricedTokenResult price, double surcharge, string projectId, string projectName)
    {
        void Accum(Part part)
        {
            part.Calls++;
            var u = part.Use;
            u.Tokens += ev.TotalTokens;
            if (price.IsPriced) u.Usd += price.EstimatedUsd;
            else u.UnpricedTokens += ev.TotalTokens;
            part.Use = u;
        }

        Calls++;
        var total = Use;
        total.Tokens += ev.TotalTokens;
        if (price.IsPriced) total.Usd += price.EstimatedUsd;
        else total.UnpricedTokens += ev.TotalTokens;
        Use = total;

        InputTokens += ev.InputTokens;
        CachedTokens += ev.CachedInputTokens;

        if (!Models.TryGetValue(ev.ModelId, out var mp)) Models[ev.ModelId] = mp = new Part { Name = ev.ModelId };
        Accum(mp);
        if (!Projects.TryGetValue(projectId, out var pp)) Projects[projectId] = pp = new Part { Name = projectName };
        Accum(pp);
        var sk = $"{ev.Provider.ToIdString()}:{ev.SessionId}";
        if (!Sessions.TryGetValue(sk, out var sp)) Sessions[sk] = sp = new Part();
        Accum(sp);

        if (price.UsedLongContextTier)
        {
            LongContextCalls++;
            LongContextUsd += surcharge;
        }
    }
}

/// <summary>Exact LMDI 3-factor decomposition of usage change (Sessions × Calls/Session × Tokens/Call).</summary>
public sealed class GrowthAnalysis
{
    public enum Factor
    {
        Sessions,
        CallsPerSession,
        TokensPerCall
    }

    public static string FactorTitle(Factor f) => f switch
    {
        Factor.Sessions => PulseLocalization.L("会话数"),
        Factor.CallsPerSession => PulseLocalization.L("每个会话的调用次数"),
        Factor.TokensPerCall => PulseLocalization.L("每次调用的 Token"),
        _ => ""
    };

    public sealed record Effect(Factor Factor, double Before, double After, long Tokens);

    public sealed record Shift(string Id, string Name, ModelUse Before, ModelUse After)
    {
        public long Change => After.Tokens - Before.Tokens;
        public bool IsNew => Before.Tokens == 0 && After.Tokens > 0;
        public bool IsGone => Before.Tokens > 0 && After.Tokens == 0;
    }

    public UsageProfile Before { get; }
    public UsageProfile After { get; }
    public IReadOnlyList<Effect> Effects { get; }
    public IReadOnlyList<Shift> Models { get; }
    public IReadOnlyList<Shift> Projects { get; }
    public long Change => After.Use.Tokens - Before.Use.Tokens;
    public double? Ratio => Before.Use.Tokens > 0 ? (double)Change / Before.Use.Tokens : null;

    public GrowthAnalysis(UsageProfile before, UsageProfile after)
    {
        Before = before;
        After = after;
        Effects = ComputeEffects(before, after);
        Models = ComputeShifts(before.Models, after.Models);
        Projects = ComputeShifts(before.Projects, after.Projects);
    }

    public (double Change, double Volume, double Rate, bool LeavesOut)? CostBreakdown()
    {
        var tb = Before.Use.Tokens - Before.Use.UnpricedTokens;
        var ta = After.Use.Tokens - After.Use.UnpricedTokens;
        if (Before.Use.Usd <= 0 || After.Use.Usd <= 0 || tb <= 0 || ta <= 0) return null;
        var change = After.Use.Usd - Before.Use.Usd;
        var volume = LogMean(After.Use.Usd, Before.Use.Usd) * Math.Log((double)ta / tb);
        return (change, volume, change - volume, Before.Use.UnpricedTokens + After.Use.UnpricedTokens > 0);
    }

    public Effect? MainEffect => Effects
        .Where(e => Change >= 0 ? e.Tokens > 0 : e.Tokens < 0)
        .OrderByDescending(e => Math.Abs(e.Tokens))
        .FirstOrDefault();

    private static List<Effect> ComputeEffects(UsageProfile before, UsageProfile after)
    {
        if (before.Use.Tokens <= 0 || after.Use.Tokens <= 0) return [];
        (Factor F, double B, double A)[] values =
        [
            (Factor.Sessions, before.Sessions.Count, after.Sessions.Count),
            (Factor.CallsPerSession, before.CallsPerSession, after.CallsPerSession),
            (Factor.TokensPerCall, before.TokensPerCall, after.TokensPerCall)
        ];
        var mean = LogMean(after.Use.Tokens, before.Use.Tokens);
        var rest = after.Use.Tokens - before.Use.Tokens;
        var list = new List<Effect>(values.Length);
        for (var i = 0; i < values.Length; i++)
        {
            var v = values[i];
            var part = i == values.Length - 1 ? rest : (long)Math.Round(mean * Math.Log(v.A / v.B));
            rest -= part;
            list.Add(new Effect(v.F, v.B, v.A, part));
        }
        return list;
    }

    private static double LogMean(double a, double b) =>
        Math.Abs(a - b) < Math.Max(a, b) * 1e-9 ? a : (a - b) / Math.Log(a / b);

    private static List<Shift> ComputeShifts(Dictionary<string, UsageProfile.Part> before, Dictionary<string, UsageProfile.Part> after)
    {
        var keys = new HashSet<string>(before.Keys, StringComparer.Ordinal);
        keys.UnionWith(after.Keys);
        return keys
            .Select(id => new Shift(
                id,
                after.TryGetValue(id, out var ap) ? ap.Name : before[id].Name,
                before.TryGetValue(id, out var bp) ? bp.Use : default,
                after.TryGetValue(id, out var ap2) ? ap2.Use : default))
            .Where(s => s.Change != 0)
            .OrderByDescending(s => Math.Abs(s.Change))
            .ThenBy(s => s.Id, StringComparer.Ordinal)
            .ToList();
    }
}

public enum UsageAdviceKind
{
    LowCache,
    LargeCalls,
    LongContext,
    ExpensiveModel,
    DominantSession,
    Unpriced
}

public sealed record UsageAdvice(
    UsageAdviceKind Kind,
    string Title,
    string Body,
    string? TargetPage = null,
    string? TargetId = null)
{
    public const double MinimumSavingUsd = 0.5;

    public static IReadOnlyList<UsageAdvice> Find(
        AnalyticsReport report,
        SessionScan scan,
        UsageProfile? profile,
        (string Model, double Usd, string Other, double OtherUsd)? alternative,
        CurrencyCode currency = CurrencyCode.USD,
        IReadOnlyDictionary<CurrencyCode, double>? rates = null,
        TokenUnitStyle unit = TokenUnitStyle.English)
    {
        var found = new List<UsageAdvice>();
        var total = report.Cost.TotalTokens;
        if (total <= 0) return found;

        if (alternative is { } alt && report.Cost.EstimatedApiEquivalentUsd > 0)
        {
            var share = alt.Usd / report.Cost.EstimatedApiEquivalentUsd;
            if (share >= 0.3 && alt.Usd - alt.OtherUsd >= Math.Max(MinimumSavingUsd, alt.Usd * 0.25))
            {
                found.Add(new UsageAdvice(
                    UsageAdviceKind.ExpensiveModel,
                    PulseLocalization.L("%@ 占本期费用的 %@%", alt.Model, $"{share * 100:F0}"),
                    PulseLocalization.L("同样的 Token 换成同公司更便宜的 %@，估算可从 %@ 降至 %@。",
                        alt.Other,
                        PulseDateHelpers.FormatCurrency(alt.Usd, currency, rates),
                        PulseDateHelpers.FormatCurrency(alt.OtherUsd, currency, rates)),
                    "costs", alt.Model));
            }
        }

        if (profile is not null && profile.LongContextCalls > 0 && profile.LongContextUsd >= MinimumSavingUsd)
        {
            found.Add(new UsageAdvice(
                UsageAdviceKind.LongContext,
                PulseLocalization.L("%@ 次调用触发了长上下文加价", profile.LongContextCalls),
                PulseLocalization.L("长上下文倍率多产生了约 %@ 的估算费用，适时新开会话可降低单价。",
                    PulseDateHelpers.FormatCurrency(profile.LongContextUsd, currency, rates)),
                "sessions", null));
        }

        var low = report.Sessions.Where(s => scan.Contains(s, SessionFlag.LowCache)).ToList();
        if (low.Count > 0)
        {
            var input = low.Sum(s => s.TotalInputTokens());
            var cached = low.Sum(s => s.CachedInputTokens);
            var rate = input > 0 ? (double)cached / input : 0;
            var tools = low.Select(s => s.Provider).ToHashSet();
            var lowIds = low.Select(s => s.Id).ToHashSet();
            var others = report.Sessions
                .Where(s => tools.Contains(s.Provider) && !lowIds.Contains(s.Id) && s.EventCount >= SessionScan.MinimumCalls && s.TotalInputTokens() > 0)
                .Select(s => s.CacheHitRate).OrderBy(x => x).ToList();
            double? usual = others.Count >= SessionScan.MinimumPeers ? others[others.Count / 2] : null;
            double? saving = null;
            if (usual.HasValue && low.All(s => s.UnpricedTokens == 0 && s.CachedInputTokens > 0))
            {
                var est = low.Sum(s =>
                {
                    var perTok = s.CacheSavingsUsd / s.CachedInputTokens;
                    return Math.Max(0, usual.Value - s.CacheHitRate) * s.TotalInputTokens() * perTok;
                });
                if (est >= MinimumSavingUsd) saving = est;
            }
            var body = saving.HasValue
                ? PulseLocalization.L("%@ 输入命中率仅 %@%（同工具中位数 %@%），若达到平时水平可少花约 %@。",
                    PulseDateHelpers.FormatCompactTokens(input, unit), $"{rate * 100:F0}", $"{usual!.Value * 100:F0}",
                    PulseDateHelpers.FormatCurrency(saving.Value, currency, rates))
                : PulseLocalization.L("%@ 输入中仅有 %@% 命中缓存。", PulseDateHelpers.FormatCompactTokens(input, unit), $"{rate * 100:F0}");
            found.Add(new UsageAdvice(UsageAdviceKind.LowCache,
                PulseLocalization.L("%@ 个会话缓存命中偏低", low.Count), body, "sessions", "lowCache"));
        }

        var large = report.Sessions.Where(s => scan.Contains(s, SessionFlag.LargeCalls)).ToList();
        if (large.Count > 0)
        {
            found.Add(new UsageAdvice(UsageAdviceKind.LargeCalls,
                PulseLocalization.L("%@ 个会话单次调用偏大", large.Count),
                PulseLocalization.L("合计消耗 %@ Token，达到同工具会话中位数的 3 倍以上。",
                    PulseDateHelpers.FormatCompactTokens(large.Sum(s => s.TotalTokens), unit)),
                "sessions", "largeCalls"));
        }

        if (report.Sessions.Count >= 4 && report.Sessions[0] is { } top && top.TotalTokens >= total * 0.25)
        {
            found.Add(new UsageAdvice(UsageAdviceKind.DominantSession,
                PulseLocalization.L("单个会话占本期 %@%", $"{(double)top.TotalTokens / total * 100:F0}"),
                PulseLocalization.L("%@ 的一个会话消耗了 %@ Token。", top.ProjectDisplayName, PulseDateHelpers.FormatCompactTokens(top.TotalTokens, unit)),
                "sessions", top.Id));
        }

        if (report.Cost.UnpricedTokens > 0)
        {
            found.Add(new UsageAdvice(UsageAdviceKind.Unpriced,
                PulseLocalization.L("含未定价模型（占 %@%）", $"{(double)report.Cost.UnpricedTokens / total * 100:F0}"),
                PulseLocalization.L("未定价模型：%@。当前费用显示为下限，可在设置中补充单价。", string.Join("、", report.Cost.UnpricedModels.Take(5))),
                "settings", "pricing"));
        }
        return found;
    }
}
