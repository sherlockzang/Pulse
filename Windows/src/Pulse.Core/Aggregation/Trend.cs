using System.Globalization;
using Pulse.Core.Domain;

namespace Pulse.Core.Aggregation;

public enum TrendScale
{
    HalfHour,
    Hour,
    Day,
    Month
}

public static class TrendScaleExtensions
{
    public static TrendScale[] All => [TrendScale.HalfHour, TrendScale.Hour, TrendScale.Day, TrendScale.Month];

    public static string DisplayName(this TrendScale scale) => scale switch
    {
        TrendScale.HalfHour => "30 分钟",
        TrendScale.Hour => "小时",
        TrendScale.Day => "日",
        TrendScale.Month => "月",
        _ => "日"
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
        if (scale == TrendScale.Month)
        {
            var mStart = new DateTime(local.Year, local.Month, 1);
            return (PulseDateHelpers.LocalMidnight(mStart, zone), PulseDateHelpers.LocalMidnight(mStart.AddMonths(1), zone));
        }
        return (PulseDateHelpers.LocalMidnight(local.Date, zone), PulseDateHelpers.LocalMidnight(local.Date.AddDays(1), zone));
    }

    public static string FormatLabel(this TrendScale scale, DateTimeOffset start, TimeZoneInfo? tz = null)
    {
        var local = TimeZoneInfo.ConvertTime(start, tz ?? TimeZoneInfo.Local);
        return scale switch
        {
            TrendScale.HalfHour => local.ToString("MM-dd HH:mm", CultureInfo.InvariantCulture),
            TrendScale.Hour => local.ToString("MM-dd HH:00", CultureInfo.InvariantCulture),
            TrendScale.Month => local.ToString("yyyy-MM", CultureInfo.InvariantCulture),
            _ => local.ToString("MM-dd", CultureInfo.InvariantCulture)
        };
    }
}

public sealed class TrendSample
{
    public HashSet<string> Sessions { get; } = new(StringComparer.Ordinal);
    public Dictionary<string, long> Models { get; } = new(StringComparer.Ordinal);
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
        Models[ev.ModelId] = Models.GetValueOrDefault(ev.ModelId) + ev.TotalTokens;
        if (priceUsd.HasValue)
        {
            Estimate += priceUsd.Value;
            PricedCount++;
        }
    }

    public void Merge(TrendSample other)
    {
        Sessions.UnionWith(other.Sessions);
        Count += other.Count;
        Tokens += other.Tokens;
        Estimate += other.Estimate;
        PricedCount += other.PricedCount;
        foreach (var (m, n) in other.Models)
            Models[m] = Models.GetValueOrDefault(m) + n;
    }
}

public sealed record TrendBin(DateTimeOffset Start, DateTimeOffset End, TrendSample Sample)
{
    public string Id => Start.ToUnixTimeSeconds().ToString(CultureInfo.InvariantCulture);
}

/// <summary>
/// Zoomable trend statistics ported from macOS v3.0 Trend.swift
/// (adapted from TokenTracker v1.5.62 dashboard/src/lib/trend-stats.js, MIT).
/// Lists only active bins, computes mean across positive-token bins only, and picks earliest bin on peak tie.
/// </summary>
public sealed record TrendSeries(
    IReadOnlyList<TrendBin> Bins,
    TrendBin? Peak,
    long Total,
    int ActiveCount)
{
    public long AverageActiveTokens => ActiveCount > 0 ? Total / ActiveCount : 0;

    public static TrendSeries Build(AnalyticsReport report, TrendScale scale, TimeZoneInfo? tz = null)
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
        foreach (var startKey in groups.Keys.OrderBy(d => d))
        {
            var (_, ivEnd) = scale.GetInterval(startKey, zone);
            var clampedStart = startKey > report.StartDate ? startKey : report.StartDate;
            var clampedEnd = ivEnd < report.EndDate ? ivEnd : report.EndDate;
            if (clampedStart >= clampedEnd) continue;
            bins.Add(new TrendBin(clampedStart, clampedEnd, groups[startKey]));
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
                // Strict '>' keeps the EARLIEST bin when tied on total tokens
                if (peak is null || b.Sample.Tokens > peak.Sample.Tokens)
                    peak = b;
            }
        }

        return new TrendSeries(bins, peak, total, active);
    }
}

public static class SessionSummaryExtensions
{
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
        var maxTok = Math.Max(1L, _totals.Values.Max(v => v.Tokens));
        return _totals.OrderBy(kv => kv.Key, StringComparer.Ordinal).Select(kv =>
        {
            var ratio = (double)kv.Value.Tokens / maxTok;
            var level = ratio >= 0.65 ? 4 : ratio >= 0.35 ? 3 : ratio >= 0.15 ? 2 : ratio > 0 ? 1 : 0;
            return new DailyHeatmapCell(kv.Key, kv.Value.Date, kv.Value.Tokens, kv.Value.Usd, kv.Value.Count, kv.Value.Providers, level);
        }).ToList();
    }
}
