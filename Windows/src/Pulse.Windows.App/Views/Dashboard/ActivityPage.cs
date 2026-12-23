using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Pulse.Core.Aggregation;
using Pulse.Core.Domain;
using Pulse.Core.Localization;
using Pulse.Windows.App.Controls;
using Pulse.Windows.App.State;
using Windows.UI;

namespace Pulse.Windows.App.Views.Dashboard;

public static class ActivityPage
{
    public static UIElement Build(PulseAppState state, DashboardViewState view)
    {
        var r = state.ActiveReport;
        var dark = DashboardControls.IsDark(state);
        var unit = state.Preferences.TokenUnitEnum;
        var cur = state.Preferences.CurrencyEnum;
        var slots = DashboardControls.Slots(state);

        var root = new StackPanel { Spacing = 14, Padding = new Thickness(20, 8, 20, 24) };

        // 5-scale stacked trend chart
        var trendSp = new StackPanel { Spacing = 10 };
        var head = new Grid();
        head.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        head.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        head.Children.Add(DashboardControls.Heading(PulseLocalization.L("按模型查看趋势")));
        var scBar = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 2 };
        foreach (var sc in TrendScaleExtensions.All)
        {
            var b = new Button
            {
                Content = sc.DisplayName(),
                FontSize = 11,
                Padding = new Thickness(8, 2, 8, 2),
                Background = view.TrendScale == sc ? PulseColors.Brush(Color.FromArgb(42, 51, 140, 237)) : new SolidColorBrush(Microsoft.UI.Colors.Transparent),
                BorderThickness = new Thickness(0)
            };
            b.Click += (_, _) => { view.TrendScale = sc; state.NotifyChanged(); };
            scBar.Children.Add(b);
        }
        Grid.SetColumn(scBar, 1);
        head.Children.Add(scBar);
        trendSp.Children.Add(head);

        var series = TrendSeries.Build(r, view.TrendScale, trimsStart: true);
        var cols = series.ResolvedAxis.TakeLast(Math.Min(120, series.ResolvedAxis.Count)).Select(bin =>
        {
            var segs = bin.Sample.Use.OrderByDescending(kv => kv.Value.Tokens).Take(5)
                .Select(kv => (kv.Key, (double)kv.Value.Tokens, PulseColors.ForModel(kv.Key, slots, dark))).ToList();
            var lbl = view.TrendScale.FormatLabel(bin.Start);
            return (bin.Id, lbl, (double)bin.Sample.Tokens, (IReadOnlyList<(string, double, Color)>)segs,
                $"{lbl}: {PulseDateHelpers.FormatCompactTokens(bin.Sample.Tokens, unit)} · {bin.Sample.CostLabel(cur, state.ExchangeRates)}",
                view.PinnedTrendBinId == bin.Id);
        }).ToList();
        trendSp.Children.Add(new PulseStackedBarChartControl(cols, id =>
        {
            var hit = series.ResolvedAxis.FirstOrDefault(b => b.Id == id);
            if (hit is not null && hit.Sample.Tokens > 0)
            {
                view.PinnedTrendBinId = id;
                _ = state.SelectTemporaryIntervalAsync(hit.Start, hit.End, exclusiveEnd: true);
            }
        }) { Height = 220 });
        root.Children.Add(DashboardControls.Card(trendSp, state));

        // 53-week quartile heatmap
        var hmSp = new StackPanel { Spacing = 10 };
        hmSp.Children.Add(DashboardControls.Heading(PulseLocalization.L("活跃热力图")));
        var byDay = state.HeatmapCells.ToDictionary(c => c.Day, StringComparer.Ordinal);
        var today = DateTime.Today;
        var dow = ((int)today.DayOfWeek + 6) % 7;
        var firstMonday = today.AddDays(-dow - 52 * 7);
        var weeks = new List<int[]>(53);
        var tips = new List<string>(53 * 7);
        for (var w = 0; w < 53; w++)
        {
            var col = new int[7];
            for (var d = 0; d < 7; d++)
            {
                var date = firstMonday.AddDays(w * 7 + d);
                var key = date.ToString("yyyy-MM-dd");
                if (date <= today && byDay.TryGetValue(key, out var cell))
                {
                    col[d] = cell.Level;
                    tips.Add($"{key}: {PulseDateHelpers.FormatCompactTokens(cell.TotalTokens, unit)} ({cell.EventCount} calls)");
                }
                else tips.Add(key);
            }
            weeks.Add(col);
        }
        hmSp.Children.Add(new PulseHeatmapGridControl(weeks, tips, dark, (c, rr) =>
        {
            var dt = firstMonday.AddDays(c * 7 + rr);
            view.InspectedDayKey = dt.ToString("yyyy-MM-dd");
            view.ActivityDay = dt;
            _ = state.SelectTemporaryIntervalAsync(dt, dt.AddDays(1), exclusiveEnd: true);
        }, 2.0) { Height = 150 });
        hmSp.Children.Add(DashboardControls.Subtle(
            PulseLocalization.L("活跃 %@ 天 · 当前连续 %@ 天 · 最长 %@ 天", r.ActiveDays, r.CurrentStreak, r.LongestStreak)));
        root.Children.Add(DashboardControls.Card(hmSp, state));

        // 24-hour & Weekday charts side by side
        var chartsRow = new Grid { ColumnSpacing = 14 };
        chartsRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        chartsRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });

        var hBars = Enumerable.Range(0, 24).Select(h =>
            (h.ToString(), h % 3 == 0 ? $"{h:D2}" : "", (double)(h < r.Hourly24.Count ? r.Hourly24[h] : 0),
             PulseColors.SeriesColor(0, dark), $"{h:D2}:00 · {PulseDateHelpers.FormatCompactTokens(h < r.Hourly24.Count ? r.Hourly24[h] : 0, unit)}")).ToList();
        var hSp = new StackPanel { Spacing = 8 };
        hSp.Children.Add(DashboardControls.Heading(PulseLocalization.L("每日用量")));
        hSp.Children.Add(new PulseBarChartControl(hBars) { Height = 150 });
        chartsRow.Children.Add(DashboardControls.Card(hSp, state));

        string[] wdNames = PulseLocalization.IsEnglish ? ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"] : ["周一", "周二", "周三", "周四", "周五", "周六", "周日"];
        var wdBars = Enumerable.Range(0, 7).Select(i =>
            (i.ToString(), wdNames[i], (double)(i < r.Weekday7.Count ? r.Weekday7[i] : 0),
             PulseColors.SeriesColor(2, dark), $"{wdNames[i]} · {PulseDateHelpers.FormatCompactTokens(i < r.Weekday7.Count ? r.Weekday7[i] : 0, unit)}")).ToList();
        var wdSp = new StackPanel { Spacing = 8 };
        wdSp.Children.Add(DashboardControls.Heading(PulseLocalization.L("时段与热力图")));
        wdSp.Children.Add(new PulseBarChartControl(wdBars) { Height = 150 });
        var wdCard = DashboardControls.Card(wdSp, state);
        Grid.SetColumn(wdCard, 1);
        chartsRow.Children.Add(wdCard);
        root.Children.Add(chartsRow);

        return root;
    }
}
