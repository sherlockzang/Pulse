using Pulse.Core.Domain;
using Pulse.Core.Localization;

namespace Pulse.Core.Aggregation;

public enum RecapPeriod
{
    Week,
    Month,
    Year
}

public static class RecapPeriodExtensions
{
    public static readonly RecapPeriod[] All = [RecapPeriod.Week, RecapPeriod.Month, RecapPeriod.Year];

    public static string Title(this RecapPeriod p) => p switch
    {
        RecapPeriod.Week => PulseLocalization.L("周报"),
        RecapPeriod.Month => PulseLocalization.L("月报"),
        RecapPeriod.Year => PulseLocalization.L("年度报告"),
        _ => PulseLocalization.L("周报")
    };

    public static (DateTimeOffset Start, DateTimeOffset End) IntervalContaining(this RecapPeriod p, DateTimeOffset date, TimeZoneInfo? tz = null)
    {
        var zone = tz ?? TimeZoneInfo.Local;
        var local = TimeZoneInfo.ConvertTime(date, zone);
        return p switch
        {
            RecapPeriod.Week => TrendScale.Week.GetInterval(date, zone),
            RecapPeriod.Month => TrendScale.Month.GetInterval(date, zone),
            _ => (PulseDateHelpers.LocalMidnight(new DateTime(local.Year, 1, 1), zone),
                  PulseDateHelpers.LocalMidnight(new DateTime(local.Year + 1, 1, 1), zone))
        };
    }

    public static (DateTimeOffset Start, DateTimeOffset End) Move(this RecapPeriod p, DateTimeOffset start, int count, TimeZoneInfo? tz = null)
    {
        var zone = tz ?? TimeZoneInfo.Local;
        var local = TimeZoneInfo.ConvertTime(start, zone);
        var moved = p switch
        {
            RecapPeriod.Week => local.Date.AddDays(count * 7),
            RecapPeriod.Month => local.Date.AddMonths(count),
            _ => local.Date.AddYears(count)
        };
        return p.IntervalContaining(PulseDateHelpers.LocalMidnight(moved, zone), zone);
    }
}

public sealed class UsageRecap
{
    public sealed record Bar(DateTimeOffset Start, DateTimeOffset End, long? Tokens);
    public sealed record Ranked(string Id, string Name, long Tokens, double Share);

    public RecapPeriod Period { get; }
    public DateTimeOffset Start { get; }
    public DateTimeOffset End { get; }
    public DateTimeOffset CoveredStart { get; }
    public DateTimeOffset CoveredEnd { get; }
    public bool StartsLate { get; }
    public bool IsInProgress { get; }
    public ModelUse Use { get; }
    public double CacheSavingsUsd { get; }
    public double CacheHitRate { get; }
    public long OutputTokens { get; }
    public int Calls { get; }
    public int Sessions { get; }
    public int ActiveDays { get; }
    public int LongestStreak { get; }
    public (DateTimeOffset Date, long Tokens)? BusiestDay { get; }
    public int? BusiestHoursStart { get; }
    public IReadOnlyList<Bar> Bars { get; }
    public IReadOnlyList<Ranked> Models { get; }
    public IReadOnlyList<Ranked> Tools { get; }
    public IReadOnlyList<Ranked> Projects { get; }
    public int ModelCount { get; }
    public ModelUse? Previous { get; }
    public double? Change => Previous.HasValue && Previous.Value.Tokens > 0
        ? (double)(Use.Tokens - Previous.Value.Tokens) / Previous.Value.Tokens
        : null;

    private UsageRecap(
        RecapPeriod period, DateTimeOffset start, DateTimeOffset end, DateTimeOffset covStart, DateTimeOffset covEnd,
        bool startsLate, bool isInProgress, ModelUse use, double cacheSavingsUsd, double cacheHitRate, long outputTokens,
        int calls, int sessions, int activeDays, int longestStreak, (DateTimeOffset, long)? busiestDay, int? busiestHoursStart,
        IReadOnlyList<Bar> bars, IReadOnlyList<Ranked> models, IReadOnlyList<Ranked> tools, IReadOnlyList<Ranked> projects,
        int modelCount, ModelUse? previous)
    {
        Period = period; Start = start; End = end; CoveredStart = covStart; CoveredEnd = covEnd;
        StartsLate = startsLate; IsInProgress = isInProgress; Use = use; CacheSavingsUsd = cacheSavingsUsd;
        CacheHitRate = cacheHitRate; OutputTokens = outputTokens; Calls = calls; Sessions = sessions;
        ActiveDays = activeDays; LongestStreak = longestStreak; BusiestDay = busiestDay; BusiestHoursStart = busiestHoursStart;
        Bars = bars; Models = models; Tools = tools; Projects = projects; ModelCount = modelCount; Previous = previous;
    }

    public static UsageRecap? Build(
        RecapPeriod period, DateTimeOffset start, DateTimeOffset end, AnalyticsReport report,
        DateTimeOffset firstDay, ModelUse? previous, DateTimeOffset now, TimeZoneInfo? tz = null)
    {
        if (report.EventCount <= 0) return null;
        var zone = tz ?? TimeZoneInfo.Local;
        var covStart = firstDay > start ? firstDay : start;
        var covEnd = end < now ? end : now;
        if (covEnd < covStart) covEnd = covStart;

        var scale = period == RecapPeriod.Year ? TrendScale.Month : TrendScale.Day;
        var totals = new Dictionary<DateTimeOffset, long>();
        foreach (var b in report.Buckets)
        {
            var (bs, _) = scale.GetInterval(b.StartDate, zone);
            totals[bs] = totals.GetValueOrDefault(bs) + b.TotalTokens;
        }
        var bars = new List<Bar>();
        var cursor = start;
        while (cursor < end)
        {
            var (_, nextEnd) = scale.GetInterval(cursor, zone);
            if (nextEnd <= cursor) break;
            var hasData = !(nextEnd <= covStart || cursor >= covEnd);
            bars.Add(new Bar(cursor, nextEnd, hasData ? totals.GetValueOrDefault(cursor) : null));
            cursor = nextEnd;
        }

        var denom = Math.Max(1.0, report.Cost.TotalTokens);
        List<Ranked> Rank(IEnumerable<(string Id, string Name, long Tokens)> src) =>
            src.Where(x => x.Tokens > 0)
               .OrderByDescending(x => x.Tokens)
               .ThenBy(x => x.Id, StringComparer.Ordinal)
               .Take(5)
               .Select(x => new Ranked(x.Id, x.Name, x.Tokens, x.Tokens / denom))
               .ToList();

        var byModel = report.Models
            .GroupBy(m => m.ModelId, StringComparer.Ordinal)
            .Select(g => (g.Key, g.Key, g.Sum(x => x.TotalTokens)))
            .ToList();

        var busiestDay = report.Buckets.Count > 0
            ? report.Buckets.OrderByDescending(b => b.TotalTokens).First() is { } topB ? (topB.StartDate, topB.TotalTokens) : ((DateTimeOffset, long)?)null
            : null;

        int? busiestHours = null;
        if (report.Hourly24.Count == 24)
        {
            long bestTok = 0;
            int bestStart = 0;
            for (var h = 0; h < 24; h++)
            {
                var sum = report.Hourly24[h] + report.Hourly24[(h + 1) % 24] + report.Hourly24[(h + 2) % 24];
                if (sum > bestTok) { bestTok = sum; bestStart = h; }
            }
            if (bestTok > 0) busiestHours = bestStart;
        }

        return new UsageRecap(
            period, start, end, covStart, covEnd,
            firstDay > start, now < end,
            new ModelUse(report.Cost.TotalTokens, report.Cost.EstimatedApiEquivalentUsd, report.Cost.UnpricedTokens),
            report.Cost.CacheSavingsUsd,
            report.Cost.CacheHitRate,
            report.Cost.OutputTokens,
            report.EventCount,
            report.Sessions.Count,
            report.ActiveDays,
            report.LongestStreak,
            busiestDay,
            busiestHours,
            bars,
            Rank(byModel),
            Rank(report.ProviderShares.Select(p => (p.Provider.ToIdString(), p.Provider.DisplayName(), p.TotalTokens))),
            Rank(report.Projects.Where(p => !p.IsUnclassified).Select(p => (p.Id, p.DisplayName, p.TotalTokens))),
            byModel.Count(m => m.Item3 > 0),
            previous);
    }
}
