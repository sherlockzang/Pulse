using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Pulse.Core.Aggregation;
using Pulse.Core.Domain;
using Pulse.Core.Localization;
using Pulse.Windows.App.Controls;
using Pulse.Windows.App.State;
using Windows.UI;

namespace Pulse.Windows.App.Views.Dashboard;

public static class SessionsPage
{
    public static UIElement Build(PulseAppState state, DashboardViewState view)
    {
        var r = state.ActiveReport;
        var scan = state.ActiveSessionScan;
        var cur = state.Preferences.CurrencyEnum;
        var unit = state.Preferences.TokenUnitEnum;
        var dark = DashboardControls.IsDark(state);

        var root = new Grid { Padding = new Thickness(20, 8, 20, 20), ColumnSpacing = 14, RowSpacing = 10 };
        root.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        root.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
        root.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1.15, GridUnitType.Star) });
        root.ColumnDefinitions.Add(new ColumnDefinition { Width = state.Preferences.ShowInspector ? new GridLength(1, GridUnitType.Star) : new GridLength(0) });

        var listPanel = new StackPanel { Spacing = 6 };
        var scrollList = new ScrollViewer { Content = listPanel };
        var inspHost = new ContentPresenter();
        var inspScroll = new ScrollViewer { Content = inspHost };

        void RenderListAndInspector()
        {
            var sourceSessions = state.UnfilteredRangeReport.Sessions.Count > 0
                ? state.UnfilteredRangeReport.Sessions
                : state.ActiveReport.Sessions;
            var filtered = sourceSessions
                .Where(s => !state.SelectedProviderFilter.HasValue || s.Provider == state.SelectedProviderFilter.Value)
                .Where(s => string.IsNullOrEmpty(state.SelectedProjectId)
                    || string.Equals(s.ProjectKey, state.SelectedProjectId, StringComparison.OrdinalIgnoreCase)
                    || string.Equals(s.ProjectDisplayName, state.SelectedProjectId, StringComparison.OrdinalIgnoreCase))
                .Where(s => s.Matches(state.SelectedModelFilter, state.SelectedCompanyFilter, state.ProjectSearchQuery))
                .Where(s => !view.ActiveSessionFlag.HasValue || scan.Contains(s, view.ActiveSessionFlag.Value));
            filtered = view.SessionSortIndex switch
            {
                1 => filtered.OrderByDescending(s => s.TotalTokens),
                2 => filtered.OrderByDescending(s => s.EstimatedUsd),
                3 => filtered.OrderByDescending(s => s.CacheHitRate),
                _ => filtered.OrderByDescending(s => s.LastActive)
            };
            var sessions = filtered.ToList();

            listPanel.Children.Clear();
            if (sessions.Count == 0)
            {
                listPanel.Children.Add(DashboardControls.Card(DashboardControls.Subtle(PulseLocalization.L("暂无符合条件的会话")), state));
            }
            else
            {
                foreach (var s in sessions)
                {
                    var isSelected = s.Id == view.SelectedSessionId;
                    var flags = scan.Flags(s);
                    var itemSp = new StackPanel { Spacing = 4 };
                    var head = new Grid { ColumnSpacing = 8 };
                    head.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                    head.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                    head.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                    head.Children.Add(ProviderIconFactory.Create(s.Provider, 16));
                    head.Children.Add(DashboardControls.MakeCell(s.ProjectDisplayName, 1, true));
                    head.Children.Add(DashboardControls.MakeCell(PulseDateHelpers.FormatCompactTokens(s.TotalTokens, unit), 2, true, TextAlignment.Right));
                    itemSp.Children.Add(head);

                    var meta = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6 };
                    meta.Children.Add(DashboardControls.Subtle($"{s.PrimaryModel} · {EstimateText.Label(s.EstimatedUsd, s.UnpricedTokens, s.TotalTokens, cur, state.ExchangeRates)}", 11));
                    foreach (var f in flags.Take(2))
                        meta.Children.Add(DashboardControls.Badge(f.Title(), f == SessionFlag.Unpriced ? PulseColors.CoralRose : PulseColors.WarmAmber, 9.5));
                    itemSp.Children.Add(meta);

                    var card = new Border
                    {
                        CornerRadius = new CornerRadius(8),
                        Padding = new Thickness(10, 8, 10, 8),
                        Background = isSelected ? PulseColors.Brush(Color.FromArgb(40, 51, 140, 237)) : PulseColors.SurfaceCardBrush(dark),
                        BorderBrush = isSelected ? PulseColors.Brush(PulseColors.Sapphire) : PulseColors.SurfaceStrokeBrush(dark),
                        BorderThickness = new Thickness(1),
                        Child = itemSp
                    };
                    var sid = s.Id;
                    card.Tapped += (_, _) => { view.SelectedSessionId = sid; RenderListAndInspector(); };
                    listPanel.Children.Add(card);
                }
            }

            if (state.Preferences.ShowInspector)
            {
                var selected = sessions.FirstOrDefault(s => s.Id == view.SelectedSessionId) ?? sessions.FirstOrDefault();
                inspHost.Content = BuildInspector(selected, state, scan, cur, unit, dark);
            }
        }

        // Top combined filter + SessionScan flag chips bar
        var topStack = new StackPanel { Spacing = 8 };
        var bar = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
        var searchBox = new TextBox
        {
            Name = "SessionsSearchBox",
            PlaceholderText = PulseLocalization.L("搜索"),
            Text = state.ProjectSearchQuery,
            Width = 220
        };
        searchBox.TextChanged += (_, _) =>
        {
            state.ProjectSearchQuery = searchBox.Text;
            RenderListAndInspector();
        };
        bar.Children.Add(searchBox);

        var sortBox = new ComboBox
        {
            ItemsSource = new[] { PulseLocalization.L("最近"), "Tokens", PulseLocalization.L("费用"), PulseLocalization.L("缓存命中率") },
            SelectedIndex = view.SessionSortIndex,
            Width = 120
        };
        sortBox.SelectionChanged += (_, _) => { view.SessionSortIndex = Math.Max(0, sortBox.SelectedIndex); RenderListAndInspector(); };
        bar.Children.Add(sortBox);

        foreach (var flag in SessionFlagExtensions.All)
        {
            var cnt = scan.Count(flag);
            var active = view.ActiveSessionFlag == flag;
            var btn = new Button
            {
                Content = $"{flag.Title()} ({cnt})",
                FontSize = 11,
                Padding = new Thickness(8, 4, 8, 4),
                Background = active ? PulseColors.Brush(Color.FromArgb(48, 51, 140, 237)) : PulseColors.ControlFillBrush(dark)
            };
            ToolTipService.SetToolTip(btn, scan.Summary(flag));
            btn.Click += (_, _) => { view.ActiveSessionFlag = active ? null : flag; state.NotifyChanged(); };
            bar.Children.Add(btn);
        }
        topStack.Children.Add(bar);

        // Removable active filter chips
        var chips = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6 };
        if (state.SelectedProviderFilter.HasValue)
            chips.Children.Add(DashboardControls.FilterChip(state.SelectedProviderFilter.Value.DisplayName(), () => { state.SelectedProviderFilter = null; _ = state.ReloadReportsAsync(); }, dark));
        if (state.SelectedCompanyFilter.HasValue)
            chips.Children.Add(DashboardControls.FilterChip(state.SelectedCompanyFilter.Value.DisplayName(), () => { state.SelectedCompanyFilter = null; _ = state.ReloadReportsAsync(); }, dark));
        if (!string.IsNullOrEmpty(state.SelectedModelFilter))
            chips.Children.Add(DashboardControls.FilterChip(state.SelectedModelFilter, () => { state.SelectedModelFilter = null; _ = state.ReloadReportsAsync(); }, dark));
        if (!string.IsNullOrEmpty(state.SelectedProjectId))
            chips.Children.Add(DashboardControls.FilterChip(state.SelectedProjectId, () => { state.SelectedProjectId = null; _ = state.ReloadReportsAsync(); }, dark));
        if (chips.Children.Count > 0) topStack.Children.Add(chips);

        Grid.SetColumnSpan(topStack, 2);
        root.Children.Add(topStack);

        Grid.SetRow(scrollList, 1);
        root.Children.Add(scrollList);

        if (state.Preferences.ShowInspector)
        {
            Grid.SetRow(inspScroll, 1);
            Grid.SetColumn(inspScroll, 1);
            root.Children.Add(inspScroll);
        }

        RenderListAndInspector();
        return root;
    }

    private static UIElement BuildInspector(SessionSummary? s, PulseAppState state, SessionScan scan, CurrencyCode cur, TokenUnitStyle unit, bool dark)
    {
        if (s is null)
            return DashboardControls.Card(DashboardControls.Subtle(PulseLocalization.L("暂无数据")), state);

        var sp = new StackPanel { Spacing = 12 };
        sp.Children.Add(DashboardControls.Heading(s.ProjectDisplayName, 16));
        sp.Children.Add(DashboardControls.Subtle($"{s.Provider.DisplayName()} · {s.SessionId}", 11));

        // 2x3 KPI grid
        var kpi = new Grid { ColumnSpacing = 10, RowSpacing = 10 };
        for (var i = 0; i < 3; i++) kpi.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        kpi.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        kpi.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        DashboardControls.AddStatCell(kpi, 0, "Tokens", PulseDateHelpers.FormatCompactTokens(s.TotalTokens, unit));
        DashboardControls.AddStatCell(kpi, 1, "API", EstimateText.Label(s.EstimatedUsd, s.UnpricedTokens, s.TotalTokens, cur, state.ExchangeRates));
        DashboardControls.AddStatCell(kpi, 2, PulseLocalization.L("缓存命中率"), $"{s.CacheHitRate * 100:F1}%");
        var turnsText = s.Provider.RecordsTurns() ? s.TurnCount.ToString() : PulseLocalization.L("未记录");
        var compText = s.Provider.RecordsCompaction() ? s.CompactionCount.ToString() : PulseLocalization.L("未记录");
        var row2c0 = new StackPanel { Spacing = 2, Children = { DashboardControls.Subtle(PulseLocalization.L("调用次数")), new TextBlock { Text = $"{s.EventCount:N0}", FontSize = 14, FontWeight = FontWeights.SemiBold } } };
        var row2c1 = new StackPanel { Spacing = 2, Children = { DashboardControls.Subtle(PulseLocalization.L("轮次")), new TextBlock { Text = turnsText, FontSize = 14, FontWeight = FontWeights.SemiBold } } };
        var row2c2 = new StackPanel { Spacing = 2, Children = { DashboardControls.Subtle(PulseLocalization.L("压缩")), new TextBlock { Text = compText, FontSize = 14, FontWeight = FontWeights.SemiBold } } };
        Grid.SetRow(row2c0, 1); Grid.SetColumn(row2c0, 0); kpi.Children.Add(row2c0);
        Grid.SetRow(row2c1, 1); Grid.SetColumn(row2c1, 1); kpi.Children.Add(row2c1);
        Grid.SetRow(row2c2, 1); Grid.SetColumn(row2c2, 2); kpi.Children.Add(row2c2);
        sp.Children.Add(kpi);

        // Accurate token composition bar (GeneratedTokens / no reasoning double-count)
        var nonReasonOut = Math.Max(0, s.OutputTokens - s.ReasoningTokens);
        var parts = new (string Label, long Value, Color Color)[]
        {
            (PulseLocalization.L("输入"), s.FreshInputTokens, PulseColors.SeriesColor(0, dark)),
            (PulseLocalization.L("缓存读"), s.CachedInputTokens, PulseColors.SeriesColor(2, dark)),
            (PulseLocalization.L("缓存写"), s.CacheWriteTokens, PulseColors.SeriesColor(3, dark)),
            (PulseLocalization.L("输出"), nonReasonOut, PulseColors.SeriesColor(5, dark)),
            (PulseLocalization.L("推理"), s.ReasoningTokens, PulseColors.SeriesColor(6, dark))
        };
        var partSum = Math.Max(1.0, parts.Sum(p => p.Value));
        var barGrid = new Grid { Height = 10 };
        for (var i = 0; i < parts.Length; i++)
        {
            if (parts[i].Value <= 0) continue;
            barGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(parts[i].Value / partSum, GridUnitType.Star) });
            var b = new Border { Background = PulseColors.Brush(parts[i].Color) };
            ToolTipService.SetToolTip(b, $"{parts[i].Label}: {PulseDateHelpers.FormatCompactTokens(parts[i].Value, unit)}");
            Grid.SetColumn(b, barGrid.ColumnDefinitions.Count - 1);
            barGrid.Children.Add(b);
        }
        sp.Children.Add(barGrid);

        // Flag reasons
        foreach (var f in scan.Flags(s))
            sp.Children.Add(DashboardControls.Badge($"{f.Title()}: {scan.Reason(f, s, unit)}", PulseColors.WarmAmber, 10.5));

        // Models used
        sp.Children.Add(DashboardControls.Heading(PulseLocalization.L("模型"), 13));
        foreach (var m in s.ModelsUsed)
        {
            var mr = new Grid { ColumnSpacing = 8 };
            mr.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            mr.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            mr.Children.Add(DashboardControls.MakeCell(m.ModelId, 0));
            mr.Children.Add(DashboardControls.MakeCell($"{PulseDateHelpers.FormatCompactTokens(m.Tokens, unit)} · {m.CostLabel(cur, state.ExchangeRates)}", 1, true, TextAlignment.Right));
            sp.Children.Add(mr);
        }

        // Actions
        var actions = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
        if (!string.IsNullOrEmpty(s.ProjectPath))
        {
            var openBtn = new Button { Content = PulseLocalization.L("打开目录"), FontSize = 11 };
            openBtn.Click += (_, _) => { try { System.Diagnostics.Process.Start(new System.Diagnostics.ProcessStartInfo(s.ProjectPath) { UseShellExecute = true }); } catch { } };
            actions.Children.Add(openBtn);
            var copyPath = new Button { Content = PulseLocalization.L("复制路径"), FontSize = 11 };
            copyPath.Click += (_, _) => DashboardControls.CopyText(s.ProjectPath);
            actions.Children.Add(copyPath);
        }
        var copyId = new Button { Content = PulseLocalization.L("复制 ID"), FontSize = 11 };
        copyId.Click += (_, _) => DashboardControls.CopyText(s.SessionId);
        actions.Children.Add(copyId);
        sp.Children.Add(actions);

        return DashboardControls.Card(sp, state);
    }
}
