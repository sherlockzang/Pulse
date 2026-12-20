using System.Globalization;
using System.Text.Json;
using Pulse.Core.Domain;
using Pulse.Core.Providers;

namespace Pulse.Core.Quota;

/// <summary>
/// Calendar and credit validation ported from macOS v3.0 GatewayBudget.swift
/// (adapted from TokenTracker v1.5.62 src/lib/custom-credits.js, MIT).
/// Never interpolates missing billed days.
/// </summary>
public static class GatewayBudget
{
    public static double? Amount(JsonElement raw)
    {
        if (raw.ValueKind != JsonValueKind.Number) return null;
        if (!raw.TryGetDouble(out var d) || !double.IsFinite(d) || d < 0) return null;
        return d;
    }

    public static double? Today(JsonElement root)
    {
        if (root.ValueKind != JsonValueKind.Object) return null;
        if (root.TryGetProperty("total_credit", out var tc)) return Amount(tc);
        if (root.TryGetProperty("totalCredit", out var tc2)) return Amount(tc2);

        if (!root.TryGetProperty("window", out var w) || w.ValueKind != JsonValueKind.String || w.GetString() != "today")
            return null;
        if (!root.TryGetProperty("data", out var rows) || rows.ValueKind != JsonValueKind.Array || rows.GetArrayLength() == 0)
            return null;

        var sum = 0.0;
        foreach (var row in rows.EnumerateArray())
        {
            if (row.ValueKind != JsonValueKind.Object) return null;
            if (!row.TryGetProperty("credit", out var cEl)) return null;
            if (cEl.ValueKind == JsonValueKind.Null
                && row.TryGetProperty("total_tokens", out var ttEl)
                && Amount(ttEl) == 0)
            {
                continue;
            }
            var credit = Amount(cEl);
            if (!credit.HasValue) return null;

            if (row.TryGetProperty("daily", out var days) && days.ValueKind == JsonValueKind.Array)
            {
                foreach (var day in days.EnumerateArray())
                {
                    if (day.ValueKind != JsonValueKind.Object) continue;
                    if (!day.TryGetProperty("credit", out var dc) || dc.ValueKind != JsonValueKind.Null) continue;
                    foreach (var tokKey in new[] { "total_tokens", "req_tokens", "rsp_tokens" })
                    {
                        if (day.TryGetProperty(tokKey, out var tv) && (Amount(tv) ?? 0) > 0)
                            return null;
                    }
                }
            }
            sum += credit.Value;
        }
        return double.IsFinite(sum) ? sum : null;
    }

    public static Dictionary<string, double> History(byte[] json)
    {
        var result = new Dictionary<string, double>(StringComparer.Ordinal);
        try
        {
            using var doc = JsonDocument.Parse(json);
            var root = doc.RootElement;
            if (root.ValueKind != JsonValueKind.Object) return result;
            if (root.TryGetProperty("mock", out var m) && m.ValueKind == JsonValueKind.True) return result;
            if (!root.TryGetProperty("data", out var rows) || rows.ValueKind != JsonValueKind.Array) return result;

            var seen = new HashSet<string>(StringComparer.Ordinal);
            foreach (var row in rows.EnumerateArray())
            {
                if (row.ValueKind != JsonValueKind.Object) return new(StringComparer.Ordinal);
                if (!row.TryGetProperty("date", out var dEl) || dEl.ValueKind != JsonValueKind.String)
                    return new(StringComparer.Ordinal);
                var date = dEl.GetString()!;
                if (!seen.Add(date)) return new(StringComparer.Ordinal); // Reject duplicate dates
                if (row.TryGetProperty("credit", out var cEl))
                {
                    var amt = Amount(cEl);
                    if (amt.HasValue) result[date] = amt.Value;
                }
            }
        }
        catch
        {
            return new(StringComparer.Ordinal);
        }
        return result;
    }

    public static IReadOnlyList<QuotaWindowSnapshot> Windows(
        CustomCreditsGatewayConfig config,
        DateTimeOffset now,
        string account,
        double? today,
        double? reportedLimit,
        IReadOnlyDictionary<string, double> history)
    {
        var tz = config.ResolveTimeZone();
        var localNow = TimeZoneInfo.ConvertTime(now, tz);
        var dayLocal = localNow.Date;
        var dayStart = PulseDateHelpers.LocalMidnight(dayLocal, tz);

        // WeekStart uses Apple Calendar convention: 1=Sun, 2=Mon .. 7=Sat
        var currentDow = (int)dayLocal.DayOfWeek + 1; // Sun=1..Sat=7
        var weekStartDow = Math.Clamp(config.WeekStart, 1, 7);
        var offset = (currentDow - weekStartDow + 7) % 7;
        var weekStartLocal = dayLocal.AddDays(-offset);

        var monthStartDay = Math.Clamp(config.MonthStart, 1, 28);
        var firstOfMonth = new DateTime(dayLocal.Year, dayLocal.Month, 1);
        var anchor = firstOfMonth.AddDays(monthStartDay - 1);
        var monthStartLocal = anchor > dayLocal
            ? new DateTime(firstOfMonth.AddMonths(-1).Year, firstOfMonth.AddMonths(-1).Month, monthStartDay)
            : anchor;

        var periods = new (string Id, string Name, DateTime StartLocal, DateTime EndLocal, double? Cap)[]
        {
            ("session", "日", dayLocal, dayLocal.AddDays(1), config.DailyLimit ?? reportedLimit),
            ("weekly", "周", weekStartLocal, weekStartLocal.AddDays(7), config.WeeklyLimit),
            ("monthly", "月", monthStartLocal, monthStartLocal.AddMonths(1), config.MonthlyLimit)
        };

        var outList = new List<QuotaWindowSnapshot>();
        foreach (var (id, name, startLocal, endLocal, cap) in periods)
        {
            var daysInPeriod = Math.Max(1, (endLocal - startLocal).Days);
            var derived = cap is null && config.DeriveLimits && config.DailyLimit.HasValue;
            var limit = cap ?? (derived ? config.DailyLimit!.Value * daysInPeriod : (double?)null);
            if (id != "session" && limit is null) continue;

            var official = id == "session" && config.DailyLimit is null && reportedLimit.HasValue;
            var title = name + (official
                ? "限额 · 网关返回"
                : limit is null
                    ? "积分 · 未设预算"
                    : derived
                        ? "预算 · 按日推算"
                        : "预算 · 手动");

            double? used = today;
            var cursor = startLocal;
            while (cursor < dayLocal && used.HasValue)
            {
                var dateKey = cursor.ToString("yyyy-MM-dd", CultureInfo.InvariantCulture);
                if (!history.TryGetValue(dateKey, out var credit) || !double.IsFinite(used.Value + credit))
                {
                    used = null; // Never interpolate missing days
                    break;
                }
                used += credit;
                cursor = cursor.AddDays(1);
            }

            double? validLimit = limit.HasValue && double.IsFinite(limit.Value) ? limit.Value : null;
            double? remaining = validLimit.HasValue && used.HasValue ? Math.Max(0, validLimit.Value - used.Value) : null;
            double? usedPct = validLimit is > 0 && used.HasValue ? Math.Min(100.0, used.Value / validLimit.Value * 100.0) : null;
            double? remPct = usedPct.HasValue ? Math.Clamp(100.0 - usedPct.Value, 0, 100) : null;

            var startDto = PulseDateHelpers.LocalMidnight(startLocal, tz);
            var endDto = PulseDateHelpers.LocalMidnight(endLocal, tz);

            outList.Add(new QuotaWindowSnapshot(
                ProviderId.CustomCredits,
                account,
                "gateway",
                config.DisplayName,
                id,
                title,
                daysInPeriod * 1440,
                remPct,
                usedPct,
                endDto,
                null,
                remaining,
                null,
                null,
                null,
                "custom_credits_gateway",
                now,
                StartsAt: startDto,
                BillingKind: official ? "reported" : derived ? "derived" : "budget",
                BillingUsed: used,
                BillingLimit: validLimit,
                BillingCurrency: "Credit"));
        }

        return outList;
    }
}
