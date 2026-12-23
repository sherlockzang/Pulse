using Pulse.Core.Domain;
using Pulse.Core.Localization;

namespace Pulse.Core.Aggregation;

public enum SessionFlag
{
    Heavy,
    LowCache,
    LargeCalls,
    Unpriced
}

public static class SessionFlagExtensions
{
    public static readonly SessionFlag[] All = [SessionFlag.Heavy, SessionFlag.LowCache, SessionFlag.LargeCalls, SessionFlag.Unpriced];

    public static string Title(this SessionFlag f) => f switch
    {
        SessionFlag.Heavy => PulseLocalization.L("用量最大"),
        SessionFlag.LowCache => PulseLocalization.L("缓存命中低"),
        SessionFlag.LargeCalls => PulseLocalization.L("单次调用偏大"),
        SessionFlag.Unpriced => PulseLocalization.L("含未定价"),
        _ => ""
    };
}

/// <summary>Flags sessions worth investigating using measured counts/ratios across the active session list.</summary>
public sealed class SessionScan
{
    public const int MinimumCalls = 5;
    public const int MinimumPeers = 8;
    public const long LowCacheInput = 1_000_000;
    public const double LowCacheRate = 0.5;
    public const double LargeCallFactor = 3.0;
    public const long LargeCallTokens = 100_000;

    private readonly Dictionary<SessionFlag, HashSet<string>> _members = new();
    public IReadOnlyDictionary<ProviderId, long> TypicalCall { get; }
    public double HeavyShare { get; }

    public static readonly SessionScan Empty = new([]);

    public SessionScan(IReadOnlyList<SessionSummary> sessions)
    {
        var total = sessions.Sum(s => s.TotalTokens);
        double share = 0;
        if (sessions.Count >= 4 && total > 0)
        {
            long sum = 0;
            var heavy = new HashSet<string>(StringComparer.Ordinal);
            foreach (var s in sessions.OrderByDescending(x => x.TotalTokens).ThenBy(x => x.Id, StringComparer.Ordinal))
            {
                if (sum >= total / 2.0) break;
                sum += s.TotalTokens;
                heavy.Add(s.Id);
            }
            _members[SessionFlag.Heavy] = heavy;
            share = (double)sum / total;
        }
        HeavyShare = share;

        var steady = sessions.Where(s => s.EventCount >= MinimumCalls).ToList();
        var typical = new Dictionary<ProviderId, long>();
        foreach (var grp in steady.GroupBy(s => s.Provider))
        {
            var list = grp.Select(s => s.TokensPerCall()).OrderBy(x => x).ToList();
            if (list.Count >= MinimumPeers)
                typical[grp.Key] = list[list.Count / 2];
        }
        TypicalCall = typical;

        var reportsCache = sessions.Where(s => s.CachedInputTokens > 0).Select(s => s.Provider).ToHashSet();
        foreach (var s in steady)
        {
            var tpc = s.TokensPerCall();
            if (typical.TryGetValue(s.Provider, out var usual) && tpc >= LargeCallTokens && tpc >= usual * LargeCallFactor)
                AddMember(SessionFlag.LargeCalls, s.Id);
            if (reportsCache.Contains(s.Provider) && s.TotalInputTokens() >= LowCacheInput && s.CacheHitRate < LowCacheRate)
                AddMember(SessionFlag.LowCache, s.Id);
        }
        foreach (var s in sessions)
        {
            if (s.UnpricedTokens > 0) AddMember(SessionFlag.Unpriced, s.Id);
        }
    }

    private void AddMember(SessionFlag flag, string id)
    {
        if (!_members.TryGetValue(flag, out var set))
            _members[flag] = set = new HashSet<string>(StringComparer.Ordinal);
        set.Add(id);
    }

    public int Count(SessionFlag flag) => _members.TryGetValue(flag, out var set) ? set.Count : 0;
    public bool Contains(SessionSummary s, SessionFlag flag) => _members.TryGetValue(flag, out var set) && set.Contains(s.Id);
    public IReadOnlyList<SessionFlag> Flags(SessionSummary s) => SessionFlagExtensions.All.Where(f => Contains(s, f)).ToList();

    public string Summary(SessionFlag flag) => flag switch
    {
        SessionFlag.Heavy => PulseLocalization.L("用量最大的 %@ 个会话，合计占当前范围 Token 的 %@%", Count(SessionFlag.Heavy), $"{HeavyShare * 100:F0}"),
        SessionFlag.LowCache => PulseLocalization.L("输入超过 100 万 Token，但缓存命中率低于 50%"),
        SessionFlag.LargeCalls => PulseLocalization.L("平均每次调用的 Token 达到同一工具会话中位数的 3 倍以上"),
        SessionFlag.Unpriced => PulseLocalization.L("部分模型没有单价，费用只是下限"),
        _ => ""
    };

    public string Reason(SessionFlag flag, SessionSummary s, TokenUnitStyle unit = TokenUnitStyle.English)
    {
        string Amt(long v) => PulseDateHelpers.FormatCompactTokens(v, unit);
        return flag switch
        {
            SessionFlag.Heavy => PulseLocalization.L("属于用量最大的 %@ 个会话，它们合计占当前范围的 %@%", Count(SessionFlag.Heavy), $"{HeavyShare * 100:F0}"),
            SessionFlag.LowCache => PulseLocalization.L("%@ 输入中只有 %@% 命中缓存", Amt(s.TotalInputTokens()), $"{s.CacheHitRate * 100:F0}"),
            SessionFlag.LargeCalls => TypicalCall.TryGetValue(s.Provider, out var usual) && usual > 0
                ? PulseLocalization.L("平均每次调用 %@，是 %@ 会话中位数 %@ 的 %@ 倍", Amt(s.TokensPerCall()), s.Provider.DisplayName(), Amt(usual), $"{(double)s.TokensPerCall() / usual:F1}")
                : PulseLocalization.L("平均每次调用 %@", Amt(s.TokensPerCall())),
            SessionFlag.Unpriced => PulseLocalization.L("%@ Token 所用模型没有单价，未计入费用估算", Amt(s.UnpricedTokens)),
            _ => ""
        };
    }
}
