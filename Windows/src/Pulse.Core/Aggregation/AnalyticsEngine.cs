using System.Globalization;
using Pulse.Core.Domain;
using Pulse.Core.Pricing;
using Pulse.Core.Storage;

namespace Pulse.Core.Aggregation;

public sealed record WidgetMetricsBundle(
    long TodayTokens,
    long YesterdayTokens,
    double? TodayDeltaPercent,
    double TodayCostUsd,
    double TodayCacheSavingsUsd,
    bool TodayHasUnpricedUsage,
    long Last7dTokens,
    double Last7dCostUsd,
    long Last30dTokens,
    double Last30dCostUsd,
    long AllTimeTokens,
    IReadOnlyList<(ProviderId Provider, long Tokens, double SharePercent)> TodayProviders,
    IReadOnlyList<(string ModelId, ProviderId Provider, long Tokens, double SharePercent)> TodayModels,
    string TopModelsPeriodLabel,
    IReadOnlyList<(string ModelId, ProviderId Provider, long Tokens, double SharePercent)> TopModels,
    IReadOnlyList<(string Day, long Tokens)> DailyTrend,
    IReadOnlyList<int[]> HeatmapWeeks,
    int ActiveDays,
    int StreakDays);

public sealed class AnalyticsEngine
{
    public const int MaxReturnedSessions = 150;
    public PricingEngine Pricing { get; }
    public TimeZoneInfo TimeZone { get; }

    public AnalyticsEngine(PricingEngine pricing, TimeZoneInfo? timeZone = null)
    {
        Pricing = pricing;
        TimeZone = timeZone ?? TimeZoneInfo.Local;
    }

    public async Task<TodayMenuSummary> BuildTodaySummaryAsync(
        PulseSqliteStore store, DateTimeOffset start, DateTimeOffset end, CancellationToken ct = default)
    {
        long total = 0;
        double estUsd = 0, cacheSaved = 0;
        var unpriced = new HashSet<string>(StringComparer.Ordinal);
        var count = 0;
        var byProv = new Dictionary<ProviderId, (long Total, double Usd, long Cached, long Input, int Count, int UnpricedEvents, Dictionary<string, long> Models)>();

        await store.StreamUsageEventsAsync(start, end, null, ev =>
        {
            var pr = Pricing.EstimateCost(ev);
            total += ev.TotalTokens;
            count++;
            if (!byProv.TryGetValue(ev.Provider, out var p))
                p = (0, 0, 0, 0, 0, 0, new Dictionary<string, long>(StringComparer.Ordinal));
            p.Total += ev.TotalTokens;
            p.Cached += ev.CachedInputTokens;
            p.Input += ev.InputTokens;
            p.Count++;
            p.Models[ev.ModelId] = p.Models.GetValueOrDefault(ev.ModelId) + ev.TotalTokens;
            if (pr.IsPriced)
            {
                estUsd += pr.EstimatedUsd;
                cacheSaved += pr.CacheSavingsUsd;
                p.Usd += pr.EstimatedUsd;
            }
            else
            {
                unpriced.Add(ev.ModelId);
                p.UnpricedEvents++;
            }
            byProv[ev.Provider] = p;
        }, ct).ConfigureAwait(false);

        var mapped = byProv.ToDictionary(
            kv => kv.Key,
            kv =>
            {
                var e = kv.Value;
                var top = e.Models.Count > 0 ? e.Models.MaxBy(m => m.Value).Key : null;
                return new ProviderTodaySummary(e.Total, e.Usd, e.Cached, e.Input, top, e.Count, e.UnpricedEvents);
            });
        return new TodayMenuSummary(total, estUsd, unpriced.Count > 0, unpriced.OrderBy(s => s).ToList(), count, mapped, cacheSaved);
    }

    public async Task<AnalyticsReport> BuildReportAsync(
        PulseSqliteStore store,
        DateTimeOffset startDate,
        DateTimeOffset endDate,
        bool isHourly,
        IReadOnlyList<ProjectGroup> projectGroups,
        IReadOnlyList<SubscriptionConfig> subscriptions,
        UsageSelection? selection = null,
        IReadOnlyDictionary<CurrencyCode, double>? fxRates = null,
        CancellationToken ct = default)
    {
        var now = DateTimeOffset.Now;
        var acc = new Accumulator(this, startDate, endDate, isHourly, projectGroups, subscriptions, selection, fxRates, now);
        var provFilter = selection?.Provider.HasValue == true ? new HashSet<ProviderId> { selection.Provider.Value } : null;
        await store.StreamUsageEventsAsync(startDate, endDate, provFilter, acc.Ingest, ct).ConfigureAwait(false);

        // Stream any portion of enabled subscription billing cycles that lies outside [startDate, endDate]
        foreach (var sub in subscriptions.Where(s => s.Enabled && s.MonthlyAmount > 0))
        {
            if (selection?.Provider.HasValue == true && selection.Provider.Value != sub.Provider) continue;
            var (cs, ce) = CurrentBillingCycle(sub.BillingDay, now, TimeZone);
            if (cs < startDate)
            {
                var segEnd = ce < startDate ? ce : startDate;
                await store.StreamUsageEventsAsync(cs, segEnd, new HashSet<ProviderId> { sub.Provider }, ev =>
                {
                    if (!PulseSqliteStore.MatchesSelection(ev, selection, projectGroups)) return;
                    var pr = Pricing.EstimateCost(ev);
                    if (pr.IsPriced) acc.AddExtraCycleCost(sub.Provider, pr.EstimatedUsd);
                }, ct).ConfigureAwait(false);
            }
            if (ce > endDate)
            {
                var segStart = cs > endDate ? cs : endDate;
                await store.StreamUsageEventsAsync(segStart, ce, new HashSet<ProviderId> { sub.Provider }, ev =>
                {
                    if (!PulseSqliteStore.MatchesSelection(ev, selection, projectGroups)) return;
                    var pr = Pricing.EstimateCost(ev);
                    if (pr.IsPriced) acc.AddExtraCycleCost(sub.Provider, pr.EstimatedUsd);
                }, ct).ConfigureAwait(false);
            }
        }

        return acc.Finalize(now);
    }

    public static (DateTimeOffset Start, DateTimeOffset End) CurrentBillingCycle(int billingDay, DateTimeOffset now, TimeZoneInfo tz)
    {
        var local = TimeZoneInfo.ConvertTime(now, tz);
        var day = Math.Clamp(billingDay, 1, 31);
        DateTime Clamp(int year, int month) => new(year, month, Math.Min(day, DateTime.DaysInMonth(year, month)));

        var thisMonthAnchor = Clamp(local.Year, local.Month);
        DateTime startLocal, endLocal;
        if (local.Date >= thisMonthAnchor)
        {
            startLocal = thisMonthAnchor;
            var next = new DateTime(local.Year, local.Month, 1).AddMonths(1);
            endLocal = Clamp(next.Year, next.Month);
        }
        else
        {
            var prev = new DateTime(local.Year, local.Month, 1).AddMonths(-1);
            startLocal = Clamp(prev.Year, prev.Month);
            endLocal = thisMonthAnchor;
        }
        return (new DateTimeOffset(startLocal, tz.GetUtcOffset(startLocal)),
                new DateTimeOffset(endLocal, tz.GetUtcOffset(endLocal)));
    }

    public async Task<WidgetMetricsBundle> BuildWidgetMetricsAsync(
        PulseSqliteStore store, DateTimeOffset? nowOverride = null, CancellationToken ct = default)
    {
        var now = TimeZoneInfo.ConvertTime(nowOverride ?? DateTimeOffset.Now, TimeZone);
        var startToday = PulseDateHelpers.LocalMidnight(now.Date, TimeZone);
        var startYesterday = PulseDateHelpers.LocalMidnight(now.Date.AddDays(-1), TimeZone);
        var start7d = PulseDateHelpers.LocalMidnight(now.Date.AddDays(-6), TimeZone);
        var start30d = PulseDateHelpers.LocalMidnight(now.Date.AddDays(-29), TimeZone);
        var endToday = PulseDateHelpers.LocalMidnight(now.Date.AddDays(1), TimeZone);

        long todayTok = 0, yestTok = 0, l7Tok = 0, l30Tok = 0;
        double todayUsd = 0, todaySaved = 0, l7Usd = 0, l30Usd = 0;
        var todayUnpriced = false;
        var todayProv = new Dictionary<ProviderId, long>();
        var todayModelsDict = new Dictionary<string, (ProviderId P, string M, long Tok)>(StringComparer.Ordinal);
        var m7Dict = new Dictionary<string, (ProviderId P, string M, long Tok)>(StringComparer.Ordinal);
        var m30Dict = new Dictionary<string, (ProviderId P, string M, long Tok)>(StringComparer.Ordinal);

        await store.StreamUsageEventsAsync(start30d, endToday, null, ev =>
        {
            var pr = Pricing.EstimateCost(ev);
            var cost = pr.IsPriced ? pr.EstimatedUsd : 0;
            l30Tok += ev.TotalTokens;
            l30Usd += cost;
            var key = $"{ev.Provider.ToIdString()}:{ev.ModelId}";
            m30Dict[key] = m30Dict.TryGetValue(key, out var e30) ? (e30.P, e30.M, e30.Tok + ev.TotalTokens) : (ev.Provider, ev.ModelId, ev.TotalTokens);

            if (ev.Timestamp >= start7d)
            {
                l7Tok += ev.TotalTokens;
                l7Usd += cost;
                m7Dict[key] = m7Dict.TryGetValue(key, out var e7) ? (e7.P, e7.M, e7.Tok + ev.TotalTokens) : (ev.Provider, ev.ModelId, ev.TotalTokens);
            }
            if (ev.Timestamp >= startToday)
            {
                todayTok += ev.TotalTokens;
                todayUsd += cost;
                if (pr.IsPriced) todaySaved += pr.CacheSavingsUsd;
                else todayUnpriced = true;
                todayProv[ev.Provider] = todayProv.GetValueOrDefault(ev.Provider) + ev.TotalTokens;
                todayModelsDict[key] = todayModelsDict.TryGetValue(key, out var et) ? (et.P, et.M, et.Tok + ev.TotalTokens) : (ev.Provider, ev.ModelId, ev.TotalTokens);
            }
            else if (ev.Timestamp >= startYesterday)
            {
                yestTok += ev.TotalTokens;
            }
        }, ct).ConfigureAwait(false);

        double? delta = yestTok > 0 ? (double)(todayTok - yestTok) / yestTok * 100.0 : null;
        var todayProviders = todayProv
            .Select(kv => (kv.Key, kv.Value, todayTok > 0 ? (double)kv.Value / todayTok * 100.0 : 0.0))
            .OrderByDescending(x => x.Value)
            .ToList();
        var todayModels = todayModelsDict.Values
            .OrderByDescending(x => x.Tok)
            .Take(6)
            .Select(x => (x.M, x.P, x.Tok, todayTok > 0 ? (double)x.Tok / todayTok * 100.0 : 0.0))
            .ToList();

        var use7d = m7Dict.Count > 0;
        var mSrc = use7d ? m7Dict : m30Dict;
        var mDenom = Math.Max(use7d ? l7Tok : l30Tok, 1);
        var topModels = mSrc.Values
            .OrderByDescending(x => x.Tok)
            .Take(6)
            .Select(x => (x.M, x.P, x.Tok, (double)x.Tok / mDenom * 100.0))
            .ToList();

        var life = await store.FetchLifetimeOverviewStatsAsync(now, ct, TimeZone).ConfigureAwait(false);
        var cells = await store.FetchDailyTotalsAsync(PulseDateHelpers.LocalMidnight(now.Date.AddDays(-210), TimeZone), ct: ct).ConfigureAwait(false);
        var levelByDay = new Dictionary<string, int>(StringComparer.Ordinal);
        var tokByDay = new Dictionary<string, long>(StringComparer.Ordinal);
        foreach (var c in cells)
        {
            levelByDay[c.Day] = c.Level;
            tokByDay[c.Day] = c.TotalTokens;
        }

        var trend = new List<(string, long)>(14);
        for (var i = -13; i <= 0; i++)
        {
            var d = startToday.AddDays(i).ToString("yyyy-MM-dd", CultureInfo.InvariantCulture);
            trend.Add((d, tokByDay.GetValueOrDefault(d)));
        }

        // Exact 28 full Monday-start weeks (Mon=0..Sun=6) matching macOS v2.6.0
        var dowOffset = ((int)startToday.DayOfWeek + 6) % 7; // Mon=0 .. Sun=6
        var thisMonday = startToday.AddDays(-dowOffset);
        var firstMonday = thisMonday.AddDays(-27 * 7);
        var weeks = new List<int[]>(28);
        for (var w = 0; w < 28; w++)
        {
            var col = new int[7];
            for (var d = 0; d < 7; d++)
            {
                var date = firstMonday.AddDays(w * 7 + d);
                col[d] = date > startToday ? 0 : levelByDay.GetValueOrDefault(date.ToString("yyyy-MM-dd", CultureInfo.InvariantCulture));
            }
            weeks.Add(col);
        }

        var streak = 0;
        var cur = startToday;
        if (tokByDay.GetValueOrDefault(cur.ToString("yyyy-MM-dd", CultureInfo.InvariantCulture)) <= 0)
            cur = cur.AddDays(-1);
        while (tokByDay.GetValueOrDefault(cur.ToString("yyyy-MM-dd", CultureInfo.InvariantCulture)) > 0)
        {
            streak++;
            cur = cur.AddDays(-1);
        }

        return new WidgetMetricsBundle(
            todayTok, yestTok, delta, todayUsd, todaySaved, todayUnpriced,
            l7Tok, l7Usd, l30Tok, l30Usd, life.AllTimeTokens,
            todayProviders, todayModels, use7d ? "近 7 天" : "近 30 天", topModels,
            trend, weeks, life.ActiveDays, streak);
    }

    private sealed class Accumulator
    {
        private readonly AnalyticsEngine _engine;
        private readonly DateTimeOffset _start, _end;
        private readonly bool _isHourly;
        private readonly IReadOnlyList<ProjectGroup> _groups;
        private readonly IReadOnlyList<SubscriptionConfig> _subs;
        private readonly UsageSelection? _selection;
        private readonly IReadOnlyDictionary<CurrencyCode, double> _fx;

        private long _total, _fresh, _cached, _cw, _out, _reason, _pricedTok, _unpricedTok;
        private double _estUsd, _savedUsd, _actualBill;
        private int _eventCount;
        private readonly HashSet<string> _unpricedModels = new(StringComparer.Ordinal);
        private readonly HashSet<string> _activeDays = new(StringComparer.Ordinal);
        private readonly long[] _hourly = new long[24];
        private readonly long[] _weekday = new long[7];
        private readonly Dictionary<ProviderId, double> _cycleUsd = new();
        private readonly Dictionary<ProviderId, (DateTimeOffset Start, DateTimeOffset End)> _cycleBounds = new();

        private readonly Dictionary<string, BucketAcc> _buckets = new(StringComparer.Ordinal);
        private readonly Dictionary<string, Dictionary<string, long>> _bucketModels = new(StringComparer.Ordinal);
        private readonly Dictionary<string, ModelAcc> _models = new(StringComparer.Ordinal);
        private readonly Dictionary<ProviderId, (long Tok, double Usd, int Cnt, HashSet<string> Models, bool Unp)> _providers = new();
        private readonly Dictionary<ModelCompany, (long Tok, long Cached, long Inp, double Usd, int Cnt, HashSet<string> Models, bool Unp)> _companies = new();
        private readonly Dictionary<string, ProjectAcc> _projects = new(StringComparer.Ordinal);
        private readonly Dictionary<string, ProjectChoice> _projectOptions = new(StringComparer.Ordinal);
        private readonly ActivityDays _activity = new();
        private readonly Dictionary<DateTimeOffset, TrendSample> _trendSamples = new();
        private readonly Dictionary<string, SessionAcc> _sessions = new(StringComparer.Ordinal);
        private readonly Dictionary<string, EffortAcc> _efforts = new(StringComparer.Ordinal);
        private readonly List<double> _ttftSamples = [];
        private readonly List<double> _tpsSamples = [];

        public Accumulator(AnalyticsEngine engine, DateTimeOffset start, DateTimeOffset end, bool isHourly,
            IReadOnlyList<ProjectGroup> groups, IReadOnlyList<SubscriptionConfig> subs,
            UsageSelection? selection, IReadOnlyDictionary<CurrencyCode, double>? fx, DateTimeOffset now)
        {
            _engine = engine;
            _start = start;
            _end = end;
            _isHourly = isHourly;
            _groups = groups;
            _subs = subs;
            _selection = selection;
            _fx = fx ?? LiveExchangeRateStore.DefaultRates();
            foreach (var sub in subs.Where(s => s.Enabled && s.MonthlyAmount > 0))
            {
                _cycleBounds[sub.Provider] = CurrentBillingCycle(sub.BillingDay, now, engine.TimeZone);
            }
        }

        public void AddExtraCycleCost(ProviderId p, double usd) =>
            _cycleUsd[p] = _cycleUsd.GetValueOrDefault(p) + usd;

        public void Ingest(UsageEvent ev)
        {
            var pr = _engine.Pricing.EstimateCost(ev);
            if (_cycleBounds.TryGetValue(ev.Provider, out var cb) && ev.Timestamp >= cb.Start && ev.Timestamp < cb.End && pr.IsPriced)
            {
                _cycleUsd[ev.Provider] = _cycleUsd.GetValueOrDefault(ev.Provider) + pr.EstimatedUsd;
            }

            // Re-anchor event day/hour to active TimeZoneInfo
            var localDt = TimeZoneInfo.ConvertTime(ev.Timestamp, _engine.TimeZone);
            var localDay = localDt.ToString("yyyy-MM-dd", CultureInfo.InvariantCulture);
            var localHour = localDt.Hour;
            var localizedEv = ev with { LocalDay = localDay, LocalHour = localHour };

            // 1. Global scope filter (date range + provider + company)
            if (ev.Timestamp < _start || ev.Timestamp >= _end) return;
            if (_selection?.Provider.HasValue == true && ev.Provider != _selection.Provider.Value) return;
            if (_selection?.Company.HasValue == true && ModelCompanyExtensions.Classify(ev.ModelId, ev.Provider) != _selection.Company.Value) return;

            // Collect project choices BEFORE project filtering so the dropdown never loses items
            var (projKey, projName) = PulseSqliteStore.ResolveProjectIdentity(ev.ProjectPath, _groups);
            if (!_projectOptions.ContainsKey(projKey))
                _projectOptions[projKey] = new ProjectChoice(projKey, projName);

            // 2. Remaining selection filters (project, bucket, query, model, sessionIds)
            if (!PulseSqliteStore.MatchesSelection(localizedEv, _selection, _groups)) return;

            var fresh = Math.Max(0, ev.InputTokens - ev.CachedInputTokens - ev.CacheWriteTokens);
            var outTotal = ev.ReasoningIncludedInOutput ? ev.OutputTokens : ev.OutputTokens + ev.ReasoningOutputTokens;

            _total += ev.TotalTokens;
            _fresh += fresh;
            _cached += ev.CachedInputTokens;
            _cw += ev.CacheWriteTokens;
            _out += outTotal;
            _reason += ev.ReasoningOutputTokens;
            _eventCount++;
            _activeDays.Add(localDay);

            if (ev.IsApiBilled && ev.ActualCostUsd.HasValue)
                _actualBill += ev.ActualCostUsd.Value;

            if (pr.IsPriced)
            {
                _pricedTok += ev.TotalTokens;
                _estUsd += pr.EstimatedUsd;
                _savedUsd += pr.CacheSavingsUsd;
            }
            else
            {
                _unpricedTok += ev.TotalTokens;
                _unpricedModels.Add(ev.ModelId);
            }

            // Zoomable 30-min TrendSample & filtered ActivityDays
            var slot = TrendSample.FloorHalfHour(ev.Timestamp, _engine.TimeZone);
            if (!_trendSamples.TryGetValue(slot, out var tsamp))
                _trendSamples[slot] = tsamp = new TrendSample();
            tsamp.Add(localizedEv, pr.IsPriced ? pr.EstimatedUsd : null);
            _activity.Add(localDay, PulseDateHelpers.LocalMidnight(localDt.Date, _engine.TimeZone), ev.Provider, ev.TotalTokens, pr.IsPriced ? pr.EstimatedUsd : 0);

            if (localHour is >= 0 and < 24) _hourly[localHour] += ev.TotalTokens;
            var wd = ((int)localDt.DayOfWeek + 6) % 7; // Mon=0..Sun=6
            _weekday[wd] += ev.TotalTokens;

            // Bucket
            var bId = _isHourly ? $"{localDay} {localHour:D2}:00" : localDay;
            var bLabel = _isHourly ? $"{localHour:D2}:00" : (localDay.Length >= 5 ? localDay[5..] : localDay);
            if (!_buckets.TryGetValue(bId, out var b))
                _buckets[bId] = b = new BucketAcc(bId, bLabel, _isHourly ? new DateTimeOffset(localDt.Date.AddHours(localHour), localDt.Offset) : PulseDateHelpers.LocalMidnight(localDt.Date, _engine.TimeZone));
            b.Total += ev.TotalTokens; b.Fresh += fresh; b.Cached += ev.CachedInputTokens; b.Cw += ev.CacheWriteTokens;
            b.Out += outTotal; b.Reason += ev.ReasoningOutputTokens; b.Usd += pr.IsPriced ? pr.EstimatedUsd : 0; b.Count++;
            if (!pr.IsPriced) b.HasUnpriced = true;

            if (!_bucketModels.TryGetValue(bId, out var bm)) _bucketModels[bId] = bm = new(StringComparer.Ordinal);
            bm[ev.ModelId] = bm.GetValueOrDefault(ev.ModelId) + ev.TotalTokens;

            // Model
            var mKey = $"{ev.Provider.ToIdString()}:{ev.ModelId}";
            if (!_models.TryGetValue(mKey, out var ma))
                _models[mKey] = ma = new ModelAcc(ev.Provider, ev.ModelId);
            ma.Total += ev.TotalTokens; ma.Fresh += fresh; ma.Cached += ev.CachedInputTokens; ma.Cw += ev.CacheWriteTokens;
            ma.Out += outTotal; ma.Reason += ev.ReasoningOutputTokens; ma.Count++;
            if (pr.IsPriced)
            {
                ma.IsPriced = true; ma.Usd += pr.EstimatedUsd; ma.Saved += pr.CacheSavingsUsd;
                ma.Source = pr.Source; ma.InRate = pr.InputRatePerMTok; ma.OutRate = pr.OutputRatePerMTok; ma.CrRate = pr.CacheReadRatePerMTok;
            }

            // Provider share
            if (!_providers.TryGetValue(ev.Provider, out var pv)) pv = (0, 0, 0, new(StringComparer.Ordinal), false);
            pv.Tok += ev.TotalTokens; pv.Usd += pr.IsPriced ? pr.EstimatedUsd : 0; pv.Cnt++; pv.Models.Add(ev.ModelId); pv.Unp |= !pr.IsPriced;
            _providers[ev.Provider] = pv;

            // Company share
            var comp = ModelCompanyExtensions.Classify(ev.ModelId, ev.Provider);
            if (!_companies.TryGetValue(comp, out var cv)) cv = (0, 0, 0, 0, 0, new(StringComparer.Ordinal), false);
            cv.Tok += ev.TotalTokens; cv.Cached += ev.CachedInputTokens; cv.Inp += ev.InputTokens; cv.Usd += pr.IsPriced ? pr.EstimatedUsd : 0;
            cv.Cnt++; cv.Models.Add(ev.ModelId); cv.Unp |= !pr.IsPriced;
            _companies[comp] = cv;

            // Project
            var isUncls = projKey == "__unclassified__";
            var isGrp = projKey.StartsWith("group:", StringComparison.Ordinal);
            if (!_projects.TryGetValue(projKey, out var pa))
                _projects[projKey] = pa = new ProjectAcc(projKey, projName, isUncls, isGrp);
            if (!string.IsNullOrEmpty(ev.ProjectPath)) pa.Paths.Add(ev.ProjectPath);
            pa.Total += ev.TotalTokens; pa.Fresh += fresh; pa.Cached += ev.CachedInputTokens; pa.Cw += ev.CacheWriteTokens;
            pa.Out += outTotal; pa.Reason += ev.ReasoningOutputTokens; pa.Usd += pr.IsPriced ? pr.EstimatedUsd : 0;
            if (!pr.IsPriced) pa.UnpricedEvents++;
            pa.Count++; pa.Turns += ev.TurnCount; pa.Compactions += ev.CompactionCount;
            pa.Sessions.Add($"{ev.Provider.ToIdString()}:{ev.SessionId}");
            pa.Days.Add(localDay);

            // Session
            var sKey = $"{ev.Provider.ToIdString()}:{ev.SessionId}";
            if (!_sessions.TryGetValue(sKey, out var sa))
                _sessions[sKey] = sa = new SessionAcc(ev.Provider, ev.SessionId, projKey, projName, ev.ProjectPath, ev.Timestamp);
            if (ev.Timestamp < sa.First) sa.First = ev.Timestamp;
            if (ev.Timestamp > sa.Last) sa.Last = ev.Timestamp;
            sa.Total += ev.TotalTokens; sa.Fresh += fresh; sa.Cached += ev.CachedInputTokens; sa.Cw += ev.CacheWriteTokens;
            sa.Out += outTotal; sa.Reason += ev.ReasoningOutputTokens; sa.Count++;
            sa.Turns += ev.TurnCount; sa.Compactions += ev.CompactionCount;
            if (pr.IsPriced) { sa.Usd += pr.EstimatedUsd; sa.Saved += pr.CacheSavingsUsd; }
            else sa.Unpriced += ev.TotalTokens;
            sa.ModelToks[ev.ModelId] = sa.ModelToks.GetValueOrDefault(ev.ModelId) + ev.TotalTokens;

            // Perf timings (capped at 2000 samples each)
            if (ev.TtftMs.HasValue && ev.TtftMs.Value >= 0)
            {
                sa.TtftSum += ev.TtftMs.Value; sa.TtftCnt++;
                if (_ttftSamples.Count < 2000) _ttftSamples.Add(ev.TtftMs.Value);
            }
            if (ev.GenerationMs is > 0 && outTotal > 0)
            {
                var tps = outTotal / (ev.GenerationMs.Value / 1000.0);
                if (tps is > 0 and < 10_000)
                {
                    sa.TpsSum += tps; sa.TpsCnt++;
                    if (_tpsSamples.Count < 2000) _tpsSamples.Add(tps);
                }
            }

            // Effort
            var eff = string.IsNullOrWhiteSpace(ev.ReasoningEffort) ? "default" : ev.ReasoningEffort.Trim().ToLowerInvariant();
            var eKey = $"{mKey}:{eff}";
            if (!_efforts.TryGetValue(eKey, out var ea))
                _efforts[eKey] = ea = new EffortAcc(ev.Provider, ev.ModelId, eff);
            ea.Total += ev.TotalTokens; ea.Fresh += fresh; ea.Cached += ev.CachedInputTokens;
            ea.Out += outTotal; ea.Reason += ev.ReasoningOutputTokens; ea.Usd += pr.IsPriced ? pr.EstimatedUsd : 0;
            ea.Projects.Add(projKey);
            ea.SessionToks[sKey] = ea.SessionToks.GetValueOrDefault(sKey) + ev.TotalTokens;
        }

        public AnalyticsReport Finalize(DateTimeOffset now)
        {
            var fixedSubUsd = 0.0;
            var rois = new List<SubscriptionRoiSummary>();
            foreach (var sub in _subs.Where(s => s.Enabled && s.MonthlyAmount > 0))
            {
                var rate = sub.Currency == CurrencyCode.USD ? 1.0 : (_fx.TryGetValue(sub.Currency, out var r) && r > 0 ? r : sub.Currency.DefaultRateFromUsd());
                var feeUsd = sub.MonthlyAmount / rate;
                fixedSubUsd += feeUsd;
                var (cs, ce) = CurrentBillingCycle(sub.BillingDay, now, _engine.TimeZone);
                var totalSpan = Math.Max((ce - cs).TotalSeconds, 1);
                var progress = Math.Clamp((now - cs).TotalSeconds / totalSpan, 0, 1);
                var remDays = Math.Max(0, (int)Math.Ceiling((ce - now).TotalDays));
                rois.Add(new SubscriptionRoiSummary(sub.Provider, sub.PlanName, feeUsd, sub.Currency, sub.MonthlyAmount, sub.BillingDay, cs, ce, remDays, progress, _cycleUsd.GetValueOrDefault(sub.Provider)));
            }

            var cost = new CostBreakdown(_total, _fresh, _cached, _cw, _out, _reason, _pricedTok, _unpricedTok, _estUsd, _savedUsd, _actualBill, fixedSubUsd, _unpricedModels.OrderBy(x => x).ToList());
            var (curStreak, longStreak) = ComputeStreaks(_activeDays, now, _engine.TimeZone);

            var sortedModels = _models.Values.OrderByDescending(m => m.Total)
                .Select(m => new ModelSummary(m.Provider, m.ModelId, m.Total, m.Fresh, m.Cached, m.Cw, m.Out, m.Reason, m.Usd, m.Saved, m.Count, m.IsPriced, m.Source, m.InRate, m.OutRate, m.CrRate))
                .ToList();

            var top5ModelKeys = sortedModels.Take(5).Select(m => m.ModelId).Distinct().ToList();
            var stackedKeys = sortedModels.Count > 5 ? [.. top5ModelKeys, "其他"] : top5ModelKeys;

            var sortedBuckets = _buckets.Values.OrderBy(b => b.Id, StringComparer.Ordinal).ToList();
            var stacked = sortedBuckets.Select(b =>
            {
                var map = new Dictionary<string, long>(StringComparer.Ordinal);
                if (_bucketModels.TryGetValue(b.Id, out var bm))
                {
                    long other = 0;
                    foreach (var (m, t) in bm)
                    {
                        if (top5ModelKeys.Contains(m)) map[m] = map.GetValueOrDefault(m) + t;
                        else other += t;
                    }
                    if (other > 0) map["其他"] = other;
                }
                return new StackedBucketSeries(b.Id, b.Label, map);
            }).ToList();

            var provShares = _providers.OrderByDescending(kv => kv.Value.Tok)
                .Select(kv => new ProviderShareSummary(kv.Key, kv.Value.Tok, kv.Value.Usd, kv.Value.Cnt, kv.Value.Models.Count, _total > 0 ? (double)kv.Value.Tok / _total : 0, kv.Value.Unp))
                .ToList();

            var compShares = _companies.OrderByDescending(kv => kv.Value.Tok)
                .Select(kv => new CompanyShareSummary(kv.Key, kv.Value.Tok, kv.Value.Cached, kv.Value.Inp, kv.Value.Usd, kv.Value.Cnt, kv.Value.Models.Count, _total > 0 ? (double)kv.Value.Tok / _total : 0, kv.Value.Unp))
                .ToList();

            var projList = _projects.Values
                .OrderBy(p => p.IsUnclassified ? 1 : 0)
                .ThenByDescending(p => p.Total)
                .Select(p => new ProjectSummary(p.Id, p.Name, p.IsUnclassified, p.IsGrouped, p.Paths.OrderBy(x => x).ToList(), p.Total, p.Fresh, p.Cached, p.Cw, p.Out, p.Reason, p.Usd, p.Count, p.Sessions.Count, p.Days.Count, p.Turns, p.Compactions, p.UnpricedEvents))
                .ToList();

            var sessList = _sessions.Values
                .OrderByDescending(s => s.Last)
                .Take(MaxReturnedSessions)
                .Select(s =>
                {
                    var ms = s.ModelToks.OrderByDescending(x => x.Value)
                        .Select(x => new SessionModelShare(x.Key, x.Value, s.Total > 0 ? (double)x.Value / s.Total : 0)).ToList();
                    var primary = ms.Count > 0 ? ms[0].ModelId : "unknown";
                    return new SessionSummary(s.Provider, s.SessionId, s.ProjKey, s.ProjName, s.ProjPath, primary, s.First, s.Last, s.Total, s.Fresh, s.Cached, s.Cw, s.Out, s.Reason, s.Usd, s.Saved, s.Unpriced, s.Count, s.Turns, s.Compactions, s.TtftCnt > 0 ? s.TtftSum / s.TtftCnt : null, s.TpsCnt > 0 ? s.TpsSum / s.TpsCnt : null, ms);
                }).ToList();

            var morning = SumHours(6, 12);
            var afternoon = SumHours(12, 18);
            var evening = SumHours(18, 24);
            var night = SumHours(0, 6);
            var circ = new List<CircadianBucket>
            {
                new("上午", "06:00–12:00", morning, _total > 0 ? (double)morning / _total : 0),
                new("下午", "12:00–18:00", afternoon, _total > 0 ? (double)afternoon / _total : 0),
                new("晚上", "18:00–24:00", evening, _total > 0 ? (double)evening / _total : 0),
                new("深夜", "00:00–06:00", night, _total > 0 ? (double)night / _total : 0)
            };

            var perf = new SessionPerfSummary(
                Math.Max(_ttftSamples.Count, _tpsSamples.Count),
                _ttftSamples.Count > 0 ? _ttftSamples.Average() : null,
                Percentile(_ttftSamples, 0.5),
                _tpsSamples.Count > 0 ? _tpsSamples.Average() : null,
                Percentile(_tpsSamples, 0.5));

            var effList = _efforts.Values.OrderByDescending(e => e.Total)
                .Select(e =>
                {
                    var toks = e.SessionToks.Values.Select(v => (double)v).ToList();
                    var sc = Math.Max(e.SessionToks.Count, 1);
                    return new ModelEffortSummary(e.Provider, e.ModelId, e.Effort, e.SessionToks.Count, e.Projects.Count, e.Total, e.Total / sc, (long)(Percentile(toks, 0.5) ?? 0), (long)(Percentile(toks, 0.9) ?? 0), (long)(toks.Count > 0 ? toks.Max() : 0), e.Fresh, e.Cached, e.Out, e.Reason, e.Usd, e.Usd / sc);
                }).ToList();

            var habits = projList.Where(p => !p.IsUnclassified && p.SessionCount > 0)
                .Select(p =>
                {
                    var avgTurns = (double)p.TurnCount / p.SessionCount;
                    var compRate = (double)p.CompactionCount / p.SessionCount;
                    CompactionRiskLevel risk; string rec;
                    if (compRate >= 0.5 || p.CompactionCount >= 5)
                    {
                        risk = CompactionRiskLevel.Frequent;
                        rec = "上下文压缩较频繁，建议按子任务拆分为短会话以减少重复输入。";
                    }
                    else if (avgTurns >= 30)
                    {
                        risk = CompactionRiskLevel.LongRunning;
                        rec = "单会话轮次偏长，完成阶段目标后新开会话可显著降低缓存成本。";
                    }
                    else if (p.SessionCount >= 3 && avgTurns <= 12 && p.CompactionCount == 0)
                    {
                        risk = CompactionRiskLevel.WellSplit;
                        rec = "会话拆分合理，上下文保持精简高效。";
                    }
                    else
                    {
                        risk = CompactionRiskLevel.Healthy;
                        rec = "上下文节奏正常。";
                    }
                    return new ProjectHabitSummary(p.Id, p.DisplayName, p.SessionCount, p.TurnCount, p.CompactionCount, avgTurns, compRate, p.TotalTokens, risk, rec);
                }).ToList();

            var sortedProjectOptions = _projectOptions.Values
                .OrderBy(p => p.Id == "__unclassified__" ? 1 : 0)
                .ThenBy(p => p.DisplayName, StringComparer.OrdinalIgnoreCase)
                .ToList();

            return new AnalyticsReport(
                _start, _end, _isHourly, cost, _eventCount, _activeDays.Count, curStreak, longStreak,
                sortedBuckets.Select(b => new TimeBucketSummary(b.Id, b.Label, b.Start, b.Total, b.Fresh, b.Cached, b.Cw, b.Out, b.Reason, b.Usd, b.Count, b.HasUnpriced)).ToList(),
                stacked, stackedKeys, sortedModels, provShares, compShares, projList, sessList,
                _hourly, _weekday, circ, rois, perf, effList, habits,
                sortedProjectOptions, _activity.ToCells(), _trendSamples);
        }

        private long SumHours(int from, int to)
        {
            long s = 0;
            for (var h = from; h < to; h++) s += _hourly[h];
            return s;
        }

        private static double? Percentile(List<double> values, double p)
        {
            if (values.Count == 0) return null;
            values.Sort();
            var idx = (int)Math.Clamp(Math.Round((values.Count - 1) * p), 0, values.Count - 1);
            return values[idx];
        }

        private static (int Current, int Longest) ComputeStreaks(HashSet<string> days, DateTimeOffset now, TimeZoneInfo tz)
        {
            if (days.Count == 0) return (0, 0);
            var parsed = days.Select(d => DateTime.TryParseExact(d, "yyyy-MM-dd", CultureInfo.InvariantCulture, DateTimeStyles.None, out var dt) ? dt : (DateTime?)null)
                .Where(d => d.HasValue).Select(d => d!.Value).OrderBy(d => d).ToList();
            var longest = 1; var run = 1;
            for (var i = 1; i < parsed.Count; i++)
            {
                if ((parsed[i] - parsed[i - 1]).Days == 1) { run++; if (run > longest) longest = run; }
                else run = 1;
            }
            var cur = 0;
            var cursor = TimeZoneInfo.ConvertTime(now, tz).Date;
            if (!days.Contains(cursor.ToString("yyyy-MM-dd", CultureInfo.InvariantCulture))) cursor = cursor.AddDays(-1);
            while (days.Contains(cursor.ToString("yyyy-MM-dd", CultureInfo.InvariantCulture))) { cur++; cursor = cursor.AddDays(-1); }
            return (cur, longest);
        }

        private sealed record BucketAcc(string Id, string Label, DateTimeOffset Start)
        {
            public long Total, Fresh, Cached, Cw, Out, Reason; public double Usd; public int Count; public bool HasUnpriced;
        }
        private sealed record ModelAcc(ProviderId Provider, string ModelId)
        {
            public long Total, Fresh, Cached, Cw, Out, Reason; public double Usd, Saved; public int Count; public bool IsPriced;
            public string? Source; public double? InRate, OutRate, CrRate;
        }
        private sealed record ProjectAcc(string Id, string Name, bool IsUnclassified, bool IsGrouped)
        {
            public readonly HashSet<string> Paths = new(StringComparer.OrdinalIgnoreCase);
            public readonly HashSet<string> Sessions = new(StringComparer.Ordinal);
            public readonly HashSet<string> Days = new(StringComparer.Ordinal);
            public long Total, Fresh, Cached, Cw, Out, Reason; public double Usd; public int Count, Turns, Compactions, UnpricedEvents;
        }
        private sealed class SessionAcc(ProviderId p, string sid, string pk, string pn, string? pp, DateTimeOffset ts)
        {
            public readonly ProviderId Provider = p; public readonly string SessionId = sid;
            public readonly string ProjKey = pk; public readonly string ProjName = pn; public readonly string? ProjPath = pp;
            public DateTimeOffset First = ts, Last = ts;
            public long Total, Fresh, Cached, Cw, Out, Reason, Unpriced; public double Usd, Saved, TtftSum, TpsSum;
            public int Count, Turns, Compactions, TtftCnt, TpsCnt;
            public readonly Dictionary<string, long> ModelToks = new(StringComparer.Ordinal);
        }
        private sealed record EffortAcc(ProviderId Provider, string ModelId, string Effort)
        {
            public readonly HashSet<string> Projects = new(StringComparer.Ordinal);
            public readonly Dictionary<string, long> SessionToks = new(StringComparer.Ordinal);
            public long Total, Fresh, Cached, Out, Reason; public double Usd;
        }
    }
}
