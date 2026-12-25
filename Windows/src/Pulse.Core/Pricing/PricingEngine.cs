using System.Globalization;
using System.Reflection;
using System.Text.Json;
using System.Text.Json.Serialization;
using Pulse.Core.Abstractions;
using Pulse.Core.Domain;

namespace Pulse.Core.Pricing;

public sealed record PricedTokenResult(
    bool IsPriced,
    double EstimatedUsd,
    double CacheSavingsUsd,
    string? Source,
    string? EffectiveDate,
    double? InputRatePerMTok,
    double? OutputRatePerMTok,
    double? CacheReadRatePerMTok,
    bool UsedLongContextTier,
    bool UsedOffPeakDiscount)
{
    public static readonly PricedTokenResult Unpriced = new(false, 0, 0, null, null, null, null, null, false, false);
}

internal sealed record PricingCatalogFile(
    [property: JsonPropertyName("schemaVersion")] int SchemaVersion,
    [property: JsonPropertyName("updatedAt")] string UpdatedAt,
    [property: JsonPropertyName("units")] string Units,
    [property: JsonPropertyName("rules")] List<PricingRule> Rules);

public sealed class PricingEngine
{
    private readonly List<PricingRule> _builtInRules;
    private readonly Dictionary<string, List<PricingRule>> _builtInIndex;
    private Dictionary<string, PricingRule> _openRouterIndex = new(StringComparer.OrdinalIgnoreCase);

    public IReadOnlyList<PricingRule> BuiltInRules => _builtInRules;
    public IReadOnlyList<PricingRule> OpenRouterRules { get; private set; } = [];
    public IReadOnlyList<CustomPricingRecord> CustomRules { get; set; } = [];

    private static readonly TimeZoneInfo BeijingTz = TimeZoneInfo.CreateCustomTimeZone("PulseBJT", TimeSpan.FromHours(8), "Beijing", "Beijing");
    private static readonly DateTimeOffset WeekendOffPeakEffectiveUtc = DateTimeOffset.FromUnixTimeSeconds(1_787_414_400); // 2026-08-22T16:00:00Z

    public PricingEngine(
        IEnumerable<PricingRule>? builtInRules = null,
        IEnumerable<CustomPricingRecord>? customRules = null,
        IEnumerable<PricingRule>? openRouterRules = null)
    {
        _builtInRules = builtInRules?.ToList() ?? [];
        CustomRules = customRules?.ToList() ?? [];
        _builtInIndex = new Dictionary<string, List<PricingRule>>(StringComparer.OrdinalIgnoreCase);
        foreach (var rule in _builtInRules)
        {
            AddToIndex(_builtInIndex, rule.Model, rule);
            if (rule.Aliases is not null)
            {
                foreach (var alias in rule.Aliases)
                    AddToIndex(_builtInIndex, alias, rule);
            }
        }
        SetOpenRouterRules(openRouterRules ?? []);
    }

    private static void AddToIndex(Dictionary<string, List<PricingRule>> idx, string key, PricingRule rule)
    {
        var k = key.Trim().ToLowerInvariant();
        if (string.IsNullOrEmpty(k)) return;
        if (!idx.TryGetValue(k, out var list)) idx[k] = list = [];
        list.Add(rule);
    }

    public void SetOpenRouterRules(IEnumerable<PricingRule> rules)
    {
        var list = rules.ToList();
        OpenRouterRules = list;
        var idx = new Dictionary<string, PricingRule>(StringComparer.OrdinalIgnoreCase);
        // Variants like ":batch" repeat the standard entry's canonical name at another price; match them only by full id.
        foreach (var r in list.Where(x => x.Model.Contains(':', StringComparison.Ordinal)))
            idx[r.Model.Trim().ToLowerInvariant()] = r;

        foreach (var r in list.Where(x => !x.Model.Contains(':', StringComparison.Ordinal)))
        {
            var names = new List<string> { r.Model };
            if (r.Aliases is not null) names.AddRange(r.Aliases);
            foreach (var raw in names)
            {
                var full = raw.Trim().ToLowerInvariant();
                if (string.IsNullOrEmpty(full)) continue;
                idx[full] = r;
                if (full.StartsWith('~')) continue;
                var slash = full.LastIndexOf('/');
                if (slash < 0 || slash >= full.Length - 1) continue;
                var shortName = full[(slash + 1)..];
                idx.TryAdd(shortName, r);
                idx.TryAdd(ReplaceDigitDotDigit(shortName), r);
            }
        }
        _openRouterIndex = idx;
    }

    public static PricingEngine LoadDefault(string? contractsOverridePath = null)
    {
        List<PricingRule> builtIn = [];
        var loaded = false;

        if (!string.IsNullOrEmpty(contractsOverridePath) && File.Exists(contractsOverridePath))
        {
            try
            {
                var file = JsonSerializer.Deserialize<PricingCatalogFile>(File.ReadAllBytes(contractsOverridePath));
                if (file?.Rules is { Count: > 0 })
                {
                    builtIn = file.Rules;
                    loaded = true;
                }
            }
            catch { }
        }

        if (!loaded)
        {
            var asm = Assembly.GetExecutingAssembly();
            using var s = asm.GetManifestResourceStream("Pulse.Core.Contracts.pricing-overrides.json");
            if (s is not null)
            {
                try
                {
                    var file = JsonSerializer.Deserialize<PricingCatalogFile>(s);
                    if (file?.Rules is { Count: > 0 })
                    {
                        builtIn = file.Rules;
                        loaded = true;
                    }
                }
                catch { }
            }
        }

        if (!loaded)
        {
            builtIn =
            [
                new("gpt-6.3-astra", ["gpt-6.3 astra"], 8.0, 40.0, 0.4, 10.0, null, null, 272_000, 2.0, 1.5, null, "2026-12-13", null, "Embedded fallback"),
                new("gpt-6.2-sol", ["gpt-6.2 sol"], 2.0, 10.0, 0.1, 2.5, null, null, 272_000, 2.0, 1.5, null, "2026-11-18", null, "Embedded fallback"),
                new("gpt-6.1-terra", null, 1.0, 5.0, 0.05, 1.25, null, null, 272_000, 2.0, 1.5, null, "2026-10-15", null, "Embedded fallback"),
                new("gemini-helium", ["gemini-4-helium"], 1.5, 7.5, 0.075, 0.0, null, null, null, null, null, null, "2026-10-01", null, "Embedded fallback")
            ];
        }

        var openRouter = LoadCachedOpenRouterRules();
        return new PricingEngine(builtIn, [], openRouter);
    }

    public static IReadOnlyList<PricingRule> LoadCachedOpenRouterRules()
    {
        var path = PulseDataPaths.OpenRouterCachePath();
        if (!File.Exists(path)) return [];
        try
        {
            var bytes = File.ReadAllBytes(path);
            // Support both v2 PricingCatalogFile and legacy v1 List<PricingRule>.
            using var doc = JsonDocument.Parse(bytes);
            if (doc.RootElement.ValueKind == JsonValueKind.Object)
            {
                var catalog = JsonSerializer.Deserialize<PricingCatalogFile>(bytes);
                if (catalog?.Rules is null) return [];
                return catalog.SchemaVersion < 2 ? UpgradeLegacyCacheRates(catalog.Rules) : catalog.Rules;
            }
            var legacy = JsonSerializer.Deserialize<List<PricingRule>>(bytes) ?? [];
            return UpgradeLegacyCacheRates(legacy);
        }
        catch { return []; }
    }

    private static IReadOnlyList<PricingRule> UpgradeLegacyCacheRates(IReadOnlyList<PricingRule> rules) =>
        rules.Select(r =>
            r.InputPerMTok > 0 && (r.CacheReadPerMTok == 0 || r.CacheWritePerMTok == 0)
                ? r with
                {
                    CacheReadPerMTok = r.CacheReadPerMTok == 0 ? r.InputPerMTok : r.CacheReadPerMTok,
                    CacheWritePerMTok = r.CacheWritePerMTok == 0 ? r.InputPerMTok : r.CacheWritePerMTok
                }
                : r).ToList();

    public static DateTimeOffset? OpenRouterCacheUpdatedAt()
    {
        var path = PulseDataPaths.OpenRouterCachePath();
        return File.Exists(path) ? new DateTimeOffset(File.GetLastWriteTimeUtc(path), TimeSpan.Zero) : null;
    }

    public static bool IsOpenRouterCacheFresh(double maxAgeSeconds = 86_400)
    {
        var updated = OpenRouterCacheUpdatedAt();
        return updated.HasValue && (DateTimeOffset.UtcNow - updated.Value).TotalSeconds < maxAgeSeconds;
    }

    public static void SaveOpenRouterRules(IReadOnlyList<PricingRule> rules)
    {
        var path = PulseDataPaths.OpenRouterCachePath();
        Directory.CreateDirectory(Path.GetDirectoryName(path)!);
        var catalog = new PricingCatalogFile(2, DateTimeOffset.UtcNow.ToString("yyyy-MM-dd", CultureInfo.InvariantCulture), "usd_per_million_tokens", rules.ToList());
        var tmp = path + ".tmp";
        File.WriteAllBytes(tmp, JsonSerializer.SerializeToUtf8Bytes(catalog));
        File.Move(tmp, path, true);
    }

    public static IReadOnlyList<PricingRule> ParseOpenRouterModelsJson(byte[] json)
    {
        var outList = new List<PricingRule>();
        try
        {
            using var doc = JsonDocument.Parse(json);
            if (!doc.RootElement.TryGetProperty("data", out var arr) || arr.ValueKind != JsonValueKind.Array)
                return outList;
            foreach (var item in arr.EnumerateArray())
            {
                if (!item.TryGetProperty("id", out var idEl) || idEl.ValueKind != JsonValueKind.String) continue;
                var id = idEl.GetString()!;
                if (!item.TryGetProperty("pricing", out var pr) || pr.ValueKind != JsonValueKind.Object) continue;
                var promptOpt = ParseNullableDouble(pr, "prompt");
                var compOpt = ParseNullableDouble(pr, "completion");
                if (!promptOpt.HasValue || !compOpt.HasValue) continue;
                var prompt = promptOpt.Value * 1_000_000.0;
                var comp = compOpt.Value * 1_000_000.0;
                if (!double.IsFinite(prompt) || !double.IsFinite(comp) || prompt < 0 || comp < 0) continue;
                // Missing cache price means no discount — cached tokens cost the same as regular input.
                var cReadOpt = ParseNullableDouble(pr, "input_cache_read");
                var cWriteOpt = ParseNullableDouble(pr, "input_cache_write");
                var cRead = cReadOpt.HasValue && double.IsFinite(cReadOpt.Value) && cReadOpt.Value >= 0 ? cReadOpt.Value * 1_000_000.0 : prompt;
                var cWrite = cWriteOpt.HasValue && double.IsFinite(cWriteOpt.Value) && cWriteOpt.Value >= 0 ? cWriteOpt.Value * 1_000_000.0 : prompt;
                var aliases = new List<string>();
                if (item.TryGetProperty("canonical_slug", out var slug) && slug.ValueKind == JsonValueKind.String)
                {
                    var s = slug.GetString();
                    if (!string.IsNullOrEmpty(s) && s != id) aliases.Add(s);
                }
                outList.Add(new PricingRule(id, aliases, prompt, comp, cRead, cWrite, null, null, null, null, null, null, "2026-01-01", null, "OpenRouter API"));
            }
        }
        catch { }
        return outList;
    }

    private static double? ParseNullableDouble(JsonElement obj, string prop)
    {
        if (!obj.TryGetProperty(prop, out var el) || el.ValueKind == JsonValueKind.Null) return null;
        if (el.ValueKind == JsonValueKind.Number) return el.GetDouble();
        if (el.ValueKind == JsonValueKind.String && double.TryParse(el.GetString(), NumberStyles.Float, CultureInfo.InvariantCulture, out var d)) return d;
        return null;
    }

    /// <summary>Exact macOS PricingEngine.normalizedCandidates(for:) port.</summary>
    public static IReadOnlyList<string> NormalizedCandidates(string modelId)
    {
        var seen = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        var result = new List<string>();
        void Add(string s)
        {
            var k = s.Trim().ToLowerInvariant();
            if (!string.IsNullOrEmpty(k) && seen.Add(k)) result.Add(k);
        }

        var raw = modelId.Trim().ToLowerInvariant();
        Add(raw);

        var slashIdx = raw.LastIndexOf('/');
        var baseName = slashIdx >= 0 && slashIdx < raw.Length - 1 ? raw[(slashIdx + 1)..] : raw;
        Add(baseName);

        string[] protectedTiers = ["-batch", "-flex", "-priority"];
        var isProtected = protectedTiers.Any(t => baseName.EndsWith(t, StringComparison.Ordinal));
        var stripped = baseName;
        if (!isProtected)
        {
            string[] suffixes =
            [
                "-tiered-xhigh", "-tiered-high", "-tiered-medium", "-tiered-low", "-tiered-minimal",
                "-xhigh", "-high", "-medium", "-low", "-minimal", "-wm"
            ];
            foreach (var suf in suffixes)
            {
                if (stripped.EndsWith(suf, StringComparison.Ordinal))
                {
                    stripped = stripped[..^suf.Length];
                    Add(stripped);
                    break;
                }
            }
        }

        Add(ReplaceDigitDotDigit(baseName));
        Add(ReplaceDigitDotDigit(stripped));
        return result;
    }

    private static string ReplaceDigitDotDigit(string input)
    {
        var chars = input.ToCharArray();
        for (var i = 1; i < chars.Length - 1; i++)
        {
            if (chars[i] == '.' && char.IsAsciiDigit(chars[i - 1]) && char.IsAsciiDigit(chars[i + 1]))
                chars[i] = '-';
        }
        return new string(chars);
    }

    internal readonly record struct DatedRule(PricingRule Rule, DateTimeOffset Start, DateTimeOffset End);

    private static DateTimeOffset? ParseDayStart(string day, TimeZoneInfo tz)
    {
        if (!DateTime.TryParseExact(day, "yyyy-MM-dd", CultureInfo.InvariantCulture, DateTimeStyles.None, out var dt))
            return null;
        return PulseDateHelpers.LocalMidnight(dt, tz);
    }

    internal static PricingRule? PickRule(IReadOnlyList<DatedRule> rules, DateTimeOffset at)
    {
        for (var i = 0; i < rules.Count; i++)
        {
            if (at >= rules[i].Start && at < rules[i].End) return rules[i].Rule;
        }
        return null;
    }

    internal List<DatedRule> DatedRulesFor(string modelId, ProviderId? provider)
    {
        var candidates = NormalizedCandidates(modelId);
        var outList = new List<DatedRule>();

        // 1. Custom rules (effective-dated, newest effective date / update wins).
        var usable = CustomRules.Where(r => !r.Provider.HasValue || !provider.HasValue || r.Provider.Value == provider.Value).ToList();
        foreach (var c in candidates)
        {
            var matches = usable
                .Where(r => string.Equals(r.ModelPattern.Trim(), c, StringComparison.OrdinalIgnoreCase))
                .OrderByDescending(r => r.EffectiveDate, StringComparer.Ordinal)
                .ThenByDescending(r => r.UpdatedAt)
                .ToList();
            foreach (var m in matches)
            {
                var start = ParseDayStart(m.EffectiveDate, TimeZoneInfo.Local) ?? DateTimeOffset.MinValue;
                outList.Add(new DatedRule(new PricingRule(
                    m.ModelPattern, null, m.InputPerMTok, m.OutputPerMTok,
                    m.CacheReadPerMTok, m.CacheWritePerMTok, null, null, null, null, null, null,
                    m.EffectiveDate, null, string.IsNullOrWhiteSpace(m.SourceNote) ? "自定义价格" : m.SourceNote),
                    start, DateTimeOffset.MaxValue));
            }
        }

        // 2. Built-in UTC effective-dated rules (oldest open-ended rule also covers usage before its start date).
        foreach (var c in candidates)
        {
            if (!_builtInIndex.TryGetValue(c, out var list) || list.Count == 0) continue;
            var newestFirst = list.OrderByDescending(r => r.EffectiveDate, StringComparer.Ordinal).ToList();
            foreach (var r in newestFirst)
            {
                var s = ParseDayStart(r.EffectiveDate, TimeZoneInfo.Utc) ?? DateTimeOffset.MinValue;
                var e = r.EndDate is not null && ParseDayStart(r.EndDate, TimeZoneInfo.Utc) is { } endDay
                    ? endDay.AddDays(1)
                    : DateTimeOffset.MaxValue;
                outList.Add(new DatedRule(r, s, e));
            }
            var fallback = newestFirst.LastOrDefault(r => r.EndDate is null);
            if (fallback is not null)
            {
                outList.Add(new DatedRule(fallback, DateTimeOffset.MinValue, DateTimeOffset.MaxValue));
                return outList;
            }
            break;
        }

        // 3. OpenRouter catalog (lowest precedence).
        foreach (var c in candidates)
        {
            if (_openRouterIndex.TryGetValue(c, out var orRule))
            {
                outList.Add(new DatedRule(orRule, DateTimeOffset.MinValue, DateTimeOffset.MaxValue));
                break;
            }
        }
        return outList;
    }

    /// <summary>Whether a price for the model was published. A model with only the user's own price may be an internal one that nobody can choose.</summary>
    internal bool HasPublishedPrice(string modelId) =>
        NormalizedCandidates(modelId).Any(c => (_builtInIndex.TryGetValue(c, out var rules) && rules.Count > 0) || _openRouterIndex.ContainsKey(c));

    public PricingRule? ResolveRule(string modelId, ProviderId? provider, DateTimeOffset at) =>
        PickRule(DatedRulesFor(modelId, provider), at);

    public (IReadOnlyList<string> Known, IReadOnlyList<string> Catalog) PricedModels(DateTimeOffset at)
    {
        var seen = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        var known = new List<string>();
        foreach (var r in _builtInRules)
        {
            if (seen.Add(r.Model) && ResolveRule(r.Model, null, at) is not null)
                known.Add(r.Model);
        }
        var catalog = OpenRouterRules
            .Select(r => r.Model)
            .Where(m => seen.Add(m))
            .OrderBy(m => m, StringComparer.OrdinalIgnoreCase)
            .ToList();
        return (known, catalog);
    }

    public IReadOnlyList<string> SuggestedTargets(IReadOnlyList<ModelSummary> used, DateTimeOffset at, int limit = 8)
    {
        var outList = new List<string>();
        void Add(string name) { if (outList.Count < limit && !outList.Contains(name, StringComparer.OrdinalIgnoreCase)) outList.Add(name); }
        foreach (var m in used.OrderByDescending(x => x.EstimatedUsd).ThenByDescending(x => x.ModelId, StringComparer.Ordinal))
        {
            if (outList.Count >= limit / 2) break;
            var r = ResolveRule(m.ModelId, m.Provider, at);
            if (r is not null) Add(r.Model);
        }
        var (known, _) = PricedModels(at);
        var current = known.Select(m => ResolveRule(m, null, at)).Where(r => r is not null).Select(r => r!).ToList();
        foreach (var company in new[] { ModelCompany.OpenAI, ModelCompany.Anthropic, ModelCompany.Google, ModelCompany.DeepSeek })
        {
            var newest = current
                .Where(r => ModelCompanyExtensions.Classify(r.Model, null) == company)
                .OrderByDescending(r => r.EffectiveDate, StringComparer.Ordinal)
                .ThenByDescending(r => r.InputPerMTok)
                .FirstOrDefault();
            if (newest is not null) Add(newest.Model);
        }
        return outList;
    }

    public static bool IsDeepSeekOffPeak(DateTimeOffset at)
    {
        var utc = at.ToUniversalTime();
        // From 2026-08-22T16:00:00Z (Beijing 2026-08-23 00:00), Beijing Sat/Sun are off-peak all day.
        if (utc >= WeekendOffPeakEffectiveUtc)
        {
            var bjt = TimeZoneInfo.ConvertTime(utc, BeijingTz);
            if (bjt.DayOfWeek is DayOfWeek.Saturday or DayOfWeek.Sunday)
                return true;
        }
        var hour = utc.Hour;
        var inPeak1 = hour >= 1 && hour < 4;
        var inPeak2 = hour >= 6 && hour < 10;
        return !(inPeak1 || inPeak2);
    }

    public PricedTokenResult EstimateCost(UsageEvent ev) =>
        EstimateCost(ev, ResolveRule(ev.ModelId, ev.Provider, ev.Timestamp), asListed: false);

    public static PricedTokenResult EstimateCost(UsageEvent ev, PricingRule? rule, bool asListed = false)
    {
        if (rule is null) return PricedTokenResult.Unpriced;

        var freshInput = Math.Max(0, ev.InputTokens - ev.CachedInputTokens - ev.CacheWriteTokens);
        var cacheRead = Math.Max(0, Math.Min(ev.CachedInputTokens, ev.InputTokens));
        var cacheWrite5m = Math.Max(0, ev.CacheWriteTokens - ev.CacheWrite1hTokens);
        var cacheWrite1h = Math.Max(0, ev.CacheWrite1hTokens);
        var output = ev.GeneratedTokens;

        double inputMult = 1.0, outputMult = 1.0;
        var usedLong = false;
        var usedOffPeak = false;

        if (rule.LongContextThresholdInputTokens.HasValue && ev.InputTokens > rule.LongContextThresholdInputTokens.Value)
        {
            inputMult = rule.LongContextInputMultiplier ?? 2.0;
            outputMult = rule.LongContextOutputMultiplier ?? 1.5;
            usedLong = true;
        }
        if (rule.DeepSeekPeakOffPeak == true && IsDeepSeekOffPeak(ev.Timestamp))
        {
            inputMult *= 0.5;
            outputMult *= 0.5;
            usedOffPeak = true;
        }
        if (!asListed && ev.Provider == ProviderId.Codex && !string.IsNullOrEmpty(ev.ServiceTier))
        {
            var st = ev.ServiceTier.Trim().ToLowerInvariant();
            if (st == "ultrafast") { inputMult *= 6.0; outputMult *= 6.0; }
            else if (st is "priority" or "fast") { inputMult *= 2.0; outputMult *= 2.0; }
        }

        var rate5m = rule.CacheWrite5mPerMTok ?? rule.CacheWritePerMTok;
        var isAnthropic1h = asListed
            ? ModelCompanyExtensions.Classify(rule.Model, null) == ModelCompany.Anthropic
            : ev.Provider == ProviderId.Claude;
        var rate1h = rule.CacheWrite1hPerMTok ?? (isAnthropic1h ? rule.InputPerMTok * 2.0 : rule.CacheWritePerMTok);

        var cost = Math.Max(0, (
            freshInput * rule.InputPerMTok * inputMult +
            cacheRead * rule.CacheReadPerMTok * inputMult +
            cacheWrite5m * rate5m * inputMult +
            cacheWrite1h * rate1h * inputMult +
            output * rule.OutputPerMTok * outputMult
        ) / 1_000_000.0);

        var cacheSavings = cacheRead * Math.Max(0, (rule.InputPerMTok - rule.CacheReadPerMTok) * inputMult) / 1_000_000.0;

        return new PricedTokenResult(
            true, cost, cacheSavings, rule.Source, rule.EffectiveDate,
            rule.InputPerMTok * inputMult, rule.OutputPerMTok * outputMult, rule.CacheReadPerMTok * inputMult,
            usedLong, usedOffPeak);
    }
}

/// <summary>Per-batch rule cache so scanning thousands of events looks up each (provider, model) once.</summary>
public sealed class PriceBook
{
    private readonly PricingEngine _engine;
    private readonly Dictionary<(ProviderId, string), List<PricingEngine.DatedRule>> _cache = new();

    public PriceBook(PricingEngine engine) => _engine = engine;

    public PricedTokenResult Price(UsageEvent ev)
    {
        var key = (ev.Provider, ev.ModelId);
        if (!_cache.TryGetValue(key, out var dated))
        {
            dated = _engine.DatedRulesFor(ev.ModelId, ev.Provider);
            _cache[key] = dated;
        }
        return PricingEngine.EstimateCost(ev, PricingEngine.PickRule(dated, ev.Timestamp), asListed: false);
    }

    public double LongContextSurcharge(UsageEvent ev, PricedTokenResult price)
    {
        if (!price.UsedLongContextTier) return 0;
        if (!_cache.TryGetValue((ev.Provider, ev.ModelId), out var dated)) return 0;
        var rule = PricingEngine.PickRule(dated, ev.Timestamp);
        if (rule is null) return 0;
        var plain = rule with { LongContextThresholdInputTokens = null };
        return price.EstimatedUsd - PricingEngine.EstimateCost(ev, plain, asListed: false).EstimatedUsd;
    }
}

public static class LiveExchangeRateStore
{
    public static Dictionary<CurrencyCode, double> LoadCachedRates()
    {
        var path = PulseDataPaths.FxRatesCachePath();
        if (!File.Exists(path)) return DefaultRates();
        try
        {
            var raw = JsonSerializer.Deserialize<Dictionary<string, double>>(File.ReadAllBytes(path));
            if (raw is null || raw.Count == 0) return DefaultRates();
            var outMap = DefaultRates();
            foreach (var c in CurrencyCodeExtensions.All)
            {
                if (raw.TryGetValue(c.ToString(), out var v) && v > 0)
                    outMap[c] = v;
            }
            outMap[CurrencyCode.USD] = 1.0;
            return outMap;
        }
        catch { return DefaultRates(); }
    }

    public static Dictionary<CurrencyCode, double> DefaultRates() =>
        CurrencyCodeExtensions.All.ToDictionary(c => c, c => c.DefaultRateFromUsd());

    public static bool IsCacheFresh(double maxAgeSeconds = 86_400)
    {
        var path = PulseDataPaths.FxRatesCachePath();
        if (!File.Exists(path)) return false;
        return (DateTimeOffset.UtcNow - new DateTimeOffset(File.GetLastWriteTimeUtc(path), TimeSpan.Zero)).TotalSeconds < maxAgeSeconds;
    }

    public static Dictionary<CurrencyCode, double>? ParseAndSave(byte[] json)
    {
        try
        {
            using var doc = JsonDocument.Parse(json);
            if (!doc.RootElement.TryGetProperty("rates", out var rates) || rates.ValueKind != JsonValueKind.Object)
                return null;
            var outMap = DefaultRates();
            var toSave = new Dictionary<string, double>();
            foreach (var c in CurrencyCodeExtensions.All)
            {
                if (rates.TryGetProperty(c.ToString(), out var el) && el.ValueKind == JsonValueKind.Number && el.GetDouble() > 0)
                {
                    outMap[c] = el.GetDouble();
                    toSave[c.ToString()] = el.GetDouble();
                }
            }
            outMap[CurrencyCode.USD] = 1.0;
            toSave["USD"] = 1.0;
            var path = PulseDataPaths.FxRatesCachePath();
            Directory.CreateDirectory(Path.GetDirectoryName(path)!);
            var tmp = path + ".tmp";
            File.WriteAllBytes(tmp, JsonSerializer.SerializeToUtf8Bytes(toSave));
            File.Move(tmp, path, true);
            return outMap;
        }
        catch { return null; }
    }
}
