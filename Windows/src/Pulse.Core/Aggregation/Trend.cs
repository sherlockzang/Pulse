using System.Globalization;
using Pulse.Core.Domain;
using Pulse.Core.Localization;

namespace Pulse.Core.Aggregation;

public enum TrendScale
{
    HalfHour,
    Hour,
    Day,
    Week,
    Month
}

public static class TrendScaleExtensions
{
    public static TrendScale[] All => [TrendScale.HalfHour, TrendScale.Hour, TrendScale.Day, TrendScale.Week, TrendScale.Month];

    public static string DisplayName(this TrendScale scale) => scale switch
    {
        TrendScale.HalfHour => PulseLocalization.L("30 分钟"),
        TrendScale.Hour => PulseLocalization.L("小时"),
        TrendScale.Day => PulseLocalization.L("日"),
        TrendScale.Week => PulseLocalization.L("周"),
        TrendScale.Month => PulseLocalization.L("月"),
        _ => PulseLocalization.L("日")
    };

    public static (DateTimeOffset Start, DateTimeOffset End) GetInterval(this TrendScale scale, DateTimeOffset at, TimeZoneInfo? tz = null)
    {
        var zone = tz ?? TimeZoneInfo.Local;
        if (scale == TrendScale.HalfHour)
        {
            var start = TrendSample.FloorHalfHour(at, zone);
            return (start, start.AddMinutes(30));
        }
        var local = TimeZoneInfo.ConvertTime(at, zone);
        if (scale == TrendScale.Hour)
        {
            var hLocal = new DateTime(local.Year, local.Month, local.Day, local.Hour, 0, 0, DateTimeKind.Unspecified);
            var hStart = new DateTimeOffset(hLocal, zone.GetUtcOffset(hLocal));
            return (hStart, hStart.AddHours(1));
        }
        if (scale == TrendScale.Week)
        {
            // Monday-start week matching the calendar heatmap regardless of OS locale.
            var dowOffset = ((int)local.DayOfWeek + 6) % 7;
            var wStart = local.Date.AddDays(-dowOffset);
            return (PulseDateHelpers.LocalMidnight(wStart, zone), PulseDateHelpers.LocalMidnight(wStart.AddDays(7), zone));
        }
        if (scale == TrendScale.Month)
        {
            var mStart = new DateTime(local.Year, local.Month, 1);
            return (PulseDateHelpers.LocalMidnight(mStart, zone), PulseDateHelpers.LocalMidnight(mStart.AddMonths(1), zone));
        }
        return (PulseDateHelpers.LocalMidnight(local.Date, zone), PulseDateHelpers.LocalMidnight(local.Date.AddDays(1), zone));
    }

    public static int ColumnsIn(this TrendScale scale, DateTimeOffset start, DateTimeOffset end)
    {
        var len = scale switch
        {
            TrendScale.HalfHour => 1800.0,
            TrendScale.Hour => 3600.0,
            TrendScale.Day => 86_400.0,
            TrendScale.Week => 604_800.0,
            _ => 2_629_800.0
        };
        return Math.Max(1, (int)Math.Ceiling(Math.Max(0, (end - start).TotalSeconds) / len));
    }

    public static TrendScale Fitting(DateTimeOffset start, DateTimeOffset end, int maxColumns)
    {
        foreach (var s in All)
        {
            if (s.ColumnsIn(start, end) <= maxColumns) return s;
        }
        return TrendScale.Month;
    }

    public static string FormatLabel(this TrendScale scale, DateTimeOffset start, TimeZoneInfo? tz = null)
    {
        var local = TimeZoneInfo.ConvertTime(start, tz ?? TimeZoneInfo.Local);
        return scale switch
        {
            TrendScale.HalfHour => local.ToString("MM-dd HH:mm", CultureInfo.InvariantCulture),
            TrendScale.Hour => local.ToString("MM-dd HH:00", CultureInfo.InvariantCulture),
            TrendScale.Week => local.ToString("MM-dd", CultureInfo.InvariantCulture),
            TrendScale.Month => PulseLocalization.IsEnglish
                ? local.ToString("MMM yy", PulseLocalization.Culture)
                : local.ToString("yyyy-MM", CultureInfo.InvariantCulture),
            _ => local.ToString("MM-dd", CultureInfo.InvariantCulture)
        };
    }
}

public sealed class TrendSample
{
    public HashSet<string> Sessions { get; } = new(StringComparer.Ordinal);
    public Dictionary<string, ModelUse> Use { get; } = new(StringComparer.Ordinal);
    public IReadOnlyDictionary<string, long> Models => Use.ToDictionary(kv => kv.Key, kv => kv.Value.Tokens, StringComparer.Ordinal);
    public long Tokens { get; private set; }
    public int Count { get; private set; }
    public double Estimate { get; private set; }
    public int PricedCount { get; private set; }

    public static DateTimeOffset FloorHalfHour(DateTimeOffset at, TimeZoneInfo tz)
    {
        var offsetSec = tz.GetUtcOffset(at).TotalSeconds;
        var epochSec = at.ToUnixTimeMilliseconds() / 1000.0;
        var floored = Math.Floor((epochSec + offsetSec) / 1800.0) * 1800.0 - offsetSec;
        return DateTimeOffset.FromUnixTimeMilliseconds((long)Math.Round(floored * 1000.0));
    }

    public void Add(UsageEvent ev, double? priceUsd)
    {
        Count++;
        Sessions.Add($"{ev.Provider.ToIdString()}:{ev.SessionId}");
        Tokens += ev.TotalTokens;
        var cur = Use.GetValueOrDefault(ev.ModelId);
        cur.Tokens += ev.TotalTokens;
        if (priceUsd.HasValue)
        {
            cur.Usd += priceUsd.Value;
            Estimate += priceUsd.Value;
            PricedCount++;
        }
        else
        {
            cur.UnpricedTokens += ev.TotalTokens;
        }
        Use[ev.ModelId] = cur;
    }

    public void Merge(TrendSample other)
    {
        Sessions.UnionWith(other.Sessions);
        Count += other.Count;
        Tokens += other.Tokens;
        Estimate += other.Estimate;
        PricedCount += other.PricedCount;
        foreach (var (m, u) in other.Use)
        {
            var cur = Use.GetValueOrDefault(m);
            cur.Tokens += u.Tokens;
            cur.Usd += u.Usd;
            cur.UnpricedTokens += u.UnpricedTokens;
            Use[m] = cur;
        }
    }

    public string CostLabel(CurrencyCode currency = CurrencyCode.USD, IReadOnlyDictionary<CurrencyCode, double>? rates = null) =>
        Count <= 0 ? "—" : EstimateText.Label(Estimate, Use.Values.Sum(v => v.UnpricedTokens), Tokens, currency, rates);
}

public sealed record TrendBin(DateTimeOffset Start, DateTimeOffset End, TrendSample Sample)
{
    public string Id => Start.ToUnixTimeSeconds().ToString(CultureInfo.InvariantCulture);
}

/// <summary>
/// Zoomable trend statistics ported from macOS v3.2.0 Trend.swift
/// (adapted from TokenTracker v1.5.62 dashboard/src/lib/trend-stats.js, MIT).
/// </summary>
public sealed record TrendSeries(
    IReadOnlyList<TrendBin> Bins,
    TrendBin? Peak,
    long Total,
    int ActiveCount,
    IReadOnlyList<TrendBin>? Axis = null,
    TrendScale Scale = TrendScale.Day)
{
    public const int AxisLimit = 36_000;
    public IReadOnlyList<TrendBin> ResolvedAxis => Axis ?? Bins;
    public long AverageActiveTokens => ActiveCount > 0 ? Total / ActiveCount : 0;

    public TrendSample Summary(int startIndex, int endExclusive)
    {
        var axis = ResolvedAxis;
        var s = Math.Clamp(startIndex, 0, axis.Count);
        var e = Math.Clamp(endExclusive, s, axis.Count);
        var outSample = new TrendSample();
        for (var i = s; i < e; i++)
            outSample.Merge(axis[i].Sample);
        return outSample;
    }

    public static TrendSeries Build(AnalyticsReport report, TrendScale scale, TimeZoneInfo? tz = null, bool trimsStart = false)
    {
        var zone = tz ?? TimeZoneInfo.Local;
        var groups = new Dictionary<DateTimeOffset, TrendSample>();
        if (report.TrendSamples is not null)
        {
            foreach (var (slot, sample) in report.TrendSamples)
            {
                var (ivStart, _) = scale.GetInterval(slot, zone);
                if (!groups.TryGetValue(ivStart, out var acc))
                    groups[ivStart] = acc = new TrendSample();
                acc.Merge(sample);
            }
        }

        var bins = new List<TrendBin>(groups.Count);
        var known = new Dictionary<DateTimeOffset, TrendBin>(groups.Count);
        foreach (var startKey in groups.Keys.OrderBy(d => d))
        {
            var (_, ivEnd) = scale.GetInterval(startKey, zone);
            var clampedStart = startKey > report.StartDate ? startKey : report.StartDate;
            var clampedEnd = ivEnd < report.EndDate ? ivEnd : report.EndDate;
            if (clampedStart >= clampedEnd) continue;
            var bin = new TrendBin(clampedStart, clampedEnd, groups[startKey]);
            bins.Add(bin);
            known[clampedStart] = bin;
        }

        var axis = new List<TrendBin>();
        if (bins.Count > 0 && report.EndDate > report.StartDate)
        {
            var cursor = trimsStart ? bins[0].Start : report.StartDate;
            while (cursor < report.EndDate && axis.Count < AxisLimit)
            {
                var nextEnd = scale == TrendScale.HalfHour && axis.Count > 0
                    ? cursor.AddMinutes(30)
                    : scale.GetInterval(cursor, zone).End;
                var clampedEnd = nextEnd < report.EndDate ? nextEnd : report.EndDate;
                if (clampedEnd <= cursor) break;
                axis.Add(known.TryGetValue(cursor, out var hit)
                    ? hit
                    : new TrendBin(cursor, clampedEnd, new TrendSample()));
                cursor = clampedEnd;
            }
        }

        long total = 0;
        var active = 0;
        TrendBin? peak = null;
        foreach (var b in bins)
        {
            total += b.Sample.Tokens;
            if (b.Sample.Tokens > 0)
            {
                active++;
                if (peak is null || b.Sample.Tokens > peak.Sample.Tokens)
                    peak = b;
            }
        }

        return new TrendSeries(bins, peak, total, active, axis, scale);
    }
}

/// <summary>Quartile heatmap scale so one busy spike day never flattens every other active day.</summary>
public sealed class HeatScale
{
    public IReadOnlyList<long> Steps { get; }

    public HeatScale(IEnumerable<long> values)
    {
        var used = values.Where(v => v > 0).OrderBy(v => v).ToList();
        if (used.Count == 0)
        {
            Steps = [];
            return;
        }
        Steps =
        [
            used[Math.Min(used.Count - 1, used.Count / 4)],
            used[Math.Min(used.Count - 1, used.Count * 2 / 4)],
            used[Math.Min(used.Count - 1, used.Count * 3 / 4)]
        ];
    }

    public int Level(long value)
    {
        if (value <= 0 || Steps.Count == 0) return 0;
        var lvl = 1;
        foreach (var s in Steps)
            if (value >= s) lvl++;
        return lvl;
    }
}

/// <summary>Gives each model a stable palette slot based on its all-time usage ranking.</summary>
public sealed class SeriesSlots
{
    private readonly Dictionary<string, int> _rank = new(StringComparer.Ordinal);
    private readonly int _count;

    public SeriesSlots(IEnumerable<string> ranking, int count = 8)
    {
        _count = Math.Max(1, count);
        var idx = 0;
        foreach (var name in ranking)
        {
            if (!_rank.ContainsKey(name)) _rank[name] = idx;
            idx++;
        }
    }

    public List<string> Order(IEnumerable<string> names) =>
        names.OrderBy(n => _rank.TryGetValue(n, out var r) ? r : int.MaxValue)
             .ThenBy(n => n, StringComparer.Ordinal)
             .ToList();

    public Dictionary<string, int> Assign(IEnumerable<string> names)
    {
        var taken = new HashSet<int>();
        var slots = new Dictionary<string, int>(StringComparer.Ordinal);
        foreach (var name in Order(names))
        {
            if (slots.ContainsKey(name)) continue;
            var own = (_rank.TryGetValue(name, out var r) ? r : _rank.Count) % _count;
            var chosen = own;
            for (var i = 0; i < _count; i++)
            {
                var cand = (own + i) % _count;
                if (!taken.Contains(cand)) { chosen = cand; break; }
            }
            taken.Add(chosen);
            slots[name] = chosen;
        }
        return slots;
    }

    public int? SlotFor(string modelId) =>
        _rank.TryGetValue(modelId, out var r) ? r % _count : null;
}

public static class SessionSummaryExtensions
{
    public static long TotalInputTokens(this SessionSummary s) =>
        s.FreshInputTokens + s.CachedInputTokens + s.CacheWriteTokens;

    public static long TokensPerCall(this SessionSummary s) =>
        s.EventCount > 0 ? s.TotalTokens / s.EventCount : 0;

    public static bool Matches(this SessionSummary session, string? model, ModelCompany? company, string? query)
    {
        var models = session.ModelsUsed.Select(m => m.ModelId).Append(session.PrimaryModel);
        var modelOk = models.Any(id =>
            (string.IsNullOrEmpty(model) || string.Equals(model, id, StringComparison.OrdinalIgnoreCase)) &&
            (!company.HasValue || ModelCompanyExtensions.Classify(id, session.Provider) == company.Value));
        if (!modelOk) return false;

        var term = query?.Trim() ?? "";
        if (term.Length == 0) return true;

        return session.ProjectDisplayName.Contains(term, StringComparison.OrdinalIgnoreCase)
            || (session.ProjectPath?.Contains(term, StringComparison.OrdinalIgnoreCase) ?? false)
            || session.Provider.DisplayName().Contains(term, StringComparison.OrdinalIgnoreCase)
            || session.SessionId.Contains(term, StringComparison.OrdinalIgnoreCase)
            || models.Any(m => m.Contains(term, StringComparison.OrdinalIgnoreCase));
    }
}

public sealed class ActivityDays
{
    private sealed class DayEntry
    {
        public DateTimeOffset Date;
        public int Count;
        public long Tokens;
        public double Usd;
        public readonly Dictionary<ProviderId, long> Providers = new();
    }

    private readonly Dictionary<string, DayEntry> _totals = new(StringComparer.Ordinal);

    public void Add(string localDay, DateTimeOffset date, ProviderId provider, long tokens, double usd)
    {
        if (!_totals.TryGetValue(localDay, out var e))
            _totals[localDay] = e = new DayEntry { Date = date };
        e.Count++;
        e.Tokens += tokens;
        e.Usd += usd;
        e.Providers[provider] = e.Providers.GetValueOrDefault(provider) + tokens;
    }

    public IReadOnlyList<DailyHeatmapCell> ToCells()
    {
        if (_totals.Count == 0) return [];
        var scale = new HeatScale(_totals.Values.Select(v => v.Tokens));
        return _totals.OrderBy(kv => kv.Key, StringComparer.Ordinal).Select(kv =>
            new DailyHeatmapCell(kv.Key, kv.Value.Date, kv.Value.Tokens, kv.Value.Usd, kv.Value.Count, kv.Value.Providers, scale.Level(kv.Value.Tokens)))
            .ToList();
    }
}
