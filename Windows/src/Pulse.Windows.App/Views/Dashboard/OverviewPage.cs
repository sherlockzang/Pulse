using Microsoft.UI.Text;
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

public static class OverviewPage
{
    public static UIElement Build(
        PulseAppState state,
        DashboardViewState view,
        Action<string, ProviderId?> navigate,
        Action<string?> openSettings)
    {
        var root = new StackPanel { Spacing = 14, Padding = new Thickness(20, 8, 20, 24) };
        var layout = state.Preferences.OverviewLayout;

        // Top row with Overview Customizer button
        var headerRow = new Grid();
        headerRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        headerRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        headerRow.Children.Add(DashboardControls.Heading(PulseLocalization.L("总览"), 18));

        var custBtn = new Button
        {
            Content = new StackPanel
            {
                Orientation = Orientation.Horizontal,
                Spacing = 6,
                Children =
                {
                    new FontIcon { Glyph = "\uE9E9", FontSize = 12 },
                    new TextBlock { Text = PulseLocalization.L("自定义总览"), FontSize = 12 }
                }
            },
            Padding = new Thickness(10, 4, 10, 4),
            Flyout = BuildCustomizerFlyout(state)
        };
        Grid.SetColumn(custBtn, 1);
        headerRow.Children.Add(custBtn);
        root.Children.Add(headerRow);

        foreach (var rowMods in layout.Rows())
        {
            if (rowMods.Count == 2)
            {
                var grid = new Grid { ColumnSpacing = 14 };
                grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                var left = RenderModule(rowMods[0], state, view, navigate, openSettings);
                var right = RenderModule(rowMods[1], state, view, navigate, openSettings);
                Grid.SetColumn(left, 0);
                Grid.SetColumn(right, 1);
                grid.Children.Add(left);
                grid.Children.Add(right);
                root.Children.Add(grid);
            }
            else if (rowMods.Count == 1)
            {
                root.Children.Add(RenderModule(rowMods[0], state, view, navigate, openSettings));
            }
        }
        return root;
    }

    private static Flyout BuildCustomizerFlyout(PulseAppState state)
    {
        var panel = new StackPanel { Spacing = 8, MinWidth = 300, Padding = new Thickness(4) };
        panel.Children.Add(DashboardControls.Heading(PulseLocalization.L("自定义总览"), 13));

        var layout = state.Preferences.OverviewLayout;
        for (var i = 0; i < layout.Items.Count; i++)
        {
            var item = layout.Items[i];
            var row = new Grid { ColumnSpacing = 6 };
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

            var cb = new CheckBox { Content = item.Module.Title(), IsChecked = item.IsVisible, MinWidth = 120 };
            var mod = item.Module;
            var curHalf = item.IsHalf;
            cb.Click += (_, _) => state.UpdateDashboardLayout(state.Preferences.OverviewLayout.WithItem(mod, cb.IsChecked == true, curHalf));
            row.Children.Add(cb);

            if (mod.CanBeHalf())
            {
                var widthBtn = new Button
                {
                    Content = curHalf ? PulseLocalization.L("半宽") : PulseLocalization.L("整行"),
                    FontSize = 11,
                    Padding = new Thickness(6, 2, 6, 2)
                };
                widthBtn.Click += (_, _) =>
                {
                    var cur = state.Preferences.OverviewLayout.Get(mod);
                    state.UpdateDashboardLayout(state.Preferences.OverviewLayout.WithItem(mod, cur.IsVisible, !cur.IsHalf));
                };
                Grid.SetColumn(widthBtn, 1);
                row.Children.Add(widthBtn);
            }

            var upBtn = new Button { Content = new FontIcon { Glyph = "\uE70E", FontSize = 10 }, Padding = new Thickness(5, 3, 5, 3), IsEnabled = i > 0 };
            upBtn.Click += (_, _) => state.UpdateDashboardLayout(state.Preferences.OverviewLayout.MoveOffset(mod, -1));
            Grid.SetColumn(upBtn, 2);
            row.Children.Add(upBtn);

            var downBtn = new Button { Content = new FontIcon { Glyph = "\uE70D", FontSize = 10 }, Padding = new Thickness(5, 3, 5, 3), IsEnabled = i < layout.Items.Count - 1 };
            downBtn.Click += (_, _) => state.UpdateDashboardLayout(state.Preferences.OverviewLayout.MoveOffset(mod, 1));
            Grid.SetColumn(downBtn, 3);
            row.Children.Add(downBtn);

            panel.Children.Add(row);
        }

        var resetBtn = new Button { Content = PulseLocalization.L("恢复默认"), FontSize = 12, HorizontalAlignment = HorizontalAlignment.Right };
        resetBtn.Click += (_, _) => state.ResetDashboardLayout();
        panel.Children.Add(resetBtn);
        return new Flyout { Content = panel };
    }

    private static FrameworkElement RenderModule(
        DashboardModule mod, PulseAppState state, DashboardViewState view,
        Action<string, ProviderId?> navigate, Action<string?> openSettings) => mod switch
    {
        DashboardModule.Summary => BuildSummaryCard(state),
        DashboardModule.Lifetime => BuildLifetimeCard(state),
        DashboardModule.Distribution => BuildDistributionRow(state, view),
        DashboardModule.Trend => BuildTrendCard(state, view),
        DashboardModule.Heatmap => BuildHeatmapCard(state, navigate),
        DashboardModule.Details => BuildDetailsCard(state, view, navigate),
        DashboardModule.Quotas => BuildCompactQuotasCard(state, navigate),
        DashboardModule.Growth => (FrameworkElement)DashboardControls.BuildGrowthCard(state),
        DashboardModule.Findings => (FrameworkElement)DashboardControls.BuildFindingsCard(state, navigate, openSettings),
        _ => BuildSummaryCard(state)
    };

    private static FrameworkElement BuildSummaryCard(PulseAppState state)
    {
        var r = state.ActiveReport;
        var cur = state.Preferences.CurrencyEnum;
        var unit = state.Preferences.TokenUnitEnum;
        var sp = new StackPanel { Spacing = 10 };
        sp.Children.Add(DashboardControls.Subtle(state.SelectedProviderFilter.HasValue
            ? $"Token · {state.SelectedProviderFilter.Value.DisplayName()}"
            : PulseLocalization.L("用量概览"), 12));

        var kpiRow = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 12, VerticalAlignment = VerticalAlignment.Bottom };
        kpiRow.Children.Add(new TextBlock { Text = PulseDateHelpers.FormatCompactTokens(r.Cost.TotalTokens, unit), FontSize = 34, FontWeight = FontWeights.Bold });
        kpiRow.Children.Add(new TextBlock { Text = $"API {r.Cost.FormatEstimateLabel(cur, state.ExchangeRates)}", FontSize = 17, FontWeight = FontWeights.SemiBold, Foreground = PulseColors.Brush(PulseColors.Emerald), Margin = new Thickness(0, 0, 0, 5) });
        if (state.PreviousPeriod is { } pp && pp.Use.Tokens > 0)
        {
            var delta = (double)(r.Cost.TotalTokens - pp.Use.Tokens) / pp.Use.Tokens * 100.0;
            var dCol = delta > 0 ? PulseColors.WarmAmber : PulseColors.Emerald;
            kpiRow.Children.Add(DashboardControls.Badge($"{(delta >= 0 ? "▲" : "▼")} {Math.Abs(delta):F0}% · {PulseLocalization.Display(pp.Label)}", dCol));
        }
        sp.Children.Add(kpiRow);

        sp.Children.Add(DashboardControls.Subtle(
            $"{PulseLocalization.L("缓存估省")} {PulseDateHelpers.FormatCurrency(r.Cost.CacheSavingsUsd, cur, state.ExchangeRates)} · " +
            $"{(r.Cost.CacheHitRate * 100):F1}% · {r.EventCount:N0} calls · {r.Models.Count} models", 11));

        var split = new Grid { ColumnSpacing = 10 };
        for (var i = 0; i < 4; i++) split.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        DashboardControls.AddStatCell(split, 0, PulseLocalization.L("输入"), PulseDateHelpers.FormatCompactTokens(r.Cost.FreshInputTokens + r.Cost.CachedInputTokens, unit));
        DashboardControls.AddStatCell(split, 1, PulseLocalization.L("缓存命中"), PulseDateHelpers.FormatCompactTokens(r.Cost.CachedInputTokens, unit));
        DashboardControls.AddStatCell(split, 2, PulseLocalization.L("输出"), PulseDateHelpers.FormatCompactTokens(r.Cost.OutputTokens, unit));
        DashboardControls.AddStatCell(split, 3, PulseLocalization.L("定价覆盖"), $"{(r.Cost.CoverageRatio * 100):F1}%", r.Cost.HasUnpricedUsage ? PulseColors.WarmAmber : null);
        sp.Children.Add(split);
        return DashboardControls.Card(sp, state);
    }

    private static FrameworkElement BuildLifetimeCard(PulseAppState state)
    {
        var life = state.LifetimeStats;
        var unit = state.Preferences.TokenUnitEnum;
        var sp = new StackPanel { Spacing = 10 };
        sp.Children.Add(DashboardControls.Subtle(PulseLocalization.L("累计统计"), 12));
        var grid = new Grid { ColumnSpacing = 10, RowSpacing = 10 };
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        grid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        grid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        DashboardControls.AddStatCell(grid, 0, PulseLocalization.L("近 7 天"), PulseDateHelpers.FormatCompactTokens(life.Tokens7d, unit));
        DashboardControls.AddStatCell(grid, 1, PulseLocalization.L("近 30 天"), PulseDateHelpers.FormatCompactTokens(life.Tokens30d, unit));
        var allCell = new StackPanel { Spacing = 2 };
        allCell.Children.Add(new TextBlock { Text = PulseLocalization.L("历史总计"), FontSize = 11, Opacity = 0.6 });
        allCell.Children.Add(new TextBlock { Text = PulseDateHelpers.FormatCompactTokens(life.AllTimeTokens, unit), FontSize = 15, FontWeight = FontWeights.SemiBold });
        Grid.SetRow(allCell, 1); Grid.SetColumn(allCell, 0); grid.Children.Add(allCell);

        var dayCell = new StackPanel { Spacing = 2 };
        dayCell.Children.Add(new TextBlock { Text = PulseLocalization.L("活跃天数"), FontSize = 11, Opacity = 0.6 });
        dayCell.Children.Add(new TextBlock { Text = $"{life.ActiveDays} · {PulseDateHelpers.FormatCompactTokens(life.AvgDailyTokens, unit)}/d", FontSize = 15, FontWeight = FontWeights.SemiBold });
        Grid.SetRow(dayCell, 1); Grid.SetColumn(dayCell, 1); grid.Children.Add(dayCell);
        sp.Children.Add(grid);

        if (life.TopModels.Count > 0)
        {
            var topLine = string.Join(" · ", life.TopModels.Take(3).Select(m => $"{m.ModelId} ({m.Share * 100:F0}%)"));
            sp.Children.Add(DashboardControls.Subtle(topLine, 11));
        }
        return DashboardControls.Card(sp, state);
    }

    private static FrameworkElement BuildDistributionRow(PulseAppState state, DashboardViewState view)
    {
        var r = state.ActiveReport;
        var dark = DashboardControls.IsDark(state);
        var unit = state.Preferences.TokenUnitEnum;
        var cur = state.Preferences.CurrencyEnum;
        var sp = new StackPanel { Spacing = 10 };

        var header = new Grid();
        header.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        header.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        header.Children.Add(DashboardControls.Heading(PulseLocalization.L("工具与公司分布")));
        var modeSwitch = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 4 };
        var byToolBtn = new Button { Content = PulseLocalization.L("按工具"), FontSize = 11, Padding = new Thickness(8, 3, 8, 3) };
        var byCompBtn = new Button { Content = PulseLocalization.L("按公司"), FontSize = 11, Padding = new Thickness(8, 3, 8, 3) };
        byToolBtn.Click += (_, _) => { view.OverviewByCompany = false; state.NotifyChanged(); };
        byCompBtn.Click += (_, _) => { view.OverviewByCompany = true; state.NotifyChanged(); };
        modeSwitch.Children.Add(byToolBtn);
        modeSwitch.Children.Add(byCompBtn);
        Grid.SetColumn(modeSwitch, 1);
        header.Children.Add(modeSwitch);
        sp.Children.Add(header);

        if (!view.OverviewByCompany)
        {
            if (r.ProviderShares.Count == 0)
            {
                sp.Children.Add(DashboardControls.Subtle(PulseLocalization.L("暂无数据")));
            }
            else foreach (var p in r.ProviderShares.Take(6))
            {
                var row = new Grid { ColumnSpacing = 10 };
                row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(140) });
                row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(120) });
                var nameBtn = new Button
                {
                    Content = new StackPanel
                    {
                        Orientation = Orientation.Horizontal,
                        Spacing = 6,
                        Children = { ProviderIconFactory.Create(p.Provider, 15), new TextBlock { Text = p.Provider.DisplayName(), FontSize = 12 } }
                    },
                    Padding = new Thickness(4, 2, 4, 2),
                    Background = new SolidColorBrush(Microsoft.UI.Colors.Transparent),
                    BorderThickness = new Thickness(0)
                };
                nameBtn.Click += (_, _) => { state.SelectedProviderFilter = p.Provider; _ = state.ReloadReportsAsync(); };
                row.Children.Add(nameBtn);
                var track = new QuotaProgressTrack(p.Share, 0, null, 7, true, false, false);
                Grid.SetColumn(track, 1);
                track.VerticalAlignment = VerticalAlignment.Center;
                row.Children.Add(track);
                row.Children.Add(DashboardControls.MakeCell($"{PulseDateHelpers.FormatCompactTokens(p.TotalTokens, unit)} ({p.Share * 100:F0}%)", 2, true, TextAlignment.Right));
                sp.Children.Add(row);
            }
        }
        else
        {
            if (r.CompanyShares.Count == 0)
            {
                sp.Children.Add(DashboardControls.Subtle(PulseLocalization.L("暂无数据")));
            }
            else foreach (var c in r.CompanyShares.Take(6))
            {
                var row = new Grid { ColumnSpacing = 10 };
                row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(140) });
                row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(150) });
                var btn = new Button
                {
                    Content = new StackPanel
                    {
                        Orientation = Orientation.Horizontal,
                        Spacing = 6,
                        Children =
                        {
                            new Border { Width = 9, Height = 9, CornerRadius = new CornerRadius(5), Background = PulseColors.Brush(PulseColors.ForCompany(c.Company, dark)) },
                            new TextBlock { Text = c.Company.DisplayName(), FontSize = 12 }
                        }
                    },
                    Padding = new Thickness(4, 2, 4, 2),
                    Background = new SolidColorBrush(Microsoft.UI.Colors.Transparent),
                    BorderThickness = new Thickness(0)
                };
                btn.Click += (_, _) => { state.SelectedCompanyFilter = c.Company; _ = state.ReloadReportsAsync(); };
                row.Children.Add(btn);
                var compBar = new Grid { Height = 7, VerticalAlignment = VerticalAlignment.Center };
                var compBg = new Border { CornerRadius = new CornerRadius(3.5), Background = new SolidColorBrush(Color.FromArgb(26, 128, 128, 128)) };
                var compFill = new Border { CornerRadius = new CornerRadius(3.5), Background = PulseColors.Brush(PulseColors.ForCompany(c.Company, dark)), HorizontalAlignment = HorizontalAlignment.Left };
                compBar.Children.Add(compBg);
                compBar.Children.Add(compFill);
                var shareFrac = double.IsFinite(c.Share) ? Math.Clamp(c.Share, 0, 1) : 0;
                compBar.SizeChanged += (_, e) =>
                {
                    if (!double.IsFinite(e.NewSize.Width) || e.NewSize.Width <= 0) return;
                    compFill.Width = shareFrac > 0 ? Math.Max(4, e.NewSize.Width * shareFrac) : 0;
                };
                Grid.SetColumn(compBar, 1);
                row.Children.Add(compBar);
                var costStr = EstimateText.Label(c.EstimatedUsd, c.HasUnpriced ? 1 : 0, Math.Max(c.TotalTokens, 2), cur, state.ExchangeRates);
                row.Children.Add(DashboardControls.MakeCell($"{PulseDateHelpers.FormatCompactTokens(c.TotalTokens, unit)} · {costStr}", 2, true, TextAlignment.Right));
                sp.Children.Add(row);
            }
        }
        return DashboardControls.Card(sp, state);
    }

    private static FrameworkElement BuildTrendCard(PulseAppState state, DashboardViewState view)
    {
        var r = state.ActiveReport;
        var dark = DashboardControls.IsDark(state);
        var unit = state.Preferences.TokenUnitEnum;
        var cur = state.Preferences.CurrencyEnum;
        var slots = DashboardControls.Slots(state);

        var sp = new StackPanel { Spacing = 10 };
        var head = new Grid();
        head.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        head.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        head.Children.Add(DashboardControls.Heading(PulseLocalization.L("用量趋势")));

        var scalesPanel = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 2 };
        foreach (var sc in TrendScaleExtensions.All)
        {
            var btn = new Button
            {
                Content = sc.DisplayName(),
                FontSize = 11,
                Padding = new Thickness(7, 2, 7, 2),
                Background = view.TrendScale == sc ? PulseColors.Brush(Color.FromArgb(42, 51, 140, 237)) : new SolidColorBrush(Microsoft.UI.Colors.Transparent),
                BorderThickness = new Thickness(0)
            };
            btn.Click += (_, _) => { view.TrendScale = sc; state.NotifyChanged(); };
            scalesPanel.Children.Add(btn);
        }
        Grid.SetColumn(scalesPanel, 1);
        head.Children.Add(scalesPanel);
        sp.Children.Add(head);

        var series = TrendSeries.Build(r, view.TrendScale, trimsStart: true);
        var axis = series.ResolvedAxis;
        var cols = axis.TakeLast(Math.Min(90, axis.Count)).Select(bin =>
        {
            var ordered = bin.Sample.Use
                .OrderByDescending(kv => kv.Value.Tokens)
                .Take(4)
                .Select(kv => (kv.Key, (double)kv.Value.Tokens, PulseColors.ForModel(kv.Key, slots, dark)))
                .ToList();
            var label = view.TrendScale.FormatLabel(bin.Start);
            var tip = $"{label}\n{PulseDateHelpers.FormatCompactTokens(bin.Sample.Tokens, unit)} · {bin.Sample.CostLabel(cur, state.ExchangeRates)}";
            return (bin.Id, label, (double)bin.Sample.Tokens, (IReadOnlyList<(string, double, Color)>)ordered, tip, view.PinnedTrendBinId == bin.Id);
        }).ToList();

        var chart = new PulseStackedBarChartControl(cols, id =>
        {
            view.PinnedTrendBinId = view.PinnedTrendBinId == id ? null : id;
            var hit = axis.FirstOrDefault(b => b.Id == id);
            if (hit is not null && hit.Sample.Tokens > 0)
                _ = state.SelectTemporaryIntervalAsync(hit.Start, hit.End, exclusiveEnd: true);
            else state.NotifyChanged();
        }) { Height = 190 };
        sp.Children.Add(chart);

        if (series.Peak is not null)
        {
            sp.Children.Add(DashboardControls.Subtle(
                $"{PulseLocalization.L("峰值")} {view.TrendScale.FormatLabel(series.Peak.Start)}: {PulseDateHelpers.FormatCompactTokens(series.Peak.Sample.Tokens, unit)} · " +
                $"{PulseLocalization.L("活跃均值")} {PulseDateHelpers.FormatCompactTokens(series.AverageActiveTokens, unit)}"));
        }
        return DashboardControls.Card(sp, state);
    }

    private static FrameworkElement BuildHeatmapCard(PulseAppState state, Action<string, ProviderId?> navigate)
    {
        var dark = DashboardControls.IsDark(state);
        var unit = state.Preferences.TokenUnitEnum;
        var sp = new StackPanel { Spacing = 10 };
        sp.Children.Add(DashboardControls.Heading(PulseLocalization.L("活跃热力图")));

        var cellsByDay = state.HeatmapCells.ToDictionary(c => c.Day, StringComparer.Ordinal);
        var today = DateTime.Today;
        var dow = ((int)today.DayOfWeek + 6) % 7;
        var firstMonday = today.AddDays(-dow - 14 * 7);
        var weeks = new List<int[]>(15);
        var tips = new List<string>(15 * 7);
        for (var w = 0; w < 15; w++)
        {
            var col = new int[7];
            for (var d = 0; d < 7; d++)
            {
                var date = firstMonday.AddDays(w * 7 + d);
                var key = date.ToString("yyyy-MM-dd");
                if (date <= today && cellsByDay.TryGetValue(key, out var cell))
                {
                    col[d] = cell.Level;
                    tips.Add($"{key}: {PulseDateHelpers.FormatCompactTokens(cell.TotalTokens, unit)}");
                }
                else tips.Add(key);
            }
            weeks.Add(col);
        }
        var hm = new PulseHeatmapGridControl(weeks, tips, dark, (_, _) => navigate("activity", null)) { Height = 135 };
        sp.Children.Add(hm);
        sp.Children.Add(DashboardControls.Subtle($"{PulseLocalization.L("活跃")} {state.LifetimeStats.ActiveDays} · {PulseLocalization.L("连续")} {state.ActiveReport.CurrentStreak}"));
        return DashboardControls.Card(sp, state);
    }

    private static FrameworkElement BuildDetailsCard(PulseAppState state, DashboardViewState view, Action<string, ProviderId?> navigate)
    {
        var r = state.ActiveReport;
        var cur = state.Preferences.CurrencyEnum;
        var unit = state.Preferences.TokenUnitEnum;
        var sp = new StackPanel { Spacing = 10 };

        var tabs = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6 };
        string[] names = [PulseLocalization.L("每日"), PulseLocalization.L("模型"), PulseLocalization.L("项目"), PulseLocalization.L("对比")];
        for (var i = 0; i < names.Length; i++)
        {
            var idx = i;
            var btn = new Button
            {
                Content = names[i],
                FontSize = 12,
                Padding = new Thickness(10, 4, 10, 4),
                Background = view.OverviewTabIndex == idx ? PulseColors.Brush(Color.FromArgb(40, 51, 140, 237)) : new SolidColorBrush(Microsoft.UI.Colors.Transparent),
                BorderThickness = new Thickness(0)
            };
            btn.Click += (_, _) => { view.OverviewTabIndex = idx; state.NotifyChanged(); };
            tabs.Children.Add(btn);
        }
        sp.Children.Add(tabs);

        var table = new StackPanel { Spacing = 4 };
        if (view.OverviewTabIndex == 0)
        {
            foreach (var b in r.Buckets.OrderByDescending(x => x.StartDate).Take(14))
            {
                var row = new Grid { ColumnSpacing = 8 };
                row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(120) });
                row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(100) });
                row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(90) });
                row.Children.Add(DashboardControls.MakeCell(b.Label, 0, true));
                row.Children.Add(DashboardControls.MakeCell(PulseDateHelpers.FormatCompactTokens(b.TotalTokens, unit), 1, false, TextAlignment.Right));
                row.Children.Add(DashboardControls.MakeCell(EstimateText.Label(b.EstimatedUsd, b.HasUnpriced ? 1 : 0, Math.Max(b.TotalTokens, 2), cur, state.ExchangeRates), 2, false, TextAlignment.Right));
                row.Children.Add(DashboardControls.MakeCell($"{b.EventCount:N0}", 3, false, TextAlignment.Right, PulseColors.CoolSlate));
                table.Children.Add(row);
            }
        }
        else if (view.OverviewTabIndex == 1)
        {
            foreach (var m in r.Models.Take(15))
            {
                var row = new Grid { ColumnSpacing = 8 };
                row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(100) });
                row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(100) });
                row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(70) });
                row.Children.Add(DashboardControls.MakeCell(m.ModelId, 0, true));
                row.Children.Add(DashboardControls.MakeCell(PulseDateHelpers.FormatCompactTokens(m.TotalTokens, unit), 1, false, TextAlignment.Right));
                row.Children.Add(DashboardControls.MakeCell(m.CostLabel(cur, state.ExchangeRates), 2, false, TextAlignment.Right));
                row.Children.Add(DashboardControls.MakeCell($"{m.CacheHitRate * 100:F0}%", 3, false, TextAlignment.Right, PulseColors.CoolSlate));
                table.Children.Add(row);
            }
        }
        else if (view.OverviewTabIndex == 2)
        {
            foreach (var p in r.Projects.Take(15))
            {
                var row = new Grid { ColumnSpacing = 8 };
                row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(100) });
                row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(100) });
                row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(70) });
                var btn = new Button
                {
                    Content = new TextBlock { Text = p.DisplayName, FontSize = 12, TextTrimming = TextTrimming.CharacterEllipsis },
                    Padding = new Thickness(0),
                    Background = new SolidColorBrush(Microsoft.UI.Colors.Transparent),
                    BorderThickness = new Thickness(0)
                };
                btn.Click += (_, _) => { state.SelectedProjectId = p.Id; navigate("sessions", null); };
                row.Children.Add(btn);
                row.Children.Add(DashboardControls.MakeCell(PulseDateHelpers.FormatCompactTokens(p.TotalTokens, unit), 1, false, TextAlignment.Right));
                row.Children.Add(DashboardControls.MakeCell(p.CostLabel(cur, state.ExchangeRates), 2, false, TextAlignment.Right));
                row.Children.Add(DashboardControls.MakeCell($"{p.SessionCount}", 3, false, TextAlignment.Right, PulseColors.CoolSlate));
                table.Children.Add(row);
            }
        }
        else
        {
            foreach (var m in r.Models.Take(12))
            {
                var row = new Grid { ColumnSpacing = 8 };
                row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(90) });
                row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(90) });
                row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(90) });
                row.Children.Add(DashboardControls.MakeCell(m.ModelId, 0, true));
                row.Children.Add(DashboardControls.MakeCell(m.InputRatePerMTok.HasValue ? $"${m.InputRatePerMTok:F2}" : "—", 1, false, TextAlignment.Right));
                row.Children.Add(DashboardControls.MakeCell(m.OutputRatePerMTok.HasValue ? $"${m.OutputRatePerMTok:F2}" : "—", 2, false, TextAlignment.Right));
                row.Children.Add(DashboardControls.MakeCell(m.CostLabel(cur, state.ExchangeRates), 3, true, TextAlignment.Right));
                table.Children.Add(row);
            }
        }
        if (table.Children.Count == 0)
            table.Children.Add(DashboardControls.Subtle(PulseLocalization.L("暂无数据")));
        sp.Children.Add(table);
        return DashboardControls.Card(sp, state);
    }

    private static FrameworkElement BuildCompactQuotasCard(PulseAppState state, Action<string, ProviderId?> navigate)
    {
        var sp = new StackPanel { Spacing = 8 };
        var head = new Grid();
        head.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        head.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        head.Children.Add(DashboardControls.Heading(PulseLocalization.L("剩余额度")));
        var link = new Button { Content = PulseLocalization.L("查看"), FontSize = 11, Padding = new Thickness(8, 2, 8, 2) };
        link.Click += (_, _) => navigate("quotas", null);
        Grid.SetColumn(link, 1);
        head.Children.Add(link);
        sp.Children.Add(head);

        var showRem = state.Preferences.ShowRemainingMode;
        var now = DateTimeOffset.Now;
        var shown = 0;
        foreach (var pid in state.TrackedQuotaProviders.Take(3))
        {
            if (!state.QuotaStates.TryGetValue(pid, out var st) || st.DisplayWindows.Count == 0) continue;
            var w = st.DisplayWindows[0];
            var val = showRem ? w.EffectiveRemainingPercent : w.EffectiveUsedPercent;
            if (!val.HasValue) continue;
            var r = new Grid { ColumnSpacing = 8 };
            r.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(110) });
            r.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            r.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(48) });
            r.Children.Add(DashboardControls.MakeCell(pid.DisplayName(), 0, true));
            var bar = new QuotaProgressTrack(val.Value / 100.0, (w.EffectiveUsedPercent ?? 0) / 100.0, w.ExpectedUsedFraction(now), 6, showRem, w.IsAtRisk(now), st.Health.Status == ProviderHealthStatus.Stale);
            bar.VerticalAlignment = VerticalAlignment.Center;
            Grid.SetColumn(bar, 1);
            r.Children.Add(bar);
            r.Children.Add(DashboardControls.MakeCell($"{val.Value:F0}%", 2, true, TextAlignment.Right));
            sp.Children.Add(r);
            shown++;
        }
        if (shown == 0)
            sp.Children.Add(DashboardControls.Subtle(PulseLocalization.L("暂无配额数据")));
        return DashboardControls.Card(sp, state);
    }
}
