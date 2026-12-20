using System.Globalization;
using Microsoft.UI;
using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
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
            "costs" => BuildCostsPage(state, openSettings),
            "insights" => BuildInsightsPage(state),
            _ => BuildOverviewPage(state, navigate, openPricingDraft)
        };
    }

    private static Border Card(UIElement child, double padding = 16) => new()
    {
        CornerRadius = new CornerRadius(10),
        Padding = new Thickness(padding),
        Background = new SolidColorBrush(Color.FromArgb(20, 255, 255, 255)),
        BorderBrush = new SolidColorBrush(Color.FromArgb(35, 128, 128, 128)),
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

        // Row 2: Distribution cards (by Tool)
        if (r.ProviderShares.Count > 0)
        {
            var distStack = new StackPanel { Spacing = 8 };
            distStack.Children.Add(Heading("用量分布（点击筛选平台）", 13));
            var dWrap = new GridView
            {
                SelectionMode = ListViewSelectionMode.None,
                IsItemClickEnabled = false,
                MaxHeight = 200
            };
            var allBtn = MakeShareTile(null, "全部工具", 1.0, r.Cost.FormatEstimateLabel(cur, state.ExchangeRates), $"{r.Models.Count} 个模型", () =>
            {
                state.SelectedProviderFilter = null;
                _ = state.ReloadReportsAsync();
            });
            dWrap.Items.Add(allBtn);
            foreach (var ps in r.ProviderShares)
            {
                var pCopy = ps.Provider;
                var est = ps.TotalTokens <= 0 ? "—" : (ps.EstimatedUsd <= 0 && ps.HasUnpriced ? "未定价" : (ps.HasUnpriced ? "≥ " : "") + PulseDateHelpers.FormatCurrency(ps.EstimatedUsd, cur, state.ExchangeRates));
                dWrap.Items.Add(MakeShareTile(pCopy, pCopy.DisplayName(), ps.Share, est, $"{ps.ModelCount} 个模型", () =>
                {
                    state.SelectedProviderFilter = state.SelectedProviderFilter == pCopy ? null : pCopy;
                    _ = state.ReloadReportsAsync();
                }));
            }
            distStack.Children.Add(dWrap);
            root.Children.Add(distStack);
        }

        // Row 3: Trend chart + 15-week Monday-start heatmap
        var row3 = new Grid { ColumnSpacing = 14 };
        row3.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1.2, GridUnitType.Star) });
        row3.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });

        var bars = r.Buckets.TakeLast(45).Select(b => (
            b.Id, b.Label, (double)b.TotalTokens, PulseColors.Sapphire,
            $"{b.Label}\n{PulseDateHelpers.FormatCompactTokens(b.TotalTokens, unit)} · {b.EventCount} 次")).ToList();
        var trendHost = new StackPanel { Spacing = 8 };
        trendHost.Children.Add(Heading("使用趋势", 13));
        trendHost.Children.Add(new PulseBarChartControl(bars, id => { state.SelectedBucketId = id; navigate("sessions", state.SelectedProviderFilter); }) { Height = 160 });
        row3.Children.Add(Card(trendHost));

        var hmStack = new StackPanel { Spacing = 8 };
        hmStack.Children.Add(Heading("近 15 周热力图（周一为起始）", 13));
        var weeks15 = BuildMondayWeeks(state.HeatmapCells, 15);
        hmStack.Children.Add(new PulseHeatmapGridControl(weeks15, isDark: true) { Height = 135 });
        var actBtn = new HyperlinkButton { Content = "查看全年热力图与 24h 回溯 →", Padding = new Thickness(0) };
        actBtn.Click += (_, _) => navigate("activity", null);
        hmStack.Children.Add(actBtn);
        var hmCard = Card(hmStack);
        Grid.SetColumn(hmCard, 1);
        row3.Children.Add(hmCard);
        root.Children.Add(row3);

        // Row 4: Bottom Detail Tables (Daily / Models / Projects)
        var tabView = new TabView { IsAddTabButtonVisible = false, MinHeight = 280 };
        tabView.TabItems.Add(new TabViewItem { Header = "每日细目", IsClosable = false, Content = BuildDailyTable(r.Buckets, unit, state, navigate) });
        tabView.TabItems.Add(new TabViewItem { Header = "模型明细", IsClosable = false, Content = BuildModelsTable(r.Models, unit, cur, state.ExchangeRates, openPricingDraft) });
        tabView.TabItems.Add(new TabViewItem { Header = "项目用量", IsClosable = false, Content = BuildProjectsTable(r.Projects, unit, cur, state.ExchangeRates, state, navigate) });
        root.Children.Add(Card(tabView, 8));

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
        var list = new StackPanel { Spacing = 4, Padding = new Thickness(4) };
        foreach (var b in buckets.Reverse().Take(10))
        {
            var row = new Grid { ColumnSpacing = 8, Padding = new Thickness(6, 5, 6, 5) };
            for (var i = 0; i < 6; i++) row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(i == 0 ? 1.3 : 1, GridUnitType.Star) });
            row.Children.Add(new TextBlock { Text = b.Id, FontSize = 12 });
            AddCell(row, 1, PulseDateHelpers.FormatCompactTokens(b.TotalTokens, unit), true);
            AddCell(row, 2, $"入 {PulseDateHelpers.FormatCompactTokens(b.FreshInputTokens, unit)}");
            AddCell(row, 3, $"缓 {PulseDateHelpers.FormatCompactTokens(b.CachedInputTokens, unit)}");
            AddCell(row, 4, $"出 {PulseDateHelpers.FormatCompactTokens(b.OutputTokens, unit)}");
            AddCell(row, 5, $"{b.EventCount} 次");
            row.Tapped += (_, _) => { state.SelectedBucketId = b.Id; nav("activity", state.SelectedProviderFilter); };
            list.Children.Add(row);
        }
        return list.Children.Count > 0 ? list : Subtle("当前时间范围无记录");
    }

    private static UIElement BuildModelsTable(IReadOnlyList<ModelSummary> models, TokenUnitStyle unit, CurrencyCode cur, IReadOnlyDictionary<CurrencyCode, double> fx, Action<string> openPricingDraft)
    {
        var list = new StackPanel { Spacing = 4, Padding = new Thickness(4) };
        foreach (var m in models.Take(10))
        {
            var row = new Grid { ColumnSpacing = 8, Padding = new Thickness(6, 5, 6, 5) };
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
            AddCell(row, 2, $"命中 {(m.CacheHitRate * 100):F1}%");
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
            list.Children.Add(row);
        }
        return list.Children.Count > 0 ? list : Subtle("当前时间范围无模型数据");
    }

    private static UIElement BuildProjectsTable(IReadOnlyList<ProjectSummary> projects, TokenUnitStyle unit, CurrencyCode cur, IReadOnlyDictionary<CurrencyCode, double> fx, PulseAppState state, Action<string, ProviderId?> nav)
    {
        var list = new StackPanel { Spacing = 4, Padding = new Thickness(4) };
        foreach (var p in projects.Take(10))
        {
            var row = new Grid { ColumnSpacing = 8, Padding = new Thickness(6, 5, 6, 5) };
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(2.2, GridUnitType.Star) });
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1.0, GridUnitType.Star) });
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1.0, GridUnitType.Star) });
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1.0, GridUnitType.Star) });
            row.Children.Add(new TextBlock { Text = p.DisplayName, FontSize = 12, FontWeight = p.IsGrouped ? FontWeights.SemiBold : FontWeights.Normal });
            AddCell(row, 1, PulseDateHelpers.FormatCompactTokens(p.TotalTokens, unit), true);
            AddCell(row, 2, PulseDateHelpers.FormatCurrency(p.EstimatedUsd, cur, fx));
            AddCell(row, 3, $"{p.SessionCount} 会话");
            var pid = p.Id;
            row.Tapped += (_, _) => { state.SelectedProjectId = pid; nav("sessions", state.SelectedProviderFilter); };
            list.Children.Add(row);
        }
        return list.Children.Count > 0 ? list : Subtle("当前时间范围无项目数据");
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

            if (st.DisplayWindows.Count > 0)
            {
                foreach (var group in st.DisplayWindows.GroupBy(w => w.PoolId))
                {
                    var wins = group.ToList();
                    var row = new Grid { ColumnSpacing = 14 };
                    for (var i = 0; i < Math.Min(2, wins.Count); i++)
                    {
                        row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                        var w = wins[i];
                        var used = w.EffectiveUsedPercent ?? 0;
                        var rem = w.EffectiveRemainingPercent ?? 0;
                        var val = showRem ? rem : used;
                        var atRisk = w.IsAtRisk(now);
                        var cd = PulseDateHelpers.CompactCountdown(w.ResetsAt, now);
                        var box = new StackPanel { Spacing = 6 };
                        box.Children.Add(Heading($"{w.PoolName} · {w.WindowLabel}", 12));
                        box.Children.Add(new TextBlock { Text = $"{(showRem ? "余" : "用")} {val:F0}%", FontSize = 24, FontWeight = FontWeights.Bold, Foreground = PulseColors.Brush(PulseColors.QuotaStatus(used, atRisk, st.Health.Status == ProviderHealthStatus.Stale)) });
                        box.Children.Add(new QuotaProgressTrack(val / 100.0, used / 100.0, w.ExpectedUsedFraction(now), 8, showRem, atRisk, st.Health.Status == ProviderHealthStatus.Stale));
                        var resetInfo = cd is not null ? $"{cd} 后 · {w.ResetsAt!.Value.ToLocalTime():MM-dd HH:mm} 重置" : (w.ResetsAt.HasValue ? "已到重置时间，待确认" : "暂无重置时间");
                        box.Children.Add(Subtle(resetInfo, 11));
                        if (atRisk && w.ProjectedExhaustion() is { } ex)
                            box.Children.Add(new TextBlock { Text = $"⏳ 预计 {PulseDateHelpers.CompactCountdown(ex, now)} 用完（早于重置）", FontSize = 11, Foreground = PulseColors.Brush(PulseColors.WarmAmber) });
                        var tileCard = Card(box, 12);
                        Grid.SetColumn(tileCard, i);
                        row.Children.Add(tileCard);
                    }
                    stack.Children.Add(row);
                }

                // Codex read-only Reset Cards section with expandable expiry breakdown
                if (pid == ProviderId.Codex)
                {
                    var rw = st.ResetCardWindow;
                    var rcPanel = new StackPanel { Spacing = 6 };
                    if (!state.Preferences.CodexOnlineOptIn)
                        rcPanel.Children.Add(Subtle("重置卡（只读）：未开启联网查询（可在「设置 → 数据源」开启）"));
                    else if (rw?.ResetsAvailableCount is null)
                        rcPanel.Children.Add(Subtle("重置卡（只读）：服务暂未提供卡数"));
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
            AddStatCell(g, 1, "今日 API", dsToday is { TotalTokens: > 0 } ? PulseDateHelpers.FormatCurrency(dsToday.EstimatedUsd, cur, state.ExchangeRates) : "—", PulseColors.Emerald);
            AddStatCell(g, 2, "近 30 天", $"{PulseDateHelpers.FormatCompactTokens(ds30.Tokens, unit)} · {ds30.Sessions} 会话");
            dsStack.Children.Add(g);
            var link = new HyperlinkButton { Content = "查看 DeepSeek 用量明细 →", Padding = new Thickness(0) };
            link.Click += (_, _) => navigate("overview", ProviderId.DeepSeek);
            dsStack.Children.Add(link);
            root.Children.Add(Card(dsStack));
        }

        return new ScrollViewer { Content = root };
    }

    // =========================================================================
    // 3. 会话与项目 (Sessions & Projects) — Master-Detail
    // =========================================================================
    private static UIElement BuildSessionsPage(PulseAppState state)
    {
        var sessions = state.ActiveReport.Sessions;
        var unit = state.Preferences.TokenUnitEnum;
        var cur = state.Preferences.CurrencyEnum;

        var split = new Grid { ColumnSpacing = 14, Padding = new Thickness(20, 8, 20, 16) };
        split.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        split.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(360) });

        var inspector = new ContentPresenter();
        var list = new ListView { ItemsSource = sessions.Select(s => $"{s.Provider.DisplayName()} · {s.ProjectDisplayName}\n{PulseDateHelpers.FormatCompactTokens(s.TotalTokens, unit)} · {s.PrimaryModel} · {s.LastActive.ToLocalTime():MM-dd HH:mm}").ToList() };
        list.SelectionChanged += (_, _) =>
        {
            if (list.SelectedIndex >= 0 && list.SelectedIndex < sessions.Count)
                inspector.Content = BuildSessionInspector(sessions[list.SelectedIndex], unit, cur, state.ExchangeRates);
        };
        if (sessions.Count > 0)
        {
            list.SelectedIndex = 0;
            inspector.Content = BuildSessionInspector(sessions[0], unit, cur, state.ExchangeRates);
        }
        else inspector.Content = Subtle("当前筛选范围内没有会话记录。");

        var leftCard = Card(new ScrollViewer { Content = list }, 8);
        split.Children.Add(leftCard);
        var rightCard = Card(new ScrollViewer { Content = inspector }, 16);
        Grid.SetColumn(rightCard, 1);
        split.Children.Add(rightCard);
        return split;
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

        var copyBtn = new Button { Content = "复制会话 ID", FontSize = 11 };
        copyBtn.Click += (_, _) => { var dp = new DataPackage(); dp.SetText(s.SessionId); Clipboard.SetContent(dp); };
        st.Children.Add(copyBtn);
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

        // 53-week Monday-start heatmap
        var hmStack = new StackPanel { Spacing = 8 };
        hmStack.Children.Add(Heading($"53 周活跃热力图（活跃 {r.ActiveDays} 天 · 当前连续 {r.CurrentStreak} 天 · 最长 {r.LongestStreak} 天）", 14));
        hmStack.Children.Add(new PulseHeatmapGridControl(BuildMondayWeeks(state.HeatmapCells, 53), isDark: true) { Height = 155 });
        root.Children.Add(Card(hmStack));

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
                var amt = double.TryParse(amtBox.Text, NumberStyles.Float, CultureInfo.InvariantCulture, out var a) ? a : 0;
                var day = int.TryParse(dayBox.Text, out var d) ? Math.Clamp(d, 1, 31) : 1;
                await state.Store.UpsertSubscriptionAsync(new SubscriptionConfig(pid, planBox.Text, amt, existing.Currency, day, toggle.IsChecked == true));
                await state.LoadCachedStateAsync();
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
        ins.Children.Add(Card(habStack));
        tabs.TabItems.Add(new TabViewItem { Header = "深度洞察", IsClosable = false, Content = new ScrollViewer { Content = ins } });

        // Sub-tab 2: 本地存储
        var stPanel = new StackPanel { Spacing = 12, Padding = new Thickness(8) };
        var scanBtn = new Button { Content = "只读扫描本地 AI 存储" };
        scanBtn.Click += (_, _) => _ = state.ScanLocalStorageAsync();
        stPanel.Children.Add(scanBtn);
        if (state.DiskSnapshot is { } snap)
        {
            stPanel.Children.Add(Heading($"总占用：{DiskStorageSnapshot.FormatBytes(snap.TotalBytes)}（{snap.TotalFiles:N0} 文件）", 14));
            foreach (var item in snap.Items.OrderByDescending(i => i.Bytes))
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
        diag.Children.Add(Card(ndStack));
        tabs.TabItems.Add(new TabViewItem { Header = "数据与诊断", IsClosable = false, Content = new ScrollViewer { Content = diag } });

        return tabs;
    }

    // Helpers
    private static List<int[]> BuildMondayWeeks(IReadOnlyList<DailyHeatmapCell> cells, int weekCount)
    {
        var map = cells.ToDictionary(c => c.Day, c => c.Level, StringComparer.Ordinal);
        var today = DateTime.Today;
        var dowOffset = ((int)today.DayOfWeek + 6) % 7;
        var thisMonday = today.AddDays(-dowOffset);
        var start = thisMonday.AddDays(-(weekCount - 1) * 7);
        var list = new List<int[]>(weekCount);
        for (var w = 0; w < weekCount; w++)
        {
            var col = new int[7];
            for (var d = 0; d < 7; d++)
            {
                var date = start.AddDays(w * 7 + d);
                col[d] = date > today ? 0 : map.GetValueOrDefault(date.ToString("yyyy-MM-dd", CultureInfo.InvariantCulture));
            }
            list.Add(col);
        }
        return list;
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
