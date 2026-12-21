using System.Globalization;
using Microsoft.UI;
using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Pulse.Core.Aggregation;
using Pulse.Core.Domain;
using Pulse.Core.Storage;
using Pulse.Windows.App.Controls;
using Pulse.Windows.App.State;
using Windows.ApplicationModel.DataTransfer;
using Windows.Storage.Pickers;
using Windows.UI;
using WinRT.Interop;

namespace Pulse.Windows.App.Views;

/// <summary>
/// Full native WinUI 3 implementations of all 6 Dashboard pages matching Pulse macOS v2.6.2:
/// Overview, Quotas, Sessions &amp; Projects, Activity &amp; Heatmap, Costs &amp; Subscriptions, Insights &amp; Diagnostics.
/// </summary>
public static class DashboardPageBuilder
{
    private static int _overviewTabIndex;
    private static int _insightsTabIndex;
    private static bool _overviewByCompany;
    private static int _dailyPage;
    private static string? _selectedSessionId;
    private static int _sessionSortIndex;
    private static DateTime _activityDay = DateTime.Today;
    private static bool _trendZoomExpanded;
    private static TrendScale _trendScale = TrendScale.Day;
    private static string? _pinnedTrendBinId;
    private static string? _inspectedDayKey;
    private static int _projectSortIndex; // 0=tokens,1=cost,2=sessions,3=days,4=name
    private static int _projectTopN = 10; // 0=all

    private static bool IsDark(PulseAppState state) => state.Preferences.AppearanceEnum switch
    {
        AppAppearanceMode.Light => false,
        AppAppearanceMode.Dark => true,
        _ => Application.Current.RequestedTheme == ApplicationTheme.Dark
    };

    public static UIElement BuildPage(
        string pageKey,
        PulseAppState state,
        Action<string, ProviderId?> navigate,
        Action openSettings,
        Action<string> openPricingDraft)
    {
        return pageKey switch
        {
            "quotas" => BuildQuotasPage(state, navigate, openSettings),
            "sessions" => BuildSessionsPage(state),
            "activity" => BuildActivityPage(state, navigate),
            "costs" => BuildCostsPage(state, () => openPricingDraft("")),
            "insights" => BuildInsightsPage(state),
            _ => BuildOverviewPage(state, navigate, openPricingDraft)
        };
    }

    private static Brush ResolveBrush(string key, Color fallback) =>
        Application.Current.Resources.TryGetValue(key, out var obj) && obj is Brush b
            ? b
            : new SolidColorBrush(fallback);

    private static Border Card(UIElement child, PulseAppState state, double padding = 16)
    {
        var dark = IsDark(state);
        return new Border
        {
            CornerRadius = new CornerRadius(10),
            Padding = new Thickness(padding),
            Background = ResolveBrush("CardBackgroundFillColorDefaultBrush", dark ? Color.FromArgb(22, 255, 255, 255) : Color.FromArgb(190, 255, 255, 255)),
            BorderBrush = ResolveBrush("CardStrokeColorDefaultBrush", dark ? Color.FromArgb(38, 255, 255, 255) : Color.FromArgb(28, 0, 0, 0)),
            BorderThickness = new Thickness(1),
            Child = child
        };
    }

    private static Border Card(UIElement child, double padding = 16) => new()
    {
        CornerRadius = new CornerRadius(10),
        Padding = new Thickness(padding),
        Background = ResolveBrush("CardBackgroundFillColorDefaultBrush", Color.FromArgb(18, 128, 128, 128)),
        BorderBrush = ResolveBrush("CardStrokeColorDefaultBrush", Color.FromArgb(38, 128, 128, 128)),
        BorderThickness = new Thickness(1),
        Child = child
    };

    private static TextBlock Heading(string text, double size = 14) => new()
    {
        Text = text,
        FontSize = size,
        FontWeight = FontWeights.SemiBold
    };

    private static TextBlock Subtle(string text, double size = 11) => new()
    {
        Text = text,
        FontSize = size,
        Opacity = 0.65,
        TextWrapping = TextWrapping.Wrap
    };

    // =========================================================================
    // 1. 总览 (Overview)
    // =========================================================================
    private static UIElement BuildOverviewPage(PulseAppState state, Action<string, ProviderId?> navigate, Action<string> openPricingDraft)
    {
        var r = state.ActiveReport;
        var cur = state.Preferences.CurrencyEnum;
        var unit = state.Preferences.TokenUnitEnum;
        var root = new StackPanel { Spacing = 14, Padding = new Thickness(20, 8, 20, 24) };

        // Row 1: Equal-width Bento Pair (Hero Summary + Lifetime Stats)
        var row1 = new Grid { ColumnSpacing = 14 };
        row1.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        row1.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });

        var heroStack = new StackPanel { Spacing = 10 };
        heroStack.Children.Add(Subtle(state.SelectedProviderFilter.HasValue
            ? $"Token 总量 · {state.SelectedProviderFilter.Value.DisplayName()}"
            : "Token 总量", 12));
        var kpiRow = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 12, VerticalAlignment = VerticalAlignment.Bottom };
        kpiRow.Children.Add(new TextBlock { Text = PulseDateHelpers.FormatCompactTokens(r.Cost.TotalTokens, unit), FontSize = 36, FontWeight = FontWeights.Bold });
        kpiRow.Children.Add(new TextBlock { Text = $"API {r.Cost.FormatEstimateLabel(cur, state.ExchangeRates)}", FontSize = 18, FontWeight = FontWeights.SemiBold, Foreground = PulseColors.Brush(PulseColors.Emerald), Margin = new Thickness(0, 0, 0, 5) });
        heroStack.Children.Add(kpiRow);
        heroStack.Children.Add(Subtle($"缓存估省 {PulseDateHelpers.FormatCurrency(r.Cost.CacheSavingsUsd, cur, state.ExchangeRates)} · 命中率 {(r.Cost.CacheHitRate * 100):F1}% · {r.EventCount:N0} 次调用 · {r.Models.Count} 个模型", 11));

        var splitGrid = new Grid { ColumnSpacing = 10 };
        for (var i = 0; i < 4; i++) splitGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        AddStatCell(splitGrid, 0, "输入", PulseDateHelpers.FormatCompactTokens(r.Cost.FreshInputTokens + r.Cost.CachedInputTokens, unit));
        AddStatCell(splitGrid, 1, "缓存命中", PulseDateHelpers.FormatCompactTokens(r.Cost.CachedInputTokens, unit));
        AddStatCell(splitGrid, 2, "输出", PulseDateHelpers.FormatCompactTokens(r.Cost.OutputTokens, unit));
        AddStatCell(splitGrid, 3, "定价覆盖", $"{(r.Cost.CoverageRatio * 100):F1}%", r.Cost.HasUnpricedUsage ? PulseColors.WarmAmber : null);
        heroStack.Children.Add(splitGrid);
        row1.Children.Add(Card(heroStack));

        var life = state.LifetimeStats;
        var lifeStack = new StackPanel { Spacing = 10 };
        lifeStack.Children.Add(Subtle("历史统计（全部工具 · 不随筛选变化）", 12));
        var lgrid = new Grid { ColumnSpacing = 12, RowSpacing = 10 };
        lgrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        lgrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        lgrid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        lgrid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        AddStatGridCell(lgrid, 0, 0, "近 7 天", PulseDateHelpers.FormatCompactTokens(life.Tokens7d, unit));
        AddStatGridCell(lgrid, 0, 1, "近 30 天", PulseDateHelpers.FormatCompactTokens(life.Tokens30d, unit));
        AddStatGridCell(lgrid, 1, 0, "历史活跃日均", PulseDateHelpers.FormatCompactTokens(life.AvgDailyTokens, unit));
        AddStatGridCell(lgrid, 1, 1, "累计活跃", $"{life.ActiveDays} 天");
        lifeStack.Children.Add(lgrid);
        foreach (var m in life.TopModels.Take(3))
        {
            var mr = new Grid();
            mr.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            mr.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            mr.Children.Add(new TextBlock { Text = m.ModelId, FontSize = 11, TextTrimming = TextTrimming.CharacterEllipsis });
            var pct = new TextBlock { Text = $"{(m.Share * 100):F1}%", FontSize = 11, Opacity = 0.7 };
            Grid.SetColumn(pct, 1);
            mr.Children.Add(pct);
            lifeStack.Children.Add(mr);
        }
        lifeStack.Children.Add(Subtle($"始于 {life.FirstUsedDay ?? "—"} · 共 {life.TotalSessions:N0} 会话 / {life.TotalEvents:N0} 次调用", 10));
        var lifeCard = Card(lifeStack);
        Grid.SetColumn(lifeCard, 1);
        row1.Children.Add(lifeCard);
        root.Children.Add(row1);

        // Row 2: Distribution cards (By Tool / By Company toggle — no nested GridView hijacking scroll!)
        if (r.ProviderShares.Count > 0 || r.CompanyShares.Count > 0)
        {
            var distStack = new StackPanel { Spacing = 8 };
            var distHeader = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 10 };
            distHeader.Children.Add(Heading("用量分布（点击筛选）", 13));
            var byToolBtn = new Button { Content = "按工具", FontSize = 11, Padding = new Thickness(8, 2, 8, 2), Background = !_overviewByCompany ? new SolidColorBrush(Color.FromArgb(64, 76, 141, 246)) : null };
            var byCompBtn = new Button { Content = "按公司", FontSize = 11, Padding = new Thickness(8, 2, 8, 2), Background = _overviewByCompany ? new SolidColorBrush(Color.FromArgb(64, 76, 141, 246)) : null };
            byToolBtn.Click += (_, _) => { _overviewByCompany = false; state.NotifyChanged(); };
            byCompBtn.Click += (_, _) => { _overviewByCompany = true; state.NotifyChanged(); };
            distHeader.Children.Add(byToolBtn);
            distHeader.Children.Add(byCompBtn);
            distStack.Children.Add(distHeader);

            var tileHost = new Grid { ColumnSpacing = 8, RowSpacing = 8 };
            var tiles = new List<FrameworkElement>();
            if (!_overviewByCompany)
            {
                tiles.Add(MakeShareTile(null, "全部工具", 1.0, r.Cost.FormatEstimateLabel(cur, state.ExchangeRates), $"{r.Models.Count} 个模型", () =>
                {
                    state.SelectedProviderFilter = null;
                    _ = state.ReloadReportsAsync();
                }));
                foreach (var ps in r.ProviderShares)
                {
                    var pCopy = ps.Provider;
                    var est = ps.TotalTokens <= 0 ? "—" : (ps.EstimatedUsd <= 0 && ps.HasUnpriced ? "未定价" : (ps.HasUnpriced ? "≥ " : "") + PulseDateHelpers.FormatCurrency(ps.EstimatedUsd, cur, state.ExchangeRates));
                    tiles.Add(MakeShareTile(pCopy, pCopy.DisplayName(), ps.Share, est, $"{ps.ModelCount} 个模型", () =>
                    {
                        state.SelectedProviderFilter = state.SelectedProviderFilter == pCopy ? null : pCopy;
                        _ = state.ReloadReportsAsync();
                    }));
                }
            }
            else
            {
                foreach (var cs in r.CompanyShares)
                {
                    var cCopy = cs.Company;
                    var est = cs.TotalTokens <= 0 ? "—" : (cs.EstimatedUsd <= 0 && cs.HasUnpriced ? "未定价" : (cs.HasUnpriced ? "≥ " : "") + PulseDateHelpers.FormatCurrency(cs.EstimatedUsd, cur, state.ExchangeRates));
                    var label = state.SelectedCompanyFilter == cCopy ? $"{cCopy.DisplayName()} ✓" : cCopy.DisplayName();
                    tiles.Add(MakeShareTile(null, label, cs.Share, est, $"{cs.ModelCount} 个模型 · 命中 {(cs.CacheHitRate * 100):F0}%", () =>
                    {
                        state.SelectedCompanyFilter = state.SelectedCompanyFilter == cCopy ? null : cCopy;
                        _ = state.ReloadReportsAsync();
                    }));
                }
            }
            var cols = Math.Min(5, Math.Max(1, tiles.Count));
            for (var c = 0; c < cols; c++) tileHost.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            var rows = (int)Math.Ceiling(tiles.Count / (double)cols);
            for (var rw = 0; rw < rows; rw++) tileHost.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            for (var i = 0; i < tiles.Count; i++)
            {
                Grid.SetColumn(tiles[i], i % cols);
                Grid.SetRow(tiles[i], i / cols);
                tileHost.Children.Add(tiles[i]);
            }
            distStack.Children.Add(tileHost);
            root.Children.Add(distStack);
        }

        // Row 3: Trend chart + 15-week Monday-start heatmap
        var row3 = new Grid { ColumnSpacing = 14 };
        row3.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1.2, GridUnitType.Star) });
        row3.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });

        var trendHost = new StackPanel { Spacing = 8 };
        var trendHdr = new Grid();
        trendHdr.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        trendHdr.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        trendHdr.Children.Add(Heading("使用趋势", 13));
        var zoomBtn = new Button { Content = _trendZoomExpanded ? "收起放大分析" : "放大分析", FontSize = 11, Padding = new Thickness(8, 2, 8, 2) };
        zoomBtn.Click += (_, _) => { _trendZoomExpanded = !_trendZoomExpanded; state.NotifyChanged(); };
        Grid.SetColumn(zoomBtn, 1);
        trendHdr.Children.Add(zoomBtn);
        trendHost.Children.Add(trendHdr);

        if (!_trendZoomExpanded)
        {
            var bars = r.Buckets.TakeLast(45).Select(b => (
                b.Id, b.Label, (double)b.TotalTokens, PulseColors.Sapphire,
                $"{b.Label}\n{PulseDateHelpers.FormatCompactTokens(b.TotalTokens, unit)} · {b.EventCount} 次")).ToList();
            trendHost.Children.Add(new PulseBarChartControl(bars, id => { state.SelectedBucketId = id; navigate("sessions", state.SelectedProviderFilter); }) { Height = 160 });
        }
        else
        {
            trendHost.Children.Add(BuildZoomableTrendPanel(r, state, unit, cur, navigate));
        }
        row3.Children.Add(Card(trendHost, state));

        var hmStack = new StackPanel { Spacing = 8 };
        hmStack.Children.Add(Heading("近 15 周热力图（周一为起始 · 点击查看日详情）", 13));
        var hmCells15 = state.FullCalendarHeatmapMode ? state.HeatmapCells : (r.ResolvedFilteredDays.Count > 0 ? r.ResolvedFilteredDays : state.HeatmapCells);
        var (weeks15, labels15) = BuildMondayWeeksWithLabels(hmCells15, 15, unit);
        hmStack.Children.Add(new PulseHeatmapGridControl(weeks15, labels15, isDark: IsDark(state), (col, rowIdx) =>
        {
            var idx = col * 7 + rowIdx;
            if (idx >= 0 && idx < labels15.Count && labels15[idx].Length >= 10)
            {
                _inspectedDayKey = labels15[idx][..10];
                if (DateTime.TryParseExact(_inspectedDayKey, "yyyy-MM-dd", CultureInfo.InvariantCulture, DateTimeStyles.None, out var d))
                    _activityDay = d;
                state.NotifyChanged();
            }
        }) { Height = 135 });
        if (!string.IsNullOrEmpty(_inspectedDayKey))
            hmStack.Children.Add(BuildHeatmapDayInspector(r, state, _inspectedDayKey, unit, cur, navigate));
        var actBtn = new HyperlinkButton { Content = "查看全年热力图与 24h 回溯 →", Padding = new Thickness(0) };
        actBtn.Click += (_, _) => navigate("activity", null);
        hmStack.Children.Add(actBtn);
        var hmCard = Card(hmStack, state);
        Grid.SetColumn(hmCard, 1);
        row3.Children.Add(hmCard);
        root.Children.Add(row3);

        // Row 4: Bottom Detail Tables (Daily / Models / Projects / Comparison) — preserves active sub-tab across refreshes!
        var tabView = new TabView { IsAddTabButtonVisible = false, MinHeight = 280 };
        tabView.TabItems.Add(new TabViewItem { Header = "每日细目", IsClosable = false, Content = BuildDailyTable(r.Buckets, unit, state, navigate) });
        tabView.TabItems.Add(new TabViewItem { Header = "模型明细", IsClosable = false, Content = BuildModelsTable(r.Models, unit, cur, state.ExchangeRates, openPricingDraft) });
        tabView.TabItems.Add(new TabViewItem { Header = "项目用量", IsClosable = false, Content = BuildProjectsTable(r.Projects, unit, cur, state.ExchangeRates, state, navigate) });
        tabView.TabItems.Add(new TabViewItem { Header = "对比分析", IsClosable = false, Content = BuildComparisonTable(r, unit, cur, state.ExchangeRates) });
        tabView.SelectedIndex = Math.Clamp(_overviewTabIndex, 0, 3);
        tabView.SelectionChanged += (_, _) => _overviewTabIndex = tabView.SelectedIndex;
        root.Children.Add(Card(tabView, state, 8));

        return new ScrollViewer { Content = root };
    }

    private static FrameworkElement MakeShareTile(ProviderId? pid, string title, double share, string apiLabel, string sub, Action onClick)
    {
        var st = new StackPanel { Spacing = 4, Width = 156 };
        var top = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6 };
        if (pid.HasValue) top.Children.Add(ProviderIconFactory.Create(pid.Value, 15, true));
        top.Children.Add(new TextBlock { Text = title, FontSize = 12, FontWeight = FontWeights.SemiBold });
        st.Children.Add(top);
        st.Children.Add(new TextBlock { Text = $"{(share * 100):F1}%", FontSize = 18, FontWeight = FontWeights.Bold });
        st.Children.Add(new TextBlock { Text = $"{apiLabel} · {sub}", FontSize = 10, Opacity = 0.7 });
        var btn = new Button { Content = st, Padding = new Thickness(12, 10, 12, 10), HorizontalContentAlignment = HorizontalAlignment.Left };
        btn.Click += (_, _) => onClick();
        return btn;
    }

    private static UIElement BuildDailyTable(IReadOnlyList<TimeBucketSummary> buckets, TokenUnitStyle unit, PulseAppState state, Action<string, ProviderId?> nav)
    {
        const int pageSize = 10;
        var ordered = buckets.Reverse().ToList();
        var totalPages = Math.Max(1, (int)Math.Ceiling(ordered.Count / (double)pageSize));
        _dailyPage = Math.Clamp(_dailyPage, 0, totalPages - 1);

        var list = new StackPanel { Spacing = 2, Padding = new Thickness(4) };
        var header = new Grid { ColumnSpacing = 8, Padding = new Thickness(6, 4, 6, 6) };
        for (var i = 0; i < 6; i++) header.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(i == 0 ? 1.3 : 1, GridUnitType.Star) });
        header.Children.Add(Subtle("日期", 11));
        AddHeaderCell(header, 1, "总计");
        AddHeaderCell(header, 2, "输入");
        AddHeaderCell(header, 3, "缓存");
        AddHeaderCell(header, 4, "输出");
        AddHeaderCell(header, 5, "调用");
        list.Children.Add(header);
        list.Children.Add(new Border { Height = 1, Background = new SolidColorBrush(Color.FromArgb(30, 128, 128, 128)) });

        foreach (var b in ordered.Skip(_dailyPage * pageSize).Take(pageSize))
        {
            var row = new Grid { ColumnSpacing = 8, Padding = new Thickness(6, 6, 6, 6), CornerRadius = new CornerRadius(5), Background = new SolidColorBrush(Colors.Transparent) };
            for (var i = 0; i < 6; i++) row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(i == 0 ? 1.3 : 1, GridUnitType.Star) });
            row.Children.Add(new TextBlock { Text = b.Id, FontSize = 12 });
            AddCell(row, 1, PulseDateHelpers.FormatCompactTokens(b.TotalTokens, unit), true);
            AddCell(row, 2, PulseDateHelpers.FormatCompactTokens(b.FreshInputTokens, unit));
            AddCell(row, 3, PulseDateHelpers.FormatCompactTokens(b.CachedInputTokens, unit));
            AddCell(row, 4, PulseDateHelpers.FormatCompactTokens(b.OutputTokens, unit));
            AddCell(row, 5, $"{b.EventCount} 次");
            var bId = b.Id;
            AttachHoverRow(row);
            row.Tapped += (_, _) => { state.SelectedBucketId = bId; nav("activity", state.SelectedProviderFilter); };
            list.Children.Add(row);
        }
        if (totalPages > 1)
        {
            var pager = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, HorizontalAlignment = HorizontalAlignment.Right, Margin = new Thickness(0, 6, 0, 0) };
            var prev = new Button { Content = "上一页", FontSize = 11, IsEnabled = _dailyPage > 0 };
            prev.Click += (_, _) => { _dailyPage--; state.NotifyChanged(); };
            var next = new Button { Content = "下一页", FontSize = 11, IsEnabled = _dailyPage < totalPages - 1 };
            next.Click += (_, _) => { _dailyPage++; state.NotifyChanged(); };
            pager.Children.Add(prev);
            pager.Children.Add(Subtle($"{_dailyPage + 1} / {totalPages}", 11));
            pager.Children.Add(next);
            list.Children.Add(pager);
        }
        return ordered.Count > 0 ? list : Subtle("当前时间范围无记录");
    }

    private static UIElement BuildModelsTable(IReadOnlyList<ModelSummary> models, TokenUnitStyle unit, CurrencyCode cur, IReadOnlyDictionary<CurrencyCode, double> fx, Action<string> openPricingDraft)
    {
        var list = new StackPanel { Spacing = 2, Padding = new Thickness(4) };
        if (models.Count > 0)
        {
            var header = new Grid { ColumnSpacing = 8, Padding = new Thickness(6, 4, 6, 6) };
            header.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(2.0, GridUnitType.Star) });
            header.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1.0, GridUnitType.Star) });
            header.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1.0, GridUnitType.Star) });
            header.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1.2, GridUnitType.Star) });
            header.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(0.7, GridUnitType.Star) });
            header.Children.Add(Subtle("模型", 11));
            AddHeaderCell(header, 1, "总计");
            AddHeaderCell(header, 2, "缓存命中");
            AddHeaderCell(header, 3, "API 估算");
            AddHeaderCell(header, 4, "调用");
            list.Children.Add(header);
            list.Children.Add(new Border { Height = 1, Background = new SolidColorBrush(Color.FromArgb(30, 128, 128, 128)) });
        }
        foreach (var m in models.Take(10))
        {
            var row = new Grid { ColumnSpacing = 8, Padding = new Thickness(6, 6, 6, 6), CornerRadius = new CornerRadius(5), Background = new SolidColorBrush(Colors.Transparent) };
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(2.0, GridUnitType.Star) });
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1.0, GridUnitType.Star) });
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1.0, GridUnitType.Star) });
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1.2, GridUnitType.Star) });
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(0.7, GridUnitType.Star) });

            var nameStack = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6 };
            nameStack.Children.Add(ProviderIconFactory.Create(m.Provider, 14, true));
            nameStack.Children.Add(new TextBlock { Text = m.ModelId, FontSize = 12, TextTrimming = TextTrimming.CharacterEllipsis });
            row.Children.Add(nameStack);
            AddCell(row, 1, PulseDateHelpers.FormatCompactTokens(m.TotalTokens, unit), true);
            AddCell(row, 2, $"{(m.CacheHitRate * 100):F1}%");
            if (m.IsPriced)
                AddCell(row, 3, PulseDateHelpers.FormatCurrency(m.EstimatedUsd, cur, fx));
            else
            {
                var btn = new HyperlinkButton { Content = "未定价 · 设置", FontSize = 11, Padding = new Thickness(0) };
                var mid = m.ModelId;
                btn.Click += (_, _) => openPricingDraft(mid);
                Grid.SetColumn(btn, 3);
                row.Children.Add(btn);
            }
            AddCell(row, 4, $"{m.EventCount} 次");
            AttachHoverRow(row);
            list.Children.Add(row);
        }
        return models.Count > 0 ? list : Subtle("当前时间范围无模型数据");
    }

    private static UIElement BuildProjectsTable(IReadOnlyList<ProjectSummary> projects, TokenUnitStyle unit, CurrencyCode cur, IReadOnlyDictionary<CurrencyCode, double> fx, PulseAppState state, Action<string, ProviderId?> nav)
    {
        var sorted = (_projectSortIndex switch
        {
            1 => projects.OrderBy(p => p.IsUnclassified ? 1 : 0).ThenByDescending(p => p.EstimatedUsd),
            2 => projects.OrderBy(p => p.IsUnclassified ? 1 : 0).ThenByDescending(p => p.SessionCount),
            3 => projects.OrderBy(p => p.IsUnclassified ? 1 : 0).ThenByDescending(p => p.ActiveDays),
            4 => projects.OrderBy(p => p.IsUnclassified ? 1 : 0).ThenBy(p => p.DisplayName, StringComparer.OrdinalIgnoreCase),
            _ => projects.OrderBy(p => p.IsUnclassified ? 1 : 0).ThenByDescending(p => p.TotalTokens)
        }).ToList();

        var capped = _projectTopN > 0 ? sorted.Take(_projectTopN).ToList() : sorted;
        var list = new StackPanel { Spacing = 4, Padding = new Thickness(4) };

        // v3.0 sort & Top-N controls
        var ctrlBar = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, Margin = new Thickness(0, 0, 0, 4) };
        var sortBox = new ComboBox
        {
            ItemsSource = new[] { "按用量", "按 API 估价", "按会话数", "按活跃天数", "按名称" },
            SelectedIndex = _projectSortIndex,
            FontSize = 11
        };
        sortBox.SelectionChanged += (_, _) => { _projectSortIndex = sortBox.SelectedIndex; state.NotifyChanged(); };
        var topValues = new[] { 3, 5, 10, 20, 0 };
        var topIdx = Array.IndexOf(topValues, _projectTopN);
        var topBox = new ComboBox
        {
            ItemsSource = new[] { "前 3 名", "前 5 名", "前 10 名", "前 20 名", "全部项目" },
            SelectedIndex = topIdx >= 0 ? topIdx : 2,
            FontSize = 11
        };
        topBox.SelectionChanged += (_, _) => { _projectTopN = topValues[Math.Clamp(topBox.SelectedIndex, 0, topValues.Length - 1)]; state.NotifyChanged(); };
        ctrlBar.Children.Add(sortBox);
        ctrlBar.Children.Add(topBox);
        ctrlBar.Children.Add(Subtle($"共 {projects.Count} 项", 11));
        list.Children.Add(ctrlBar);

        if (capped.Count > 0)
        {
            var header = new Grid { ColumnSpacing = 8, Padding = new Thickness(6, 4, 6, 6) };
            header.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(2.2, GridUnitType.Star) });
            header.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1.0, GridUnitType.Star) });
            header.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1.0, GridUnitType.Star) });
            header.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(0.9, GridUnitType.Star) });
            header.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            header.Children.Add(Subtle("项目", 11));
            AddHeaderCell(header, 1, "总计");
            AddHeaderCell(header, 2, "API 估算");
            AddHeaderCell(header, 3, "活跃天");
            AddHeaderCell(header, 4, "会话");
            list.Children.Add(header);
            list.Children.Add(new Border { Height = 1, Background = new SolidColorBrush(Color.FromArgb(30, 128, 128, 128)) });
        }

        foreach (var p in capped)
        {
            var row = new Grid { ColumnSpacing = 8, Padding = new Thickness(6, 6, 6, 6), CornerRadius = new CornerRadius(5), Background = new SolidColorBrush(Colors.Transparent) };
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(2.2, GridUnitType.Star) });
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1.0, GridUnitType.Star) });
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1.0, GridUnitType.Star) });
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(0.9, GridUnitType.Star) });
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            row.Children.Add(new TextBlock { Text = p.DisplayName, FontSize = 12, FontWeight = p.IsGrouped ? FontWeights.SemiBold : FontWeights.Normal, VerticalAlignment = VerticalAlignment.Center });
            AddCell(row, 1, PulseDateHelpers.FormatCompactTokens(p.TotalTokens, unit), true);
            AddCell(row, 2, p.CostLabel(cur, fx));
            AddCell(row, 3, $"{p.ActiveDays} 天");
            var pid = p.Id;
            var sessBtn = new HyperlinkButton { Content = $"{p.SessionCount} 会话 →", FontSize = 11, Padding = new Thickness(4, 0, 4, 0) };
            sessBtn.Click += (_, _) => { state.SelectedProjectId = pid; nav("sessions", state.SelectedProviderFilter); };
            Grid.SetColumn(sessBtn, 4);
            row.Children.Add(sessBtn);
            AttachHoverRow(row);
            list.Children.Add(row);
        }
        return projects.Count > 0 ? list : Subtle("当前时间范围无项目数据");
    }

    private static UIElement BuildComparisonTable(AnalyticsReport r, TokenUnitStyle unit, CurrencyCode cur, IReadOnlyDictionary<CurrencyCode, double> fx)
    {
        var list = new StackPanel { Spacing = 6, Padding = new Thickness(4) };
        var topBar = new Grid();
        topBar.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        topBar.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        topBar.Children.Add(Subtle("按工具与按模型公司对比当前时间范围", 11));
        var copyBtn = new Button { Content = "复制 CSV", FontSize = 11, Padding = new Thickness(8, 3, 8, 3) };
        copyBtn.Click += (_, _) =>
        {
            try
            {
                var lines = new List<string> { "维度,名称,Token,占比%,API估算(USD),调用数,模型数" };
                foreach (var p in r.ProviderShares.OrderByDescending(x => x.TotalTokens))
                    lines.Add($"工具,{p.Provider.DisplayName()},{p.TotalTokens},{(p.Share * 100):F2},{p.EstimatedUsd:F4},{p.EventCount},{p.ModelCount}");
                foreach (var c in r.CompanyShares.OrderByDescending(x => x.TotalTokens))
                    lines.Add($"公司,{c.Company.DisplayName()},{c.TotalTokens},{(c.Share * 100):F2},{c.EstimatedUsd:F4},{c.EventCount},{c.ModelCount}");
                var dp = new DataPackage();
                dp.SetText(string.Join("\n", lines));
                Clipboard.SetContent(dp);
                copyBtn.Content = "已复制";
            }
            catch { }
        };
        Grid.SetColumn(copyBtn, 1);
        topBar.Children.Add(copyBtn);
        list.Children.Add(topBar);

        if (r.ProviderShares.Count == 0 && r.CompanyShares.Count == 0)
        {
            list.Children.Add(Subtle("当前时间范围暂无对比数据"));
            return list;
        }

        if (r.ProviderShares.Count > 0)
        {
            list.Children.Add(Heading("按工具对比", 12));
            var hdr = new Grid { ColumnSpacing = 8, Padding = new Thickness(6, 3, 6, 4) };
            hdr.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1.6, GridUnitType.Star) });
            for (var i = 0; i < 4; i++) hdr.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            hdr.Children.Add(Subtle("工具", 11));
            AddHeaderCell(hdr, 1, "Token");
            AddHeaderCell(hdr, 2, "占比");
            AddHeaderCell(hdr, 3, "API 估算");
            AddHeaderCell(hdr, 4, "调用 / 模型");
            list.Children.Add(hdr);
            foreach (var p in r.ProviderShares.OrderByDescending(x => x.TotalTokens))
            {
                var row = new Grid { ColumnSpacing = 8, Padding = new Thickness(6, 5, 6, 5), CornerRadius = new CornerRadius(5), Background = new SolidColorBrush(Colors.Transparent) };
                row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1.6, GridUnitType.Star) });
                for (var i = 0; i < 4; i++) row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                var nameRow = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6 };
                nameRow.Children.Add(ProviderIconFactory.Create(p.Provider, 14, true));
                nameRow.Children.Add(new TextBlock { Text = p.Provider.DisplayName(), FontSize = 12 });
                row.Children.Add(nameRow);
                AddCell(row, 1, PulseDateHelpers.FormatCompactTokens(p.TotalTokens, unit), true);
                AddCell(row, 2, $"{(p.Share * 100):F1}%");
                AddCell(row, 3, (p.HasUnpriced ? "≥ " : "") + PulseDateHelpers.FormatCurrency(p.EstimatedUsd, cur, fx));
                AddCell(row, 4, $"{p.EventCount} / {p.ModelCount}");
                AttachHoverRow(row);
                list.Children.Add(row);
            }
        }

        if (r.CompanyShares.Count > 0)
        {
            list.Children.Add(Heading("按模型公司对比", 12));
            var hdr = new Grid { ColumnSpacing = 8, Padding = new Thickness(6, 3, 6, 4) };
            hdr.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1.6, GridUnitType.Star) });
            for (var i = 0; i < 4; i++) hdr.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            hdr.Children.Add(Subtle("公司", 11));
            AddHeaderCell(hdr, 1, "Token");
            AddHeaderCell(hdr, 2, "占比");
            AddHeaderCell(hdr, 3, "缓存命中");
            AddHeaderCell(hdr, 4, "API 估算");
            list.Children.Add(hdr);
            foreach (var c in r.CompanyShares.OrderByDescending(x => x.TotalTokens))
            {
                var row = new Grid { ColumnSpacing = 8, Padding = new Thickness(6, 5, 6, 5), CornerRadius = new CornerRadius(5), Background = new SolidColorBrush(Colors.Transparent) };
                row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1.6, GridUnitType.Star) });
                for (var i = 0; i < 4; i++) row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                var dotRow = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6 };
                dotRow.Children.Add(new Border { Width = 8, Height = 8, CornerRadius = new CornerRadius(4), Background = PulseColors.Brush(PulseColors.ForCompany(c.Company)) });
                dotRow.Children.Add(new TextBlock { Text = c.Company.DisplayName(), FontSize = 12 });
                row.Children.Add(dotRow);
                AddCell(row, 1, PulseDateHelpers.FormatCompactTokens(c.TotalTokens, unit), true);
                AddCell(row, 2, $"{(c.Share * 100):F1}%");
                AddCell(row, 3, $"{(c.CacheHitRate * 100):F1}%");
                AddCell(row, 4, (c.HasUnpriced ? "≥ " : "") + PulseDateHelpers.FormatCurrency(c.EstimatedUsd, cur, fx));
                AttachHoverRow(row);
                list.Children.Add(row);
            }
        }
        return list;
    }

    private static void AddHeaderCell(Grid g, int col, string text)
    {
        var tb = Subtle(text, 11);
        Grid.SetColumn(tb, col);
        g.Children.Add(tb);
    }

    private static void AttachHoverRow(Grid row)
    {
        var hoverBrush = ResolveBrush("SubtleFillColorSecondaryBrush", Color.FromArgb(20, 128, 128, 128));
        var idleBrush = new SolidColorBrush(Colors.Transparent);
        row.PointerEntered += (_, _) => row.Background = hoverBrush;
        row.PointerExited += (_, _) => row.Background = idleBrush;
    }

    private static UIElement BuildZoomableTrendPanel(AnalyticsReport r, PulseAppState state, TokenUnitStyle unit, CurrencyCode cur, Action<string, ProviderId?> navigate)
    {
        var panel = new StackPanel { Spacing = 8 };
        var series = TrendSeries.Build(r, _trendScale);

        var topBar = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6 };
        foreach (var sc in TrendScaleExtensions.All)
        {
            var scCopy = sc;
            var btn = new Button
            {
                Content = sc.DisplayName(),
                FontSize = 11,
                Padding = new Thickness(8, 2, 8, 2),
                Background = _trendScale == sc ? new SolidColorBrush(Color.FromArgb(72, 76, 141, 246)) : null
            };
            btn.Click += (_, _) => { _trendScale = scCopy; _pinnedTrendBinId = null; state.NotifyChanged(); };
            topBar.Children.Add(btn);
        }
        if (series.Peak is { } peakBin)
        {
            var peakBtn = new Button { Content = $"定位峰值 ({_trendScale.FormatLabel(peakBin.Start)})", FontSize = 11, Padding = new Thickness(8, 2, 8, 2) };
            peakBtn.Click += (_, _) => { _pinnedTrendBinId = peakBin.Id; state.NotifyChanged(); };
            topBar.Children.Add(peakBtn);
        }
        panel.Children.Add(topBar);

        panel.Children.Add(Subtle($"总计 {PulseDateHelpers.FormatCompactTokens(series.Total, unit)} · 活跃 {series.ActiveCount} 时段 · 均值 {PulseDateHelpers.FormatCompactTokens(series.AverageActiveTokens, unit)} / 活跃时段{(series.Peak is not null ? $" · 峰值 {PulseDateHelpers.FormatCompactTokens(series.Peak.Sample.Tokens, unit)}" : "")}", 11));

        var bars = series.Bins.TakeLast(64).Select(b => (
            b.Id,
            _trendScale.FormatLabel(b.Start),
            (double)b.Sample.Tokens,
            _pinnedTrendBinId == b.Id ? PulseColors.WarmAmber : (series.Peak?.Id == b.Id ? PulseColors.OceanTeal : PulseColors.Sapphire),
            $"{_trendScale.FormatLabel(b.Start)}\n{PulseDateHelpers.FormatCompactTokens(b.Sample.Tokens, unit)} · {b.Sample.Sessions.Count} 会话 · {b.Sample.Count} 次")).ToList();
        panel.Children.Add(new PulseBarChartControl(bars, id => { _pinnedTrendBinId = id; state.NotifyChanged(); }) { Height = 180 });

        var pinned = series.Bins.FirstOrDefault(b => b.Id == _pinnedTrendBinId);
        if (pinned is not null)
        {
            var det = new StackPanel { Spacing = 4 };
            var est = pinned.Sample.PricedCount == 0 ? "未定价"
                : (pinned.Sample.PricedCount < pinned.Sample.Count ? "≥ " : "") + PulseDateHelpers.FormatCurrency(pinned.Sample.Estimate, cur, state.ExchangeRates);
            det.Children.Add(Heading($"已固定时段：{_trendScale.FormatLabel(pinned.Start)} · {PulseDateHelpers.FormatCompactTokens(pinned.Sample.Tokens, unit)} · {est} · {pinned.Sample.Sessions.Count} 会话", 11));
            var topM = pinned.Sample.Models.OrderByDescending(kv => kv.Value).Take(3)
                .Select(kv => $"{kv.Key} ({PulseDateHelpers.FormatCompactTokens(kv.Value, unit)})");
            det.Children.Add(Subtle("模型：" + string.Join(" · ", topM), 10));
            var drill = new HyperlinkButton { Content = "下钻此时间段 →", FontSize = 11, Padding = new Thickness(0) };
            var ps = pinned.Start; var pe = pinned.End;
            drill.Click += (_, _) =>
            {
                _ = state.SelectTemporaryIntervalAsync(ps, pe, exclusiveEnd: true);
                navigate("sessions", state.SelectedProviderFilter);
            };
            det.Children.Add(drill);
            panel.Children.Add(Card(det, state, 10));
        }
        return panel;
    }

    private static UIElement BuildHeatmapDayInspector(AnalyticsReport r, PulseAppState state, string dayKey, TokenUnitStyle unit, CurrencyCode cur, Action<string, ProviderId?> navigate)
    {
        var daySamples = r.ResolvedTrendSamples
            .Where(kv => TimeZoneInfo.ConvertTime(kv.Key, TimeZoneInfo.Local).ToString("yyyy-MM-dd", CultureInfo.InvariantCulture) == dayKey)
            .ToList();
        var total = daySamples.Sum(kv => kv.Value.Tokens);
        var sessions = new HashSet<string>(StringComparer.Ordinal);
        var models = new Dictionary<string, long>(StringComparer.Ordinal);
        foreach (var (_, s) in daySamples)
        {
            sessions.UnionWith(s.Sessions);
            foreach (var (m, t) in s.Models) models[m] = models.GetValueOrDefault(m) + t;
        }
        var box = new StackPanel { Spacing = 4 };
        box.Children.Add(Heading($"日期详情 · {dayKey}", 12));
        if (total > 0)
        {
            box.Children.Add(Subtle($"{PulseDateHelpers.FormatCompactTokens(total, unit)} · {sessions.Count} 会话 · {string.Join(" / ", models.OrderByDescending(kv => kv.Value).Take(3).Select(kv => $"{kv.Key} {(kv.Value * 100.0 / total):F0}%"))}", 11));
        }
        else
        {
            box.Children.Add(Subtle("该日在当前筛选范围内暂无记录（可切换「完整周历」或扩大日期范围）", 11));
        }
        var openBtn = new HyperlinkButton { Content = "查看当日会话 →", FontSize = 11, Padding = new Thickness(0) };
        openBtn.Click += (_, _) =>
        {
            if (DateTime.TryParseExact(dayKey, "yyyy-MM-dd", CultureInfo.InvariantCulture, DateTimeStyles.None, out var d))
            {
                _ = state.SelectTemporaryIntervalAsync(new DateTimeOffset(d), new DateTimeOffset(d), exclusiveEnd: false);
                navigate("sessions", state.SelectedProviderFilter);
            }
        };
        box.Children.Add(openBtn);
        return Card(box, state, 10);
    }

    // =========================================================================
    // 2. 实时配额 (Quotas)
    // =========================================================================
    private static UIElement BuildQuotasPage(PulseAppState state, Action<string, ProviderId?> navigate, Action openSettings)
    {
        var now = DateTimeOffset.Now;
        var showRem = state.Preferences.ShowRemainingMode;
        var cur = state.Preferences.CurrencyEnum;
        var unit = state.Preferences.TokenUnitEnum;
        var root = new StackPanel { Spacing = 14, Padding = new Thickness(20, 8, 20, 24) };

        // Upstream service status bar
        var statusRow = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 14 };
        statusRow.Children.Add(Heading("上游服务状态", 12));
        foreach (var s in state.ServiceStatuses)
        {
            var color = s.Status switch
            {
                "operational" => PulseColors.Emerald,
                "degraded" => PulseColors.WarmAmber,
                "outage" => PulseColors.CoralRose,
                "maintenance" => PulseColors.Sapphire,
                _ => PulseColors.CoolSlate
            };
            var pill = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 5 };
            pill.Children.Add(new Border { Width = 7, Height = 7, CornerRadius = new CornerRadius(4), Background = PulseColors.Brush(color) });
            pill.Children.Add(new TextBlock { Text = $"{s.Name} · {s.Detail}", FontSize = 11 });
            statusRow.Children.Add(pill);
        }
        if (state.ServiceStatuses.Count == 0) statusRow.Children.Add(Subtle("正在检测服务状态…"));
        root.Children.Add(Card(statusRow, 12));

        // Subscription quota providers (Codex, Antigravity [Gemini -> Claude/GPT], Claude, etc.)
        foreach (var pid in state.TrackedQuotaProviders)
        {
            var st = state.QuotaStates[pid];
            var stack = new StackPanel { Spacing = 10 };
            var head = new Grid();
            head.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            head.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            head.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            head.Children.Add(ProviderIconFactory.Create(pid, 20, true));
            var tStack = new StackPanel { Margin = new Thickness(8, 0, 0, 0) };
            tStack.Children.Add(Heading($"{pid.DisplayName()}  ({st.Health.Status.Label()})", 14));
            tStack.Children.Add(Subtle($"来源：{st.Health.SourceLabel} · 更新于 {PulseDateHelpers.RelativeTimeLabel(st.Health.LastSuccessAt, now)}", 11));
            Grid.SetColumn(tStack, 1);
            head.Children.Add(tStack);
            var refBtn = new Button { Content = "刷新", FontSize = 11 };
            var pCopy = pid;
            refBtn.Click += (_, _) => _ = state.RefreshProviderAsync(pCopy, true);
            Grid.SetColumn(refBtn, 2);
            head.Children.Add(refBtn);
            stack.Children.Add(head);

            if (pid == ProviderId.Codex && state.CodexAccounts.Accounts.Count > 0)
            {
                // v2.7.0 Codex multi-account section: independent quotas, pin/auto-follow, local notes & read-only reset cards
                var acctBar = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
                acctBar.Children.Add(Subtle($"已识别 {state.CodexAccounts.Accounts.Count} 个 Codex 账号（只读，不切换登录）：", 11));
                var autoBtn = new Button
                {
                    Content = "自动跟随",
                    FontSize = 11,
                    Padding = new Thickness(8, 2, 8, 2),
                    Background = string.IsNullOrEmpty(state.Preferences.CodexPinnedAccountId) ? new SolidColorBrush(Color.FromArgb(64, 76, 141, 246)) : null
                };
                autoBtn.Click += (_, _) => state.SelectCodexAccountPin(null);
                acctBar.Children.Add(autoBtn);
                stack.Children.Add(acctBar);

                foreach (var acct in state.CodexAccounts.Accounts)
                {
                    var acctState = state.CodexAccountStates.TryGetValue(acct.Id, out var aSt) ? aSt : st;
                    var isPinned = string.Equals(state.Preferences.CodexPinnedAccountId, acct.Id, StringComparison.OrdinalIgnoreCase);
                    var acctBox = new StackPanel { Spacing = 8 };
                    var aHead = new Grid { ColumnSpacing = 8 };
                    aHead.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                    aHead.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                    aHead.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                    var nameStack = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6, VerticalAlignment = VerticalAlignment.Center };
                    nameStack.Children.Add(new Border { Width = 8, Height = 8, CornerRadius = new CornerRadius(4), Background = PulseColors.Brush(PulseColors.Sapphire) });
                    nameStack.Children.Add(Heading($"{acct.DisplayName(state.Preferences.CodexAccountNotes)} ({acct.ShortId})", 13));
                    nameStack.Children.Add(Subtle($"· {acctState.Health.SourceLabel} · {PulseDateHelpers.RelativeTimeLabel(acctState.Health.LastSuccessAt, now)}", 10));
                    aHead.Children.Add(nameStack);

                    var noteBox = new TextBox { PlaceholderText = "本机备注", Text = state.Preferences.CodexAccountNotes.GetValueOrDefault(acct.Id, ""), Width = 140, FontSize = 11 };
                    var acctIdCopy = acct.Id;
                    noteBox.LostFocus += (_, _) =>
                    {
                        var cleaned = Pulse.Core.Providers.CodexAccount.CleanNote(noteBox.Text);
                        if (string.IsNullOrEmpty(cleaned)) state.Preferences.CodexAccountNotes.Remove(acctIdCopy);
                        else state.Preferences.CodexAccountNotes[acctIdCopy] = cleaned;
                        state.SavePreferences();
                    };
                    Grid.SetColumn(noteBox, 1);
                    aHead.Children.Add(noteBox);

                    var pinBtn = new Button { Content = isPinned ? "已固定" : "设为固定", FontSize = 11, Padding = new Thickness(8, 2, 8, 2) };
                    pinBtn.Click += (_, _) => state.SelectCodexAccountPin(isPinned ? null : acctIdCopy);
                    Grid.SetColumn(pinBtn, 2);
                    aHead.Children.Add(pinBtn);
                    acctBox.Children.Add(aHead);

                    RenderQuotaWindowsAndResets(acctBox, pid, acctState, state, showRem, now);
                    stack.Children.Add(Card(acctBox, state, 12));
                }
            }
            else if (st.DisplayWindows.Count > 0)
            {
                RenderQuotaWindowsAndResets(stack, pid, st, state, showRem, now);
            }
            else
            {
                stack.Children.Add(Subtle(st.Health.ErrorMessage ?? "未接入实时额度；本地日志无法推导订阅额度。"));
                var cfgBtn = new HyperlinkButton { Content = "前往数据源设置 →", Padding = new Thickness(0) };
                cfgBtn.Click += (_, _) => openSettings();
                stack.Children.Add(cfgBtn);
            }
            root.Children.Add(Card(stack));
        }

        // Dedicated DeepSeek metered usage-only card (NEVER shows quotas)
        if (state.Preferences.TrackedProviders.Contains("deepseek"))
        {
            state.TodaySummary.ByProvider.TryGetValue(ProviderId.DeepSeek, out var dsToday);
            state.Recent30dByProvider.TryGetValue(ProviderId.DeepSeek, out var ds30);
            var dsStack = new StackPanel { Spacing = 8 };
            dsStack.Children.Add(Heading("DeepSeek · 按量计费（仅用量与费用，无额度）", 14));
            var g = new Grid { ColumnSpacing = 12 };
            for (var i = 0; i < 3; i++) g.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            AddStatCell(g, 0, "今日 Token", PulseDateHelpers.FormatCompactTokens(dsToday?.TotalTokens ?? 0, unit));
            var dsCost = dsToday is not { TotalTokens: > 0 } ? "—"
                : (dsToday.EstimatedUsd <= 0 && dsToday.UnpricedEvents > 0 ? "未定价"
                    : (dsToday.UnpricedEvents > 0 ? "≥ " : "") + PulseDateHelpers.FormatCurrency(dsToday.EstimatedUsd, cur, state.ExchangeRates));
            AddStatCell(g, 1, "今日 API", dsCost, PulseColors.Emerald);
            AddStatCell(g, 2, "近 30 天", $"{PulseDateHelpers.FormatCompactTokens(ds30.Tokens, unit)} · {ds30.Sessions} 会话");
            dsStack.Children.Add(g);
            var link = new HyperlinkButton { Content = "查看 DeepSeek 用量明细 →", Padding = new Thickness(0) };
            link.Click += (_, _) => navigate("overview", ProviderId.DeepSeek);
            dsStack.Children.Add(link);
            root.Children.Add(Card(dsStack));
        }

        return new ScrollViewer { Content = root };
    }

    private static void RenderQuotaWindowsAndResets(StackPanel stack, ProviderId pid, ProviderQuotaState st, PulseAppState state, bool showRem, DateTimeOffset now)
    {
        var isStale = st.Health.Status is ProviderHealthStatus.Stale or ProviderHealthStatus.Disconnected or ProviderHealthStatus.PermissionDenied;
        if (st.DisplayWindows.Count == 0)
        {
            stack.Children.Add(Subtle(st.Health.ErrorMessage ?? "暂无可用额度窗口"));
            return;
        }

        foreach (var group in st.DisplayWindows.GroupBy(w => w.PoolId))
        {
            var wins = group.ToList();
            for (var offset = 0; offset < wins.Count; offset += 2)
            {
                var row = new Grid { ColumnSpacing = 14 };
                var cols = Math.Min(2, wins.Count - offset);
                for (var i = 0; i < cols; i++)
                {
                    row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                    var w = wins[offset + i];
                    var box = new StackPanel { Spacing = 6 };
                    box.Children.Add(Heading($"{w.PoolName} · {w.WindowLabel}", 12));

                    if (pid == ProviderId.CustomCredits && w.BillingCurrency == "Credit")
                    {
                        var usedStr = w.BillingUsed.HasValue ? $"{w.BillingUsed.Value:F2}" : "缺日数据";
                        var limStr = w.BillingLimit.HasValue ? $" / {w.BillingLimit.Value:F2} Credit" : " Credit";
                        box.Children.Add(new TextBlock { Text = $"{usedStr}{limStr}", FontSize = 20, FontWeight = FontWeights.Bold });
                        if (w.EffectiveUsedPercent is { } pct)
                            box.Children.Add(new QuotaProgressTrack((showRem ? 100 - pct : pct) / 100.0, pct / 100.0, null, 8, showRem, pct >= 90, isStale));
                        box.Children.Add(Subtle(w.ResetsAt.HasValue ? $"重置于 {w.ResetsAt.Value.ToLocalTime():MM-dd HH:mm}" : "无固定重置时间", 11));
                    }
                    else
                    {
                        var used = w.EffectiveUsedPercent ?? 0;
                        var rem = w.EffectiveRemainingPercent ?? 0;
                        var val = showRem ? rem : used;
                        var atRisk = !isStale && w.IsAtRisk(now);
                        var cd = PulseDateHelpers.CompactCountdown(w.ResetsAt, now);
                        box.Children.Add(new TextBlock { Text = $"{(showRem ? "余" : "用")} {val:F0}%", FontSize = 24, FontWeight = FontWeights.Bold, Foreground = PulseColors.Brush(PulseColors.QuotaStatus(used, atRisk, isStale)) });
                        box.Children.Add(new QuotaProgressTrack(val / 100.0, used / 100.0, w.ExpectedUsedFraction(now), 8, showRem, atRisk, isStale));

                        // v3.0: Reset countdown ALWAYS shown first
                        var resetInfo = cd is not null ? $"{cd} 后 · {w.ResetsAt!.Value.ToLocalTime():MM-dd HH:mm} 重置" : (w.ResetsAt.HasValue ? "已到重置时间，待确认" : "暂无重置时间");
                        box.Children.Add(Subtle(resetInfo, 11));

                        // Real 60m sample pace forecast (separate line, never replaces reset time)
                        if (!isStale && state.QuotaPaces.TryGetValue(w.Id, out var pace) && pace.IsFresh(now))
                        {
                            var ex = pace.Exhaustion(now);
                            var spanMin = Math.Max(1, (int)Math.Round(pace.SpanSeconds / 60.0));
                            var paceText = ex.HasValue
                                ? $"⏳ 预计 {PulseDateHelpers.CompactCountdown(ex, now)} 用完 · 约 {pace.PointsPerHour:F1}%/h（{pace.Samples} 次 / {spanMin} 分钟）"
                                : $"近期速率约 {pace.PointsPerHour:F1}%/h（{pace.Samples} 次 / {spanMin} 分钟）";
                            box.Children.Add(new TextBlock { Text = paceText, FontSize = 11, Foreground = ex.HasValue ? PulseColors.Brush(PulseColors.WarmAmber) : null, Opacity = ex.HasValue ? 1.0 : 0.72 });
                        }
                        else if (atRisk && w.ProjectedExhaustion() is { } ex)
                        {
                            box.Children.Add(new TextBlock { Text = $"⏳ 预计 {PulseDateHelpers.CompactCountdown(ex, now)} 用完（早于重置）", FontSize = 11, Foreground = PulseColors.Brush(PulseColors.WarmAmber) });
                        }
                    }

                    var tileCard = Card(box, state, 12);
                    Grid.SetColumn(tileCard, i);
                    row.Children.Add(tileCard);
                }
                stack.Children.Add(row);
            }
        }

        // Codex read-only Reset Cards section (unknown remains "未知", NEVER 0!)
        if (pid == ProviderId.Codex)
        {
            var rw = st.ResetCardWindow;
            var rcPanel = new StackPanel { Spacing = 6 };
            if (!state.Preferences.CodexOnlineOptIn)
                rcPanel.Children.Add(Subtle("重置卡（只读）：未开启联网查询（可在「设置 → 数据源」开启）"));
            else if (rw?.ResetsAvailableCount is null)
                rcPanel.Children.Add(Subtle("重置卡（只读）：未知（服务暂未提供卡数）"));
            else
            {
                var ar = rw.ActiveResets(now);
                var expSummary = ar.NextExpiration.HasValue ? $" · 最近到期 {ar.NextExpiration.Value.ToLocalTime():yyyy-MM-dd HH:mm}" : "";
                rcPanel.Children.Add(Heading($"Codex 重置卡（只读）：{ar.RemainingCount} 张可用{expSummary}", 12));
                if (ar.ActiveExpirations.Count > 0)
                {
                    var expPanel = new StackPanel { Spacing = 3 };
                    for (var i = 0; i < ar.ActiveExpirations.Count; i++)
                    {
                        var d = ar.ActiveExpirations[i];
                        var urgent = (d - now).TotalHours <= 24;
                        expPanel.Children.Add(new TextBlock
                        {
                            Text = $"第 {i + 1} 张 · {d.ToLocalTime():yyyy-MM-dd HH:mm} 到期{(urgent ? "（24 小时内到期）" : "")}",
                            FontSize = 11,
                            Foreground = urgent ? PulseColors.Brush(PulseColors.CoralRose) : null
                        });
                    }
                    var unknown = Math.Max(0, ar.RemainingCount - ar.ActiveExpirations.Count);
                    if (unknown > 0) expPanel.Children.Add(Subtle($"{unknown} 张未提供到期时间"));
                    rcPanel.Children.Add(new Expander { Header = "到期明细", Content = expPanel });
                }
            }
            stack.Children.Add(rcPanel);
        }
    }

    // =========================================================================
    // 3. 会话与项目 (Sessions & Projects) — Master-Detail
    // =========================================================================
    private static UIElement BuildSessionsPage(PulseAppState state)
    {
        var query = state.ProjectSearchQuery ?? "";
        var seq = state.ActiveReport.Sessions
            .Where(s => s.Matches(state.SelectedModelFilter, state.SelectedCompanyFilter, query));
        var sessions = (_sessionSortIndex switch
        {
            1 => seq.OrderByDescending(s => s.TotalTokens),
            2 => seq.OrderByDescending(s => s.EstimatedUsd),
            _ => seq.OrderByDescending(s => s.LastActive)
        }).ToList();

        var unit = state.Preferences.TokenUnitEnum;
        var cur = state.Preferences.CurrencyEnum;

        var outer = new Grid { RowSpacing = 10, Padding = new Thickness(20, 8, 20, 16) };
        outer.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        outer.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });

        // v3.0 filter toolbar: Search + Project + Model + Sort + Clear All
        var filterBar = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
        var searchBox = new TextBox { PlaceholderText = "搜索项目、路径、模型或会话 ID…", Width = 230, Text = state.ProjectSearchQuery };
        var applySearchBtn = new Button { Content = "搜索", FontSize = 12 };
        applySearchBtn.Click += (_, _) => { state.ProjectSearchQuery = (searchBox.Text ?? "").Trim(); state.NotifyChanged(); };
        searchBox.KeyDown += (_, e) => { if (e.Key == global::Windows.System.VirtualKey.Enter) { state.ProjectSearchQuery = (searchBox.Text ?? "").Trim(); state.NotifyChanged(); } };

        var projOpts = state.ActiveReport.ResolvedProjectOptions;
        var projLabels = new List<string> { "全部项目" };
        projLabels.AddRange(projOpts.Select(p => p.DisplayName));
        var projIdx = string.IsNullOrEmpty(state.SelectedProjectId) ? 0 : projOpts.ToList().FindIndex(p => p.Id == state.SelectedProjectId) + 1;
        if (projIdx < 0) projIdx = 0;
        var projBox = new ComboBox { ItemsSource = projLabels, SelectedIndex = projIdx, FontSize = 12, MaxWidth = 170 };
        projBox.SelectionChanged += (_, _) =>
        {
            var nextProj = projBox.SelectedIndex <= 0 ? null : projOpts[projBox.SelectedIndex - 1].Id;
            if (nextProj != state.SelectedProjectId) { state.SelectedProjectId = nextProj; _ = state.ReloadReportsAsync(); }
        };

        var modelOpts = state.ActiveReport.Models.Select(m => m.ModelId).Distinct(StringComparer.OrdinalIgnoreCase).Take(40).ToList();
        var modelLabels = new List<string> { "全部模型" };
        modelLabels.AddRange(modelOpts);
        var modelIdx = string.IsNullOrEmpty(state.SelectedModelFilter) ? 0 : modelOpts.FindIndex(m => string.Equals(m, state.SelectedModelFilter, StringComparison.OrdinalIgnoreCase)) + 1;
        if (modelIdx < 0) modelIdx = 0;
        var modelBox = new ComboBox { ItemsSource = modelLabels, SelectedIndex = modelIdx, FontSize = 12, MaxWidth = 170 };
        modelBox.SelectionChanged += (_, _) =>
        {
            var nextModel = modelBox.SelectedIndex <= 0 ? null : modelOpts[modelBox.SelectedIndex - 1];
            if (nextModel != state.SelectedModelFilter) { state.SelectedModelFilter = nextModel; state.NotifyChanged(); }
        };

        var sortBox = new ComboBox { ItemsSource = new[] { "最近活跃", "按 Token 排序", "按费用排序" }, SelectedIndex = _sessionSortIndex, FontSize = 12 };
        sortBox.SelectionChanged += (_, _) => { _sessionSortIndex = sortBox.SelectedIndex; state.NotifyChanged(); };

        var clearBtn = new Button { Content = "清除全部", FontSize = 12 };
        clearBtn.Click += (_, _) => { _ = state.ClearAllFiltersAsync(); };

        filterBar.Children.Add(searchBox);
        filterBar.Children.Add(applySearchBtn);
        filterBar.Children.Add(projBox);
        filterBar.Children.Add(modelBox);
        filterBar.Children.Add(sortBox);
        filterBar.Children.Add(clearBtn);
        outer.Children.Add(filterBar);

        var showInspector = state.Preferences.ShowInspector;
        var split = new Grid { ColumnSpacing = showInspector ? 14 : 0 };
        split.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        if (showInspector)
            split.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(360) });

        var inspector = new ContentPresenter();
        var list = new ListView
        {
            ItemsSource = sessions.Select(s => $"{s.Provider.DisplayName()} · {s.ProjectDisplayName}\n{PulseDateHelpers.FormatCompactTokens(s.TotalTokens, unit)} · {s.PrimaryModel} · {s.LastActive.ToLocalTime():MM-dd HH:mm}").ToList()
        };
        var ctxMenu = new MenuFlyout();
        var miCopyId = new MenuFlyoutItem { Text = "复制会话 ID" };
        miCopyId.Click += (_, _) =>
        {
            if (list.SelectedIndex >= 0 && list.SelectedIndex < sessions.Count)
            {
                try { var dp = new DataPackage(); dp.SetText(sessions[list.SelectedIndex].SessionId); Clipboard.SetContent(dp); } catch { }
            }
        };
        var miCopyPath = new MenuFlyoutItem { Text = "复制项目路径" };
        miCopyPath.Click += (_, _) =>
        {
            if (list.SelectedIndex >= 0 && list.SelectedIndex < sessions.Count && !string.IsNullOrWhiteSpace(sessions[list.SelectedIndex].ProjectPath))
            {
                try { var dp = new DataPackage(); dp.SetText(sessions[list.SelectedIndex].ProjectPath!); Clipboard.SetContent(dp); } catch { }
            }
        };
        var miOpenDir = new MenuFlyoutItem { Text = "在资源管理器中打开" };
        miOpenDir.Click += (_, _) =>
        {
            if (list.SelectedIndex >= 0 && list.SelectedIndex < sessions.Count)
            {
                var path = sessions[list.SelectedIndex].ProjectPath;
                if (!string.IsNullOrWhiteSpace(path) && Directory.Exists(path))
                {
                    try { global::System.Diagnostics.Process.Start(new global::System.Diagnostics.ProcessStartInfo("explorer.exe", $"\"{path}\"") { UseShellExecute = true }); } catch { }
                }
            }
        };
        ctxMenu.Items.Add(miCopyId);
        ctxMenu.Items.Add(miCopyPath);
        ctxMenu.Items.Add(miOpenDir);
        list.ContextFlyout = ctxMenu;

        list.SelectionChanged += (_, _) =>
        {
            if (list.SelectedIndex >= 0 && list.SelectedIndex < sessions.Count)
            {
                _selectedSessionId = sessions[list.SelectedIndex].SessionId;
                if (showInspector)
                    inspector.Content = BuildSessionInspector(sessions[list.SelectedIndex], unit, cur, state.ExchangeRates);
            }
        };
        if (sessions.Count > 0)
        {
            var selIdx = !string.IsNullOrEmpty(_selectedSessionId) ? sessions.FindIndex(s => s.SessionId == _selectedSessionId) : 0;
            if (selIdx < 0) selIdx = 0;
            list.SelectedIndex = selIdx;
            if (showInspector)
                inspector.Content = BuildSessionInspector(sessions[selIdx], unit, cur, state.ExchangeRates);
        }
        else if (showInspector)
        {
            inspector.Content = Subtle("当前筛选范围内没有会话记录。");
        }

        // Do NOT wrap ListView in ScrollViewer (breaks virtualization & height measurement)
        var leftCard = Card(list, state, 8);
        split.Children.Add(leftCard);
        if (showInspector)
        {
            var rightCard = Card(new ScrollViewer { Content = inspector }, state, 16);
            Grid.SetColumn(rightCard, 1);
            split.Children.Add(rightCard);
        }
        Grid.SetRow(split, 1);
        outer.Children.Add(split);
        return outer;
    }

    private static UIElement BuildSessionInspector(SessionSummary s, TokenUnitStyle unit, CurrencyCode cur, IReadOnlyDictionary<CurrencyCode, double> fx)
    {
        var st = new StackPanel { Spacing = 10 };
        var head = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
        head.Children.Add(ProviderIconFactory.Create(s.Provider, 20, true));
        head.Children.Add(Heading(s.ProjectDisplayName, 14));
        st.Children.Add(head);
        st.Children.Add(Subtle(s.ProjectPath ?? "未关联目录", 11));

        var g = new Grid { ColumnSpacing = 10, RowSpacing = 10 };
        g.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        g.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        g.RowDefinitions.Add(new RowDefinition()); g.RowDefinitions.Add(new RowDefinition()); g.RowDefinitions.Add(new RowDefinition());
        AddStatGridCell(g, 0, 0, "总 Token", PulseDateHelpers.FormatCompactTokens(s.TotalTokens, unit));
        AddStatGridCell(g, 0, 1, "API 估算", PulseDateHelpers.FormatCurrency(s.EstimatedUsd, cur, fx));
        AddStatGridCell(g, 1, 0, "缓存命中率", $"{(s.CacheHitRate * 100):F1}%");
        AddStatGridCell(g, 1, 1, "缓存节省", PulseDateHelpers.FormatCurrency(s.CacheSavingsUsd, cur, fx));
        AddStatGridCell(g, 2, 0, "调用 / 轮次", $"{s.EventCount} / {s.TurnCount}");
        AddStatGridCell(g, 2, 1, "压缩次数", $"{s.CompactionCount}");
        st.Children.Add(g);

        st.Children.Add(Heading($"使用模型（{s.ModelsUsed.Count}）", 12));
        foreach (var m in s.ModelsUsed)
            st.Children.Add(Subtle($"{m.ModelId} · {PulseDateHelpers.FormatCompactTokens(m.Tokens, unit)} ({(m.Share * 100):F1}%)", 11));

        if (s.AvgTtftMs.HasValue || s.AvgTokensPerSec.HasValue)
            st.Children.Add(Subtle($"TTFT: {(s.AvgTtftMs.HasValue ? $"{s.AvgTtftMs:F0} ms" : "—")} · 吞吐: {(s.AvgTokensPerSec.HasValue ? $"{s.AvgTokensPerSec:F1} tok/s" : "—")}"));

        var actionBtns = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
        var copyBtn = new Button { Content = "复制会话 ID", FontSize = 11 };
        copyBtn.Click += (_, _) =>
        {
            try { var dp = new DataPackage(); dp.SetText(s.SessionId); Clipboard.SetContent(dp); } catch { }
        };
        actionBtns.Children.Add(copyBtn);
        if (!string.IsNullOrWhiteSpace(s.ProjectPath) && Directory.Exists(s.ProjectPath))
        {
            var openDirBtn = new Button { Content = "在资源管理器中显示", FontSize = 11 };
            openDirBtn.Click += (_, _) =>
            {
                try { global::System.Diagnostics.Process.Start(new global::System.Diagnostics.ProcessStartInfo("explorer.exe", $"\"{s.ProjectPath}\"") { UseShellExecute = true }); } catch { }
            };
            actionBtns.Children.Add(openDirBtn);
        }
        st.Children.Add(actionBtns);
        return st;
    }

    // =========================================================================
    // 4. 时段与热力图 (Activity & Heatmap)
    // =========================================================================
    private static UIElement BuildActivityPage(PulseAppState state, Action<string, ProviderId?> nav)
    {
        var r = state.ActiveReport;
        var unit = state.Preferences.TokenUnitEnum;
        var root = new StackPanel { Spacing = 14, Padding = new Thickness(20, 8, 20, 24) };

        // 53-week Monday-start heatmap with global vs full-calendar toggle & day inspector
        var hmStack = new StackPanel { Spacing = 8 };
        var hmHdr = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 10 };
        hmHdr.Children.Add(Heading($"53 周活跃热力图（活跃 {r.ActiveDays} 天 · 当前连续 {r.CurrentStreak} 天 · 最长 {r.LongestStreak} 天）", 14));
        var scopeFollow = new Button { Content = "跟随全局范围", FontSize = 11, Padding = new Thickness(8, 2, 8, 2), Background = !state.FullCalendarHeatmapMode ? new SolidColorBrush(Color.FromArgb(64, 76, 141, 246)) : null };
        var scopeFull = new Button { Content = "完整周历", FontSize = 11, Padding = new Thickness(8, 2, 8, 2), Background = state.FullCalendarHeatmapMode ? new SolidColorBrush(Color.FromArgb(64, 76, 141, 246)) : null };
        scopeFollow.Click += (_, _) => { state.FullCalendarHeatmapMode = false; state.NotifyChanged(); };
        scopeFull.Click += (_, _) => { state.FullCalendarHeatmapMode = true; state.NotifyChanged(); };
        hmHdr.Children.Add(scopeFollow);
        hmHdr.Children.Add(scopeFull);
        hmStack.Children.Add(hmHdr);

        var hmCells53 = state.FullCalendarHeatmapMode ? state.HeatmapCells : (r.ResolvedFilteredDays.Count > 0 ? r.ResolvedFilteredDays : state.HeatmapCells);
        var (weeks53, labels53) = BuildMondayWeeksWithLabels(hmCells53, 53, unit);
        hmStack.Children.Add(new PulseHeatmapGridControl(weeks53, labels53, isDark: IsDark(state), (col, rowIdx) =>
        {
            var idx = col * 7 + rowIdx;
            if (idx >= 0 && idx < labels53.Count && labels53[idx].Length >= 10
                && DateTime.TryParseExact(labels53[idx][..10], "yyyy-MM-dd", CultureInfo.InvariantCulture, DateTimeStyles.None, out var d))
            {
                _inspectedDayKey = labels53[idx][..10];
                _activityDay = d;
                _ = state.SelectTemporaryIntervalAsync(new DateTimeOffset(d), new DateTimeOffset(d), exclusiveEnd: false);
            }
        }) { Height = 155 });
        if (!string.IsNullOrEmpty(_inspectedDayKey))
            hmStack.Children.Add(BuildHeatmapDayInspector(r, state, _inspectedDayKey, unit, state.Preferences.CurrencyEnum, nav));
        var dayPickerBar = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
        var prevDay = new Button { Content = "‹ 前一天", FontSize = 11, Padding = new Thickness(8, 3, 8, 3) };
        prevDay.Click += (_, _) => { _activityDay = _activityDay.AddDays(-1); _ = state.SelectTemporaryIntervalAsync(new DateTimeOffset(_activityDay), new DateTimeOffset(_activityDay), exclusiveEnd: false); };
        var dayLbl = Subtle($"24h 回溯日期：{_activityDay:yyyy-MM-dd}", 12);
        var nextDay = new Button { Content = "后一天 ›", FontSize = 11, Padding = new Thickness(8, 3, 8, 3), IsEnabled = _activityDay.Date < DateTime.Today };
        nextDay.Click += (_, _) => { _activityDay = _activityDay.AddDays(1); _ = state.SelectTemporaryIntervalAsync(new DateTimeOffset(_activityDay), new DateTimeOffset(_activityDay), exclusiveEnd: false); };
        dayPickerBar.Children.Add(prevDay); dayPickerBar.Children.Add(dayLbl); dayPickerBar.Children.Add(nextDay);
        hmStack.Children.Add(dayPickerBar);
        root.Children.Add(Card(hmStack, state));

        // Circadian 4 periods
        var circGrid = new Grid { ColumnSpacing = 12 };
        for (var i = 0; i < r.CircadianPeriods.Count; i++)
        {
            circGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            var c = r.CircadianPeriods[i];
            var cs = new StackPanel { Spacing = 4 };
            cs.Children.Add(Subtle($"{c.Label} ({c.RangeLabel})", 11));
            cs.Children.Add(new TextBlock { Text = $"{(c.Share * 100):F1}%", FontSize = 20, FontWeight = FontWeights.Bold });
            cs.Children.Add(Subtle(PulseDateHelpers.FormatCompactTokens(c.Tokens, unit), 11));
            var cc = Card(cs, 12);
            Grid.SetColumn(cc, i);
            circGrid.Children.Add(cc);
        }
        root.Children.Add(circGrid);

        // 24-hour distribution + Weekday (Mon-Sun)
        var chartsRow = new Grid { ColumnSpacing = 14 };
        chartsRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1.4, GridUnitType.Star) });
        chartsRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });

        var hBars = r.Hourly24.Select((tok, h) => ($"{h}", $"{h:D2}", (double)tok, PulseColors.OceanTeal, $"{h:D2}:00 · {PulseDateHelpers.FormatCompactTokens(tok, unit)}")).ToList();
        var hCard = new StackPanel { Spacing = 8 };
        hCard.Children.Add(Heading("24 小时活跃分布", 13));
        hCard.Children.Add(new PulseBarChartControl(hBars) { Height = 160 });
        chartsRow.Children.Add(Card(hCard));

        string[] wdNames = ["周一", "周二", "周三", "周四", "周五", "周六", "周日"];
        var wBars = r.Weekday7.Select((tok, i) => (wdNames[i], wdNames[i], (double)tok, i >= 5 ? PulseColors.WarmAmber : PulseColors.OceanTeal, $"{wdNames[i]} · {PulseDateHelpers.FormatCompactTokens(tok, unit)}")).ToList();
        var wCard = new StackPanel { Spacing = 8 };
        wCard.Children.Add(Heading("星期分布（周一至周日）", 13));
        wCard.Children.Add(new PulseBarChartControl(wBars) { Height = 160 });
        var wc = Card(wCard);
        Grid.SetColumn(wc, 1);
        chartsRow.Children.Add(wc);
        root.Children.Add(chartsRow);

        return new ScrollViewer { Content = root };
    }

    // =========================================================================
    // 5. 成本与订阅 (Costs & Subscriptions)
    // =========================================================================
    private static UIElement BuildCostsPage(PulseAppState state, Action openSettings)
    {
        var r = state.ActiveReport;
        var cur = state.Preferences.CurrencyEnum;
        var root = new StackPanel { Spacing = 14, Padding = new Thickness(20, 8, 20, 24) };

        var kpi = new Grid { ColumnSpacing = 12 };
        for (var i = 0; i < 4; i++) kpi.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        AddStatCard(kpi, 0, "API 估算", r.Cost.FormatEstimateLabel(cur, state.ExchangeRates), PulseColors.Emerald);
        AddStatCard(kpi, 1, "缓存已节省", PulseDateHelpers.FormatCurrency(r.Cost.CacheSavingsUsd, cur, state.ExchangeRates), PulseColors.OceanTeal);
        AddStatCard(kpi, 2, "固定订阅月费", PulseDateHelpers.FormatCurrency(r.Cost.FixedSubscriptionMonthlyUsd, cur, state.ExchangeRates), PulseColors.Sapphire);
        AddStatCard(kpi, 3, "API 账单（实付）", r.Cost.ActualApiBillUsd > 0 ? PulseDateHelpers.FormatCurrency(r.Cost.ActualApiBillUsd, cur, state.ExchangeRates) : "—");
        root.Children.Add(kpi);

        // Subscription ROI cards
        if (r.SubscriptionRois.Count > 0)
        {
            var roiStack = new StackPanel { Spacing = 8 };
            roiStack.Children.Add(Heading("当前账期订阅 ROI（独立于顶部日期范围）", 14));
            foreach (var roi in r.SubscriptionRois)
            {
                var line = new StackPanel { Spacing = 4 };
                line.Children.Add(Heading($"{roi.Provider.DisplayName()} · {roi.PlanName}  —  {roi.RoiMultiplier:F1}× 月费", 12));
                line.Children.Add(Subtle($"账期已用 API 估算 {PulseDateHelpers.FormatCurrency(roi.CycleApiEquivalentUsd, cur, state.ExchangeRates)} / 月费 {PulseDateHelpers.FormatCurrency(roi.MonthlyFeeUsd, cur, state.ExchangeRates)} · 距续费 {roi.DaysRemaining} 天"));
                line.Children.Add(new ProgressBar { Value = roi.CycleProgress * 100, Maximum = 100, Height = 5 });
                roiStack.Children.Add(Card(line, 12));
            }
            root.Children.Add(roiStack);
        }

        // Inline subscription editor
        var edStack = new StackPanel { Spacing = 8 };
        edStack.Children.Add(Heading("固定订阅管理", 14));
        foreach (var pid in new[] { ProviderId.Codex, ProviderId.Antigravity, ProviderId.Claude })
        {
            var existing = state.Subscriptions.FirstOrDefault(s => s.Provider == pid)
                           ?? new SubscriptionConfig(pid, "", 20, CurrencyCode.USD, 1, false);
            var row = new Grid { ColumnSpacing = 8 };
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(110) });
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(90) });
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(70) });
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

            var toggle = new CheckBox { Content = pid.DisplayName(), IsChecked = existing.Enabled };
            var planBox = new TextBox { PlaceholderText = "套餐名", Text = existing.PlanName };
            var amtBox = new TextBox { PlaceholderText = "月费", Text = existing.MonthlyAmount.ToString(CultureInfo.InvariantCulture) };
            var dayBox = new TextBox { PlaceholderText = "续费日", Text = existing.BillingDay.ToString(CultureInfo.InvariantCulture) };
            var saveBtn = new Button { Content = "保存" };
            saveBtn.Click += async (_, _) =>
            {
                try
                {
                    var amt = double.TryParse(amtBox.Text, NumberStyles.Float, CultureInfo.InvariantCulture, out var a) ? a : 0;
                    var day = int.TryParse(dayBox.Text, out var d) ? Math.Clamp(d, 1, 31) : 1;
                    await state.Store.UpsertSubscriptionAsync(new SubscriptionConfig(pid, planBox.Text, amt, existing.Currency, day, toggle.IsChecked == true));
                    await state.LoadCachedStateAsync();
                }
                catch { }
            };
            Grid.SetColumn(planBox, 1); Grid.SetColumn(amtBox, 2); Grid.SetColumn(dayBox, 3); Grid.SetColumn(saveBtn, 4);
            row.Children.Add(toggle); row.Children.Add(planBox); row.Children.Add(amtBox); row.Children.Add(dayBox); row.Children.Add(saveBtn);
            edStack.Children.Add(row);
        }
        var pBtn = new HyperlinkButton { Content = "打开模型价格设置 →", Padding = new Thickness(0) };
        pBtn.Click += (_, _) => openSettings();
        edStack.Children.Add(pBtn);
        root.Children.Add(Card(edStack));

        return new ScrollViewer { Content = root };
    }

    // =========================================================================
    // 6. 洞察与诊断 (Insights & Diagnostics) — 3 Sub-Tabs
    // =========================================================================
    private static UIElement BuildInsightsPage(PulseAppState state)
    {
        var tabs = new TabView { IsAddTabButtonVisible = false, Padding = new Thickness(12, 6, 12, 12) };

        // Sub-tab 1: 深度洞察
        var ins = new StackPanel { Spacing = 14, Padding = new Thickness(8) };
        var perf = state.ActiveReport.SessionPerf;
        var perfRow = new Grid { ColumnSpacing = 12 };
        for (var i = 0; i < 4; i++) perfRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        AddStatCard(perfRow, 0, "计时样本数", $"{perf.TimedEventCount}");
        AddStatCard(perfRow, 1, "平均 TTFT", perf.AvgTtftMs.HasValue ? $"{perf.AvgTtftMs:F0} ms" : "—");
        AddStatCard(perfRow, 2, "平均吞吐", perf.AvgTokensPerSec.HasValue ? $"{perf.AvgTokensPerSec:F1} tok/s" : "—");
        AddStatCard(perfRow, 3, "中位吞吐", perf.MedianTokensPerSec.HasValue ? $"{perf.MedianTokensPerSec:F1} tok/s" : "—");
        ins.Children.Add(perfRow);

        var habStack = new StackPanel { Spacing = 6 };
        habStack.Children.Add(Heading("项目上下文习惯与压缩风险", 13));
        foreach (var h in state.ActiveReport.ProjectHabits.Take(10))
            habStack.Children.Add(Subtle($"{h.DisplayName} · {h.SessionCount} 会话 · 平均 {h.AvgTurnsPerSession:F1} 轮 · 压缩 {h.CompactionCount} 次 — {h.Recommendation}"));
        if (state.ActiveReport.ProjectHabits.Count == 0) habStack.Children.Add(Subtle("暂无项目习惯数据。"));
        ins.Children.Add(Card(habStack, state));

        // Model × Effort summary table (P50/P90/Max)
        if (state.ActiveReport.EffortSummaries.Count > 0)
        {
            var effStack = new StackPanel { Spacing = 6 };
            effStack.Children.Add(Heading("模型推理档位分布（P50 / P90 / Max 单会话 Token）", 13));
            foreach (var e in state.ActiveReport.EffortSummaries.Take(12))
                effStack.Children.Add(Subtle($"{e.ModelId} · {e.Effort} · {e.SessionCount} 会话 · P50 {e.P50Tokens:N0} / P90 {e.P90Tokens:N0} / Max {e.MaxTokens:N0} · 均 {e.AvgPerSession:N0}"));
            ins.Children.Add(Card(effStack, state));
        }
        tabs.TabItems.Add(new TabViewItem { Header = "深度洞察", IsClosable = false, Content = new ScrollViewer { Content = ins } });

        // Sub-tab 2: 本地存储
        var stPanel = new StackPanel { Spacing = 12, Padding = new Thickness(8) };
        var stBtns = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
        var scanBtn = new Button { Content = "只读扫描本地 AI 存储" };
        scanBtn.Click += (_, _) => _ = state.ScanLocalStorageAsync();
        stBtns.Children.Add(scanBtn);
        if (state.DiskSnapshot is { } snap)
        {
            var copyMd = new Button { Content = "复制 Markdown 报告" };
            copyMd.Click += (_, _) =>
            {
                try
                {
                    var md = $"# Pulse 本地存储报告\n总占用：{DiskStorageSnapshot.FormatBytes(snap.TotalBytes)}（{snap.TotalFiles:N0} 文件）\n\n"
                        + string.Join("\n", snap.Items.OrderByDescending(i => i.Bytes).Select(i => $"- **{i.ToolName}** ({i.Category}): {DiskStorageSnapshot.FormatBytes(i.Bytes)} — `{i.Path}`"));
                    var dp = new DataPackage(); dp.SetText(md); Clipboard.SetContent(dp);
                }
                catch { }
            };
            stBtns.Children.Add(copyMd);
        }
        stPanel.Children.Add(stBtns);
        if (state.DiskSnapshot is { } snap2)
        {
            stPanel.Children.Add(Heading($"总占用：{DiskStorageSnapshot.FormatBytes(snap2.TotalBytes)}（{snap2.TotalFiles:N0} 文件）", 14));
            foreach (var item in snap2.Items.OrderByDescending(i => i.Bytes))
                stPanel.Children.Add(Subtle($"{item.ToolName} · {item.Category} · {DiskStorageSnapshot.FormatBytes(item.Bytes)} ({item.FileCount} 文件) — {item.Path}"));
        }
        tabs.TabItems.Add(new TabViewItem { Header = "本地存储", IsClosable = false, Content = new ScrollViewer { Content = stPanel } });

        // Sub-tab 3: 数据与诊断
        var diag = new StackPanel { Spacing = 12, Padding = new Thickness(8) };
        var btnRow = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
        var orBtn = new Button { Content = "同步 OpenRouter 定价" };
        orBtn.Click += (_, _) => _ = state.SyncOpenRouterPricingAsync();
        var fxBtn = new Button { Content = "同步实时汇率" };
        fxBtn.Click += (_, _) => _ = state.SyncExchangeRatesAsync();
        btnRow.Children.Add(orBtn); btnRow.Children.Add(fxBtn);
        diag.Children.Add(btnRow);
        diag.Children.Add(Subtle($"SQLite 事件数：{state.DbEventCount:N0} · 文件游标：{state.DbCursorCount:N0} · 数据库：{state.Store.DatabasePath}"));

        var ndStack = new StackPanel { Spacing = 6 };
        ndStack.Children.Add(Heading("联网目标服务与用途清单（透明声明）", 13));
        foreach (var d in NetworkDisclosures.All)
            ndStack.Children.Add(Subtle($"• {d.Provider} — {d.Purpose} [{d.Nature}] ({d.Endpoint})", 11));
        diag.Children.Add(Card(ndStack, state));
        tabs.TabItems.Add(new TabViewItem { Header = "数据与诊断", IsClosable = false, Content = new ScrollViewer { Content = diag } });

        tabs.SelectedIndex = Math.Clamp(_insightsTabIndex, 0, 2);
        tabs.SelectionChanged += (_, _) => _insightsTabIndex = tabs.SelectedIndex;
        return tabs;
    }

    // Helpers
    private static (List<int[]> Weeks, List<string> Labels) BuildMondayWeeksWithLabels(IReadOnlyList<DailyHeatmapCell> cells, int weekCount, TokenUnitStyle unit)
    {
        var map = new Dictionary<string, DailyHeatmapCell>(StringComparer.Ordinal);
        foreach (var c in cells) map[c.Day] = c;
        var today = DateTime.Today;
        var dowOffset = ((int)today.DayOfWeek + 6) % 7;
        var thisMonday = today.AddDays(-dowOffset);
        var start = thisMonday.AddDays(-(weekCount - 1) * 7);
        var list = new List<int[]>(weekCount);
        var labels = new List<string>(weekCount * 7);
        for (var w = 0; w < weekCount; w++)
        {
            var col = new int[7];
            for (var d = 0; d < 7; d++)
            {
                var date = start.AddDays(w * 7 + d);
                var key = date.ToString("yyyy-MM-dd", CultureInfo.InvariantCulture);
                if (date <= today && map.TryGetValue(key, out var cell))
                {
                    col[d] = cell.Level;
                    labels.Add($"{key} · {PulseDateHelpers.FormatCompactTokens(cell.TotalTokens, unit)}");
                }
                else
                {
                    col[d] = 0;
                    labels.Add($"{key} · 0");
                }
            }
            list.Add(col);
        }
        return (list, labels);
    }

    private static void AddStatCell(Grid g, int col, string label, string value, Color? color = null)
    {
        var st = new StackPanel { Spacing = 2 };
        st.Children.Add(Subtle(label, 10));
        st.Children.Add(new TextBlock { Text = value, FontSize = 15, FontWeight = FontWeights.SemiBold, Foreground = color.HasValue ? PulseColors.Brush(color.Value) : null });
        Grid.SetColumn(st, col);
        g.Children.Add(st);
    }

    private static void AddStatGridCell(Grid g, int row, int col, string label, string value)
    {
        var st = new StackPanel { Spacing = 2 };
        st.Children.Add(Subtle(label, 10));
        st.Children.Add(new TextBlock { Text = value, FontSize = 16, FontWeight = FontWeights.Bold });
        Grid.SetRow(st, row); Grid.SetColumn(st, col);
        g.Children.Add(st);
    }

    private static void AddStatCard(Grid g, int col, string label, string value, Color? color = null)
    {
        var st = new StackPanel { Spacing = 4 };
        st.Children.Add(Subtle(label, 11));
        st.Children.Add(new TextBlock { Text = value, FontSize = 22, FontWeight = FontWeights.Bold, Foreground = color.HasValue ? PulseColors.Brush(color.Value) : null });
        var c = Card(st, 12);
        Grid.SetColumn(c, col);
        g.Children.Add(c);
    }

    private static void AddCell(Grid g, int col, string text, bool bold = false)
    {
        var t = new TextBlock { Text = text, FontSize = 12, FontWeight = bold ? FontWeights.SemiBold : FontWeights.Normal };
        Grid.SetColumn(t, col);
        g.Children.Add(t);
    }
}
