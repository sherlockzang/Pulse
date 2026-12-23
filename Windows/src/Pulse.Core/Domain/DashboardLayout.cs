using Pulse.Core.Localization;

namespace Pulse.Core.Domain;

/// <summary>A module on the Overview dashboard that can be reordered, hidden, and toggled between half/full width.</summary>
public enum DashboardModule
{
    Summary,
    Lifetime,
    Distribution,
    Trend,
    Heatmap,
    Details,
    Quotas,
    Growth,
    Findings
}

public static class DashboardModuleExtensions
{
    public static readonly DashboardModule[] All =
    [
        DashboardModule.Summary, DashboardModule.Lifetime, DashboardModule.Distribution,
        DashboardModule.Trend, DashboardModule.Heatmap, DashboardModule.Details,
        DashboardModule.Quotas, DashboardModule.Growth, DashboardModule.Findings
    ];

    public static string ToIdString(this DashboardModule m) => m switch
    {
        DashboardModule.Summary => "summary",
        DashboardModule.Lifetime => "lifetime",
        DashboardModule.Distribution => "distribution",
        DashboardModule.Trend => "trend",
        DashboardModule.Heatmap => "heatmap",
        DashboardModule.Details => "details",
        DashboardModule.Quotas => "quotas",
        DashboardModule.Growth => "growth",
        DashboardModule.Findings => "findings",
        _ => "summary"
    };

    public static DashboardModule? Parse(string? raw) => (raw ?? "").Trim().ToLowerInvariant() switch
    {
        "summary" => DashboardModule.Summary,
        "lifetime" => DashboardModule.Lifetime,
        "distribution" => DashboardModule.Distribution,
        "trend" => DashboardModule.Trend,
        "heatmap" => DashboardModule.Heatmap,
        "details" => DashboardModule.Details,
        "quotas" => DashboardModule.Quotas,
        "growth" => DashboardModule.Growth,
        "findings" => DashboardModule.Findings,
        _ => null
    };

    public static string Title(this DashboardModule m) => m switch
    {
        DashboardModule.Summary => PulseLocalization.L("用量概览"),
        DashboardModule.Lifetime => PulseLocalization.L("累计统计"),
        DashboardModule.Distribution => PulseLocalization.L("工具与公司分布"),
        DashboardModule.Trend => PulseLocalization.L("用量趋势"),
        DashboardModule.Heatmap => PulseLocalization.L("活跃热力图"),
        DashboardModule.Details => PulseLocalization.L("明细表"),
        DashboardModule.Quotas => PulseLocalization.L("剩余额度"),
        DashboardModule.Growth => PulseLocalization.L("用量变化原因"),
        DashboardModule.Findings => PulseLocalization.L("值得留意与建议"),
        _ => ""
    };

    /// <summary>Tables and distribution card pairs stay full-width for readability.</summary>
    public static bool CanBeHalf(this DashboardModule m) =>
        m != DashboardModule.Distribution && m != DashboardModule.Details;
}

public sealed record DashboardLayoutItem(DashboardModule Module, bool IsVisible = true, bool IsHalf = false);

public sealed class DashboardLayout
{
    private readonly List<DashboardLayoutItem> _items;
    public IReadOnlyList<DashboardLayoutItem> Items => _items;

    public static DashboardLayout Standard => new(
    [
        new(DashboardModule.Summary, true, true),
        new(DashboardModule.Lifetime, true, true),
        new(DashboardModule.Distribution, true, false),
        new(DashboardModule.Trend, true, true),
        new(DashboardModule.Heatmap, true, true),
        new(DashboardModule.Details, true, false),
        new(DashboardModule.Quotas, false, true),
        new(DashboardModule.Growth, false, true),
        new(DashboardModule.Findings, false, false)
    ]);

    public DashboardLayout(IEnumerable<DashboardLayoutItem> items)
    {
        var seen = new HashSet<DashboardModule>();
        var list = new List<DashboardLayoutItem>();
        foreach (var item in items)
        {
            if (seen.Add(item.Module))
                list.Add(new DashboardLayoutItem(item.Module, item.IsVisible, item.IsHalf && item.Module.CanBeHalf()));
        }
        if (seen.Count < DashboardModuleExtensions.All.Length)
        {
            foreach (var std in StandardDefaults())
            {
                if (!seen.Contains(std.Module)) list.Add(std);
            }
        }
        _items = list;
    }

    private static IEnumerable<DashboardLayoutItem> StandardDefaults() =>
    [
        new(DashboardModule.Summary, true, true),
        new(DashboardModule.Lifetime, true, true),
        new(DashboardModule.Distribution, true, false),
        new(DashboardModule.Trend, true, true),
        new(DashboardModule.Heatmap, true, true),
        new(DashboardModule.Details, true, false),
        new(DashboardModule.Quotas, false, true),
        new(DashboardModule.Growth, false, true),
        new(DashboardModule.Findings, false, false)
    ];

    public DashboardLayoutItem Get(DashboardModule module) =>
        _items.FirstOrDefault(i => i.Module == module) ?? new DashboardLayoutItem(module, false, false);

    public DashboardLayout WithItem(DashboardModule module, bool isVisible, bool isHalf)
    {
        var next = _items.Select(i => i.Module == module
            ? new DashboardLayoutItem(module, isVisible, isHalf && module.CanBeHalf())
            : i).ToList();
        return new DashboardLayout(next);
    }

    public DashboardLayout MoveOffset(DashboardModule module, int delta)
    {
        var idx = _items.FindIndex(i => i.Module == module);
        if (idx < 0) return this;
        var target = Math.Clamp(idx + delta, 0, _items.Count - 1);
        if (target == idx) return this;
        var copy = _items.ToList();
        var item = copy[idx];
        copy.RemoveAt(idx);
        copy.Insert(target, item);
        return new DashboardLayout(copy);
    }

    /// <summary>Groups visible modules into rows (two adjacent half-width modules share a row).</summary>
    public IReadOnlyList<IReadOnlyList<DashboardModule>> Rows()
    {
        var rows = new List<IReadOnlyList<DashboardModule>>();
        DashboardModule? open = null;
        foreach (var item in _items)
        {
            if (!item.IsVisible) continue;
            if (item.IsHalf && open.HasValue)
            {
                rows.Add([open.Value, item.Module]);
                open = null;
            }
            else
            {
                if (open.HasValue) rows.Add([open.Value]);
                if (item.IsHalf) open = item.Module;
                else
                {
                    open = null;
                    rows.Add([item.Module]);
                }
            }
        }
        if (open.HasValue) rows.Add([open.Value]);
        return rows;
    }

    public List<string> Saved() =>
        _items.Select(i => $"{i.Module.ToIdString()}:{(i.IsHalf ? "half" : "full")}{(i.IsVisible ? "" : ":hidden")}").ToList();

    public static DashboardLayout Parse(IReadOnlyList<string>? saved)
    {
        if (saved is null || saved.Count == 0) return Standard;
        var defaults = StandardDefaults().ToDictionary(x => x.Module);
        var parsed = new List<DashboardLayoutItem>();
        foreach (var entry in saved)
        {
            var words = entry.Split(':', StringSplitOptions.RemoveEmptyEntries);
            if (words.Length == 0) continue;
            var mod = DashboardModuleExtensions.Parse(words[0]);
            if (!mod.HasValue) continue;
            var isHalf = words.Contains("half") || (!words.Contains("full") && defaults[mod.Value].IsHalf);
            parsed.Add(new DashboardLayoutItem(mod.Value, !words.Contains("hidden"), isHalf));
        }
        return new DashboardLayout(parsed);
    }
}
