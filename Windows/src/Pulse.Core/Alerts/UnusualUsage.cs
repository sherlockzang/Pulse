using Pulse.Core.Domain;
using Pulse.Core.Localization;

namespace Pulse.Core.Alerts;

/// <summary>Detects when the last full hour of a provider is far above its own past four weeks.</summary>
public sealed class UnusualUsage
{
    public const int HistoryDays = 28;
    public const int MinimumDays = 7;
    public const int MinimumHours = 20;
    public const long MinimumTokens = 5_000_000;
    public const double MinimumFactor = 3.0;

    public ProviderId Provider { get; }
    public long Tokens { get; }
    public long Typical { get; }
    public double Factor => Typical > 0 ? (double)Tokens / Typical : 0;

    private UnusualUsage(ProviderId provider, long tokens, long typical)
    {
        Provider = provider;
        Tokens = tokens;
        Typical = typical;
    }

    public static UnusualUsage? Evaluate(ProviderId provider, IReadOnlyDictionary<int, long> hours, UnusualUsageLevel level)
    {
        var now = hours.TryGetValue(0, out var cur) ? cur : 0;
        if (now < MinimumTokens) return null;

        var pastValues = new List<long>();
        var days = new HashSet<int>();
        foreach (var (age, tok) in hours)
        {
            if (age <= 0 || tok <= 0) continue;
            pastValues.Add(tok);
            days.Add(age / 24);
        }
        if (pastValues.Count < MinimumHours || days.Count < MinimumDays) return null;

        pastValues.Sort();
        var middle = pastValues[pastValues.Count / 2];
        var bar = level == UnusualUsageLevel.Highest
            ? pastValues[^1]
            : pastValues[Math.Min(pastValues.Count - 1, (int)(pastValues.Count * 0.95))];

        if (now <= bar || now < middle * MinimumFactor) return null;
        return new UnusualUsage(provider, now, middle);
    }

    public AlertNotificationPayload Notification(string day, TokenUnitStyle unit = TokenUnitStyle.English)
    {
        var factorText = Factor < 10 ? $"{Factor:F1}" : $"{Factor:F0}";
        return new AlertNotificationPayload(
            Key(Provider, day),
            Provider,
            "",
            "",
            "",
            AlertKind.UnusualUsage.ToIdString(),
            PulseLocalization.L("%@ · 用量明显高于平时", Provider.DisplayName()),
            PulseLocalization.L("过去一小时用了 %@ Token，是近 28 天活跃时段中位数 %@ 的 %@ 倍。",
                PulseDateHelpers.FormatCompactTokens(Tokens, unit),
                PulseDateHelpers.FormatCompactTokens(Typical, unit),
                factorText));
    }

    public static string Key(ProviderId provider, string day) => $"unusual:{provider.ToIdString()}:{day}";
}
