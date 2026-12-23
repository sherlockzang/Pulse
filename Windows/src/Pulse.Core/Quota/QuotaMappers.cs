using System.Globalization;
using System.Text.Json;
using Pulse.Core.Domain;

namespace Pulse.Core.Quota;

/// <summary>Strictly validated, read-only Codex reset card summary. Never retains grant/credit IDs.</summary>
public sealed record CodexResetCards(int Count, IReadOnlyList<DateTimeOffset> Dates)
{
    public static CodexResetCards? Parse(JsonElement obj)
    {
        if (obj.ValueKind != JsonValueKind.Object) return null;
        if (!obj.TryGetProperty("available_count", out var acEl) || acEl.ValueKind != JsonValueKind.Number)
            return null;
        if (!acEl.TryGetDouble(out var d) || !double.IsFinite(d) || d < 0 || d >= int.MaxValue || Math.Floor(d) != d)
            return null;
        var count = (int)d;

        var dates = new List<DateTimeOffset>();
        if (obj.TryGetProperty("credits", out var credits) && credits.ValueKind == JsonValueKind.Array)
        {
            foreach (var item in credits.EnumerateArray())
            {
                if (item.ValueKind != JsonValueKind.Object) continue;
                if (item.TryGetProperty("status", out var st) && st.ValueKind == JsonValueKind.String)
                {
                    var s = st.GetString()?.Trim().ToLowerInvariant();
                    if (!string.IsNullOrEmpty(s) && s != "available") continue;
                }
                if (item.TryGetProperty("expires_at", out var exp))
                {
                    var dt = ParseEpochOrIso(exp);
                    if (dt.HasValue) dates.Add(dt.Value);
                }
            }
        }
        dates.Sort();
        if (dates.Count > count) dates.Clear(); // Conflicting list — never show ambiguous expiry
        return new CodexResetCards(count, dates);
    }

    internal static DateTimeOffset? ParseEpochOrIso(JsonElement el)
    {
        if (el.ValueKind == JsonValueKind.Number && el.TryGetDouble(out var num) && double.IsFinite(num))
        {
            var sec = num >= 1e12 ? num / 1000.0 : num;
            if (sec > 86_400 && sec < 253_402_300_800)
                return DateTimeOffset.FromUnixTimeSeconds((long)sec);
            return null;
        }
        if (el.ValueKind == JsonValueKind.String)
        {
            var s = el.GetString();
            var dt = PulseDateHelpers.ParseIso8601(s);
            if (dt.HasValue && dt.Value.ToUnixTimeSeconds() > 86_400) return dt;
        }
        return null;
    }
}

public static class CodexQuotaMapper
{
    public static string MapPlanName(string? raw) => raw?.Trim().ToLowerInvariant() switch
    {
        "prolite" => "Pro 100",
        "pro" => "Pro 200",
        "promax" => "Pro 500",
        "self_serve_business_prolite" => "Business Premium",
        "plus" => "Plus",
        "free" => "Free",
        _ => raw ?? ""
    };

    public static IReadOnlyList<QuotaWindowSnapshot> FromRolloutRateLimits(
        JsonElement rl, string accountHash, DateTimeOffset capturedAt)
    {
        var poolId = GetString(rl, "limit_id") ?? "codex";
        var isPrimaryPool = poolId == "codex";
        var poolName = isPrimaryPool ? "Codex" : (GetString(rl, "limit_name") ?? poolId);
        var plan = MapPlanName(GetString(rl, "plan_type"));
        if (string.IsNullOrEmpty(plan)) plan = null;

        CodexResetCards? resets = null;
        if (isPrimaryPool && rl.TryGetProperty("rate_limit_reset_credits", out var rcEl))
            resets = CodexResetCards.Parse(rcEl);

        var (credRem, credUsd) = ParseCredits(rl);
        var outList = new List<QuotaWindowSnapshot>();

        if (rl.TryGetProperty("primary", out var pri) && pri.ValueKind == JsonValueKind.Object)
            AddWindow(outList, pri, "session", "5 小时", 300, isPrimaryPool ? resets : null, credRem, credUsd);
        if (rl.TryGetProperty("secondary", out var sec) && sec.ValueKind == JsonValueKind.Object)
            AddWindow(outList, sec, "weekly", "周额度", 10_080, null, null, null);

        return outList;

        void AddWindow(List<QuotaWindowSnapshot> dst, JsonElement wObj, string wid, string wlabel, int defaultMin,
            CodexResetCards? rc, double? cr, double? crUsd)
        {
            var used = GetNullableDouble(wObj, "used_percent");
            if (!used.HasValue) return;
            var rem = Math.Clamp(100.0 - used.Value, 0, 100);
            var winMin = (int?)(GetNullableDouble(wObj, "window_minutes") ?? defaultMin);
            var resetAt = wObj.TryGetProperty("resets_at", out var rEl) ? CodexResetCards.ParseEpochOrIso(rEl) : null;
            dst.Add(new QuotaWindowSnapshot(
                ProviderId.Codex, accountHash, poolId, poolName, wid, wlabel, winMin,
                rem, Math.Clamp(used.Value, 0, 100), resetAt, plan, cr, crUsd,
                rc?.Count, rc?.Dates.FirstOrDefault() == default ? null : rc?.Dates.FirstOrDefault(),
                "codex_local_log", capturedAt,
                BillingKind: cr.HasValue ? "flex_credit" : null,
                ResetExpirations: rc?.Dates));
        }
    }

    public static (IReadOnlyList<QuotaWindowSnapshot> Windows, CodexResetCards? EmbeddedResets) FromWhamUsage(
        byte[] json, IReadOnlyDictionary<string, string>? headers, string accountHash, DateTimeOffset capturedAt,
        CodexResetCards? detailResets = null)
    {
        var outList = new List<QuotaWindowSnapshot>();
        CodexResetCards? embedded = null;
        try
        {
            using var doc = JsonDocument.Parse(json);
            var root = doc.RootElement;
            if (root.ValueKind != JsonValueKind.Object) return (outList, null);

            var plan = MapPlanName(GetString(root, "plan_type"));
            if (string.IsNullOrEmpty(plan)) plan = null;

            if (root.TryGetProperty("rate_limit_reset_credits", out var rcEl))
                embedded = CodexResetCards.Parse(rcEl);

            var resetCount = embedded?.Count ?? detailResets?.Count;
            IReadOnlyList<DateTimeOffset> mergedDates = embedded?.Dates ?? [];
            if (detailResets is not null && resetCount.HasValue && detailResets.Count == resetCount.Value
                && detailResets.Dates.Count >= (embedded?.Dates.Count ?? 0))
            {
                mergedDates = detailResets.Dates;
            }
            DateTimeOffset? nextExpiry = mergedDates.Count > 0 ? mergedDates[0] : null;

            var (credRem, credUsd) = ParseCredits(root);
            if (!credRem.HasValue && headers is not null && TryHeaderDouble(headers, "x-codex-credits-balance", out var hBal) && hBal > 0)
            {
                credRem = hBal;
                credUsd = Math.Floor(hBal) * 0.04;
            }
            if (!credRem.HasValue && headers is not null && TryHeaderDouble(headers, "x-codex-credits-remaining", out var hRem) && hRem > 0)
            {
                credRem = hRem;
                credUsd = Math.Floor(hRem) * 0.04;
            }

            if (root.TryGetProperty("rate_limit", out var rl) && rl.ValueKind == JsonValueKind.Object)
            {
                AddWhamWindow(rl, "primary_window", "codex", "Codex", "session", "5 小时", 300, resetCount, nextExpiry, mergedDates, credRem, credUsd, plan);
                AddWhamWindow(rl, "secondary_window", "codex", "Codex", "weekly", "周额度", 10_080, null, null, null, null, null, plan);
            }

            if (root.TryGetProperty("additional_rate_limits", out var addArr) && addArr.ValueKind == JsonValueKind.Array)
            {
                foreach (var item in addArr.EnumerateArray())
                {
                    if (item.ValueKind != JsonValueKind.Object) continue;
                    var rawId = GetString(item, "limit_name") ?? GetString(item, "metered_feature") ?? "spark";
                    var pId = rawId.Contains("spark", StringComparison.OrdinalIgnoreCase) ? "spark" : rawId.ToLowerInvariant().Replace(' ', '-');
                    var pName = GetString(item, "limit_name") ?? rawId;
                    if (!item.TryGetProperty("rate_limit", out var subRl) || subRl.ValueKind != JsonValueKind.Object) continue;
                    AddWhamWindow(subRl, "primary_window", pId, pName, "session", "5 小时", 300, null, null, null, null, null, plan);
                    AddWhamWindow(subRl, "secondary_window", pId, pName, "weekly", "周额度", 10_080, null, null, null, null, null, plan);
                }
            }

            // Header fallback if body had no rate_limit windows
            if (outList.Count == 0 && headers is not null)
            {
                if (TryHeaderDouble(headers, "x-codex-primary-used-percent", out var hp))
                {
                    outList.Add(new QuotaWindowSnapshot(
                        ProviderId.Codex, accountHash, "codex", "Codex", "session", "5 小时", 300,
                        Math.Clamp(100 - hp, 0, 100), Math.Clamp(hp, 0, 100), null, plan, credRem, credUsd,
                        resetCount, nextExpiry, "codex_wham_api", capturedAt, ResetExpirations: mergedDates));
                }
                if (TryHeaderDouble(headers, "x-codex-secondary-used-percent", out var hs))
                {
                    outList.Add(new QuotaWindowSnapshot(
                        ProviderId.Codex, accountHash, "codex", "Codex", "weekly", "周额度", 10_080,
                        Math.Clamp(100 - hs, 0, 100), Math.Clamp(hs, 0, 100), null, plan, null, null,
                        null, null, "codex_wham_api", capturedAt));
                }
            }
        }
        catch { }

        return (outList, embedded);

        void AddWhamWindow(JsonElement parent, string prop, string poolId, string poolName, string wid, string wlabel, int defMin,
            int? rc, DateTimeOffset? nextExp, IReadOnlyList<DateTimeOffset>? expDates, double? cr, double? crUsd, string? planName)
        {
            if (!parent.TryGetProperty(prop, out var w) || w.ValueKind != JsonValueKind.Object) return;
            var used = GetNullableDouble(w, "used_percent");
            if (!used.HasValue) return;
            var winSec = GetNullableDouble(w, "limit_window_seconds");
            var winMin = winSec.HasValue && winSec.Value > 0 ? (int)Math.Round(winSec.Value / 60.0) : defMin;
            var resetAt = w.TryGetProperty("reset_at", out var rEl) ? CodexResetCards.ParseEpochOrIso(rEl)
                : w.TryGetProperty("resets_at", out var rEl2) ? CodexResetCards.ParseEpochOrIso(rEl2)
                : (GetNullableDouble(w, "reset_after_seconds") is double ras && ras > 0 && ras <= 2_678_400 ? capturedAt.AddSeconds(ras) : null);
            outList.Add(new QuotaWindowSnapshot(
                ProviderId.Codex, accountHash, poolId, poolName, wid, wlabel, winMin,
                Math.Clamp(100.0 - used.Value, 0, 100), Math.Clamp(used.Value, 0, 100), resetAt, planName,
                cr, crUsd, rc, nextExp, "codex_wham_api", capturedAt,
                BillingKind: cr.HasValue ? "flex_credit" : null,
                ResetExpirations: expDates));
        }
    }

    private static (double? CreditsRemaining, double? CreditsUsd) ParseCredits(JsonElement root)
    {
        if (!root.TryGetProperty("credits", out var c) || c.ValueKind != JsonValueKind.Object) return (null, null);
        if (c.TryGetProperty("has_credits", out var hc) && hc.ValueKind == JsonValueKind.False) return (null, null);
        double? bal = null;
        if (c.TryGetProperty("balance", out var bEl))
        {
            if (bEl.ValueKind == JsonValueKind.Number && bEl.TryGetDouble(out var n)) bal = n;
            else if (bEl.ValueKind == JsonValueKind.String && double.TryParse(bEl.GetString(), NumberStyles.Float, CultureInfo.InvariantCulture, out var s)) bal = s;
        }
        if (!bal.HasValue || bal.Value <= 0) return (null, null);
        var floored = Math.Floor(bal.Value);
        var usd = floored * 0.04;
        return (floored, usd);
    }

    private static bool TryHeaderDouble(IReadOnlyDictionary<string, string> headers, string key, out double val)
    {
        val = 0;
        foreach (var kv in headers)
        {
            if (string.Equals(kv.Key, key, StringComparison.OrdinalIgnoreCase))
                return double.TryParse(kv.Value, NumberStyles.Float, CultureInfo.InvariantCulture, out val);
        }
        return false;
    }

    internal static string? GetString(JsonElement obj, string prop) =>
        obj.TryGetProperty(prop, out var el) && el.ValueKind == JsonValueKind.String ? el.GetString() : null;

    internal static double? GetNullableDouble(JsonElement obj, string prop)
    {
        if (!obj.TryGetProperty(prop, out var el)) return null;
        if (el.ValueKind == JsonValueKind.Number && el.TryGetDouble(out var d) && double.IsFinite(d)) return d;
        if (el.ValueKind == JsonValueKind.String && double.TryParse(el.GetString(), NumberStyles.Float, CultureInfo.InvariantCulture, out var s) && double.IsFinite(s)) return s;
        return null;
    }
}

public static class AntigravityQuotaMapper
{
    public static string MapPlanName(string? raw) => raw?.Trim().ToLowerInvariant() switch
    {
        "g1-pro-tier" => "Google AI Pro",
        "g1-ultra-tier" => "Google AI Ultra",
        "g1-ultra-lite-tier" => "Google AI Ultra Lite",
        _ => raw ?? ""
    };

    private static (string PoolId, string PoolName, string WindowId, string WindowLabel, int Minutes)? ClassifyBucket(string rawId, bool allowArgon)
    {
        var id = rawId.Trim().ToLowerInvariant();
        return id switch
        {
            "gemini-5h" => ("gemini", "Gemini", "session", "5 小时", 300),
            "gemini-weekly" => ("gemini", "Gemini", "weekly", "周额度", 10_080),
            "3p-5h" => ("3p", "Claude / GPT", "session", "5 小时", 300),
            "3p-weekly" => ("3p", "Claude / GPT", "weekly", "周额度", 10_080),
            "gemini-argon-wtu-weekly" or "gemini-argon-weekly" when allowArgon => ("argon", "Gemini 4 Argon", "weekly", "周额度", 10_080),
            _ => null
        };
    }

    public static IReadOnlyList<QuotaWindowSnapshot> FromCloudCodeSummaries(
        byte[] json, string? planName, string accountHash, DateTimeOffset capturedAt)
    {
        var outList = new List<QuotaWindowSnapshot>();
        try
        {
            using var doc = JsonDocument.Parse(json);
            var root = doc.RootElement;
            if (!TryFindBuckets(root, out var buckets)) return outList;

            var argonCount = 0;
            foreach (var b in buckets)
            {
                var bid = (CodexQuotaMapper.GetString(b, "bucketId") ?? CodexQuotaMapper.GetString(b, "id") ?? "").ToLowerInvariant();
                if (bid is "gemini-argon-wtu-weekly" or "gemini-argon-weekly") argonCount++;
            }
            var allowArgon = argonCount == 1;

            foreach (var b in buckets)
            {
                if (b.TryGetProperty("disabled", out var dis) && dis.ValueKind == JsonValueKind.True) continue;
                var bid = CodexQuotaMapper.GetString(b, "bucketId") ?? CodexQuotaMapper.GetString(b, "id") ?? "";
                var cls = ClassifyBucket(bid, allowArgon);
                if (cls is null) continue;

                var frac = CodexQuotaMapper.GetNullableDouble(b, "remainingFraction")
                           ?? CodexQuotaMapper.GetNullableDouble(b, "remaining_fraction");
                if (!frac.HasValue || frac.Value < 0 || frac.Value > 1) continue;

                var rem = Math.Clamp(frac.Value * 100.0, 0, 100);
                var used = Math.Clamp(100.0 - rem, 0, 100);
                var resetAt = b.TryGetProperty("resetTime", out var rt) ? CodexResetCards.ParseEpochOrIso(rt)
                    : b.TryGetProperty("reset_time", out var rt2) ? CodexResetCards.ParseEpochOrIso(rt2)
                    : ((CodexQuotaMapper.GetNullableDouble(b, "resetInSeconds") ?? CodexQuotaMapper.GetNullableDouble(b, "reset_in_seconds")) is double ris && ris > 0 && ris <= 2_678_400 ? capturedAt.AddSeconds(ris) : null);
                if (resetAt.HasValue && resetAt.Value.ToUnixTimeSeconds() <= 86_400) resetAt = null;

                outList.Add(new QuotaWindowSnapshot(
                    ProviderId.Antigravity, accountHash, cls.Value.PoolId, cls.Value.PoolName,
                    cls.Value.WindowId, cls.Value.WindowLabel, cls.Value.Minutes,
                    rem, used, resetAt, string.IsNullOrEmpty(planName) ? null : planName,
                    null, null, null, null, "antigravity_cloud_code", capturedAt));
            }
        }
        catch { }

        return outList.OrderBy(w => w.PresentationOrder).ToList();
    }

    public static IReadOnlyList<QuotaWindowSnapshot> FromOfficialCliJson(byte[] json, DateTimeOffset? capturedAt = null)
    {
        var at = capturedAt ?? DateTimeOffset.UtcNow;
        var outList = new List<QuotaWindowSnapshot>();
        try
        {
            using var doc = JsonDocument.Parse(json);
            var root = doc.RootElement;
            var plan = MapPlanName(CodexQuotaMapper.GetString(root, "plan") ?? CodexQuotaMapper.GetString(root, "tier"));
            if (string.IsNullOrEmpty(plan)) plan = null;
            var acct = PulseCrypto.AnonymousHash(CodexQuotaMapper.GetString(root, "email") ?? "antigravity-cli");

            if (TryFindBuckets(root, out var buckets))
            {
                var parsed = FromCloudCodeSummaries(json, plan, acct, at);
                if (parsed.Count > 0)
                {
                    return parsed.Select(w => w with { SourceKind = "antigravity_official_cli" }).ToList();
                }
            }

            // Also handle { "pools": [ { "id": "gemini", "fiveHour": { "remainingPercent": ... }, "weekly": ... } ] }
            if (root.TryGetProperty("pools", out var pools) && pools.ValueKind == JsonValueKind.Array)
            {
                foreach (var p in pools.EnumerateArray())
                {
                    var pid = (CodexQuotaMapper.GetString(p, "id") ?? "").ToLowerInvariant();
                    var pName = pid == "3p" ? "Claude / GPT" : pid == "argon" ? "Gemini 4 Argon" : "Gemini";
                    if (p.TryGetProperty("fiveHour", out var fh) || p.TryGetProperty("session", out fh))
                        TryAddPoolWindow(fh, pid, pName, "session", "5 小时", 300);
                    if (p.TryGetProperty("weekly", out var wk))
                        TryAddPoolWindow(wk, pid, pName, "weekly", "周额度", 10_080);
                }
            }

            void TryAddPoolWindow(JsonElement w, string pid, string pName, string wid, string wlabel, int mins)
            {
                if (w.ValueKind != JsonValueKind.Object) return;
                var rem = CodexQuotaMapper.GetNullableDouble(w, "remainingPercent") ?? CodexQuotaMapper.GetNullableDouble(w, "remaining_percent");
                var used = CodexQuotaMapper.GetNullableDouble(w, "usedPercent") ?? CodexQuotaMapper.GetNullableDouble(w, "used_percent");
                if (!rem.HasValue && used.HasValue) rem = 100 - used.Value;
                if (!used.HasValue && rem.HasValue) used = 100 - rem.Value;
                if (!rem.HasValue || !used.HasValue) return;
                DateTimeOffset? resetAt = w.TryGetProperty("resetsAt", out var r) ? CodexResetCards.ParseEpochOrIso(r)
                    : w.TryGetProperty("reset_time", out var r2) ? CodexResetCards.ParseEpochOrIso(r2) : null;
                outList.Add(new QuotaWindowSnapshot(
                    ProviderId.Antigravity, acct, pid, pName, wid, wlabel, mins,
                    Math.Clamp(rem.Value, 0, 100), Math.Clamp(used.Value, 0, 100), resetAt, plan,
                    null, null, null, null, "antigravity_official_cli", at));
            }
        }
        catch { }

        return outList.OrderBy(w => w.PresentationOrder).ToList();
    }

    public static IReadOnlyList<QuotaWindowSnapshot> FromStatuslineJson(byte[] json, DateTimeOffset? capturedAt = null)
    {
        var at = capturedAt ?? DateTimeOffset.UtcNow;
        var outList = new List<QuotaWindowSnapshot>();
        try
        {
            using var doc = JsonDocument.Parse(json);
            var root = doc.RootElement;
            if (root.TryGetProperty("product", out var pr) && pr.ValueKind == JsonValueKind.String
                && !string.Equals(pr.GetString(), "antigravity", StringComparison.OrdinalIgnoreCase))
            {
                return outList;
            }
            var acct = PulseCrypto.AnonymousHash("antigravity-statusline");
            var plan = MapPlanName(CodexQuotaMapper.GetString(root, "plan"));
            if (string.IsNullOrEmpty(plan)) plan = null;

            if (root.TryGetProperty("quota", out var q) && q.ValueKind == JsonValueKind.Object)
            {
                foreach (var prop in q.EnumerateObject())
                {
                    if (prop.Value.ValueKind != JsonValueKind.Object) continue;
                    var el = prop.Value;
                    if (el.TryGetProperty("disabled", out var dis) && dis.ValueKind == JsonValueKind.True) continue;
                    var normalizedKey = prop.Name.Trim().ToLowerInvariant().Replace('_', '-');
                    var cls = ClassifyBucket(normalizedKey, allowArgon: true);
                    if (cls is null) continue;

                    double? rem = null;
                    var frac = CodexQuotaMapper.GetNullableDouble(el, "remaining_fraction")
                               ?? CodexQuotaMapper.GetNullableDouble(el, "remainingFraction");
                    if (frac.HasValue && frac.Value >= 0 && frac.Value <= 1)
                        rem = frac.Value * 100.0;
                    else
                        rem = CodexQuotaMapper.GetNullableDouble(el, "remaining_percent")
                              ?? CodexQuotaMapper.GetNullableDouble(el, "remainingPercent");
                    if (!rem.HasValue || rem.Value < 0 || rem.Value > 100) continue;

                    var resetAt = el.TryGetProperty("reset_time", out var r1) ? CodexResetCards.ParseEpochOrIso(r1)
                        : el.TryGetProperty("resetTime", out var r2) ? CodexResetCards.ParseEpochOrIso(r2)
                        : el.TryGetProperty("resets_at", out var r3) ? CodexResetCards.ParseEpochOrIso(r3)
                        : ((CodexQuotaMapper.GetNullableDouble(el, "reset_in_seconds") ?? CodexQuotaMapper.GetNullableDouble(el, "resetInSeconds")) is double ris && ris > 0 && ris <= 2_678_400 ? at.AddSeconds(ris) : null);
                    if (resetAt.HasValue && resetAt.Value.ToUnixTimeSeconds() <= 86_400) resetAt = null;

                    outList.Add(new QuotaWindowSnapshot(
                        ProviderId.Antigravity, acct, cls.Value.PoolId, cls.Value.PoolName,
                        cls.Value.WindowId, cls.Value.WindowLabel, cls.Value.Minutes,
                        Math.Clamp(rem.Value, 0, 100), Math.Clamp(100 - rem.Value, 0, 100), resetAt, plan,
                        null, null, null, null, "antigravity_statusline", at));
                }
            }
        }
        catch { }
        return outList.OrderBy(w => w.PresentationOrder).ToList();
    }

    private static bool TryFindBuckets(JsonElement root, out List<JsonElement> buckets)
    {
        buckets = [];
        if (root.ValueKind != JsonValueKind.Object) return false;

        // Unwrap official `agy usage --json` ({ "command": { "data": { "groups": [...] } } })
        // and Cloud Code ({ "response": { "groups": [...] } }).
        var container = root;
        if (root.TryGetProperty("command", out var cmd) && cmd.ValueKind == JsonValueKind.Object
            && cmd.TryGetProperty("data", out var cmdData) && cmdData.ValueKind == JsonValueKind.Object)
        {
            container = cmdData;
        }
        else if (root.TryGetProperty("response", out var resp) && resp.ValueKind == JsonValueKind.Object)
        {
            container = resp;
        }

        if (container.TryGetProperty("buckets", out var arr) && arr.ValueKind == JsonValueKind.Array)
        {
            foreach (var b in arr.EnumerateArray()) buckets.Add(b);
            return buckets.Count > 0;
        }
        if (container.TryGetProperty("groups", out var grps) && grps.ValueKind == JsonValueKind.Array)
        {
            foreach (var g in grps.EnumerateArray())
            {
                if (g.TryGetProperty("buckets", out var gb) && gb.ValueKind == JsonValueKind.Array)
                    foreach (var b in gb.EnumerateArray()) buckets.Add(b);
            }
            return buckets.Count > 0;
        }
        if (container.TryGetProperty("quotaSummaries", out var qs) && qs.ValueKind == JsonValueKind.Array)
        {
            foreach (var s in qs.EnumerateArray())
            {
                if (s.TryGetProperty("buckets", out var sb) && sb.ValueKind == JsonValueKind.Array)
                    foreach (var b in sb.EnumerateArray()) buckets.Add(b);
                else buckets.Add(s);
            }
            return buckets.Count > 0;
        }
        return false;
    }
}

public static class OtherQuotaMappers
{
    public static IReadOnlyList<QuotaWindowSnapshot> FromClaudeOAuth(byte[] json, DateTimeOffset capturedAt, string sourceKind = "claude_oauth_api")
    {
        var outList = new List<QuotaWindowSnapshot>();
        try
        {
            using var doc = JsonDocument.Parse(json);
            var root = doc.RootElement;
            var acct = PulseCrypto.AnonymousHash("claude-oauth");
            var planName = CodexQuotaMapper.GetString(root, "subscription_tier")
                ?? CodexQuotaMapper.GetString(root, "plan_name")
                ?? CodexQuotaMapper.GetString(root, "plan");

            void AddWin(string prop, string poolId, string poolName, string wid, string wLabel, int mins)
            {
                if (!root.TryGetProperty(prop, out var w) || w.ValueKind != JsonValueKind.Object) return;
                var used = CodexQuotaMapper.GetNullableDouble(w, "utilization");
                if (!used.HasValue) return;
                var resetAt = w.TryGetProperty("resets_at", out var r) ? CodexResetCards.ParseEpochOrIso(r) : null;
                outList.Add(new QuotaWindowSnapshot(
                    ProviderId.Claude, acct, poolId, poolName, wid, wLabel, mins,
                    Math.Clamp(100 - used.Value, 0, 100), Math.Clamp(used.Value, 0, 100),
                    resetAt, string.IsNullOrWhiteSpace(planName) ? null : planName,
                    null, null, null, null, sourceKind, capturedAt));
            }
            AddWin("five_hour", "claude", "Claude", "session", "5 小时", 300);
            AddWin("seven_day", "claude", "Claude", "weekly", "周额度", 10_080);
            AddWin("seven_day_sonnet", "sonnet", "Sonnet", "weekly", "周额度", 10_080);
            AddWin("seven_day_fable", "fable", "Fable", "weekly", "周额度", 10_080);
            AddWin("seven_day_opus", "opus", "Opus", "weekly", "周额度", 10_080);

            if (root.TryGetProperty("extra_usage", out var ex) && ex.ValueKind == JsonValueKind.Object && outList.Count > 0)
            {
                var isEnabled = !ex.TryGetProperty("is_enabled", out var en) || en.ValueKind == JsonValueKind.True;
                if (isEnabled)
                {
                    var usedCredits = CodexQuotaMapper.GetNullableDouble(ex, "used_credits");
                    var monthlyLimit = CodexQuotaMapper.GetNullableDouble(ex, "monthly_limit");
                    var dec = (int)(CodexQuotaMapper.GetNullableDouble(ex, "decimal_places") ?? 2);
                    var scale = Math.Pow(10, dec);
                    if (usedCredits.HasValue)
                    {
                        outList[0] = outList[0] with
                        {
                            BillingKind = monthlyLimit.HasValue && monthlyLimit.Value > 0 ? "bounded_spend" : "unbounded_spend",
                            BillingUsed = usedCredits.Value / scale,
                            BillingLimit = monthlyLimit.HasValue ? monthlyLimit.Value / scale : null,
                            BillingCurrency = CodexQuotaMapper.GetString(ex, "currency") ?? "USD"
                        };
                    }
                }
            }
        }
        catch { }
        return outList;
    }

    public static IReadOnlyList<QuotaWindowSnapshot> FromCommandCode(byte[] json, DateTimeOffset capturedAt)
    {
        var outList = new List<QuotaWindowSnapshot>();
        try
        {
            using var doc = JsonDocument.Parse(json);
            var root = doc.RootElement;
            var acct = PulseCrypto.AnonymousHash("commandcode-api");
            if (root.TryGetProperty("windowLimits", out var wl) && wl.ValueKind == JsonValueKind.Object)
            {
                AddLim(wl, "fiveHour", "session", "5 小时", 300);
                AddLim(wl, "weekly", "weekly", "周额度", 10_080);
            }
            void AddLim(JsonElement parent, string key, string wid, string label, int mins)
            {
                if (!parent.TryGetProperty(key, out var o) || o.ValueKind != JsonValueKind.Object) return;
                var usedPct = CodexQuotaMapper.GetNullableDouble(o, "usedPercent");
                if (!usedPct.HasValue)
                {
                    var u = CodexQuotaMapper.GetNullableDouble(o, "used");
                    var cap = CodexQuotaMapper.GetNullableDouble(o, "cap");
                    if (u.HasValue && cap.HasValue && cap.Value > 0) usedPct = u.Value / cap.Value * 100.0;
                }
                if (!usedPct.HasValue) return;
                var resetAt = o.TryGetProperty("resetAt", out var r) ? CodexResetCards.ParseEpochOrIso(r) : null;
                outList.Add(new QuotaWindowSnapshot(
                    ProviderId.CommandCode, acct, "commandcode", "Command Code", wid, label, mins,
                    Math.Clamp(100 - usedPct.Value, 0, 100), Math.Clamp(usedPct.Value, 0, 100), resetAt,
                    null, null, null, null, null, "commandcode_api", capturedAt));
            }
        }
        catch { }
        return outList;
    }

    public static IReadOnlyList<QuotaWindowSnapshot> FromTokenHarbor(byte[] json, DateTimeOffset capturedAt)
    {
        var outList = new List<QuotaWindowSnapshot>();
        try
        {
            using var doc = JsonDocument.Parse(json);
            var root = doc.RootElement;
            var onPlan = root.TryGetProperty("on_plan", out var op) && op.ValueKind == JsonValueKind.True;
            var usedPct = onPlan
                ? CodexQuotaMapper.GetNullableDouble(root, "plan_used_pct")
                : CodexQuotaMapper.GetNullableDouble(root, "used_pct");
            var remPct = !usedPct.HasValue ? CodexQuotaMapper.GetNullableDouble(root, "remaining_percent") : 100 - usedPct.Value;
            if (!remPct.HasValue) return outList;
            var resetAt = root.TryGetProperty("reset_at", out var r) ? CodexResetCards.ParseEpochOrIso(r) : null;
            var credits = CodexQuotaMapper.GetNullableDouble(root, "remaining_credits") ?? CodexQuotaMapper.GetNullableDouble(root, "balance");
            outList.Add(new QuotaWindowSnapshot(
                ProviderId.TokenHarbor, PulseCrypto.AnonymousHash("tokenharbor-api"), "tokenharbor", "Token Harbor",
                "weekly", "周期额度", 10_080,
                Math.Clamp(remPct.Value, 0, 100), Math.Clamp(100 - remPct.Value, 0, 100), resetAt,
                onPlan ? "Plan" : "Free", credits, null, null, null, "tokenharbor_api", capturedAt));
        }
        catch { }
        return outList;
    }

    public static IReadOnlyList<QuotaWindowSnapshot> FromMuseCli(byte[] json, DateTimeOffset capturedAt)
    {
        var outList = new List<QuotaWindowSnapshot>();
        try
        {
            using var doc = JsonDocument.Parse(json);
            var root = doc.RootElement;
            if (!root.TryGetProperty("allowance", out var al) || al.ValueKind != JsonValueKind.Object) return outList;
            var tier = CodexQuotaMapper.GetString(al, "tier");
            var acct = PulseCrypto.AnonymousHash("muse-cli");
            void Add(string key, string wid, string label, int mins)
            {
                if (!al.TryGetProperty(key, out var o) || o.ValueKind != JsonValueKind.Object) return;
                var used = CodexQuotaMapper.GetNullableDouble(o, "usedPercent");
                if (!used.HasValue) return;
                var resetAt = o.TryGetProperty("resetsAtMs", out var r) ? CodexResetCards.ParseEpochOrIso(r) : null;
                outList.Add(new QuotaWindowSnapshot(
                    ProviderId.Muse, acct, "muse", "Muse", wid, label, mins,
                    Math.Clamp(100 - used.Value, 0, 100), Math.Clamp(used.Value, 0, 100), resetAt,
                    tier, null, null, null, null, "muse_cli", capturedAt));
            }
            Add("window", "session", "5 小时", 300);
            Add("weekly", "weekly", "周额度", 10_080);
        }
        catch { }
        return outList;
    }
}
