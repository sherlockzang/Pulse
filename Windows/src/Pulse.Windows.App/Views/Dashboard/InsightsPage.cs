using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Pulse.Core.Domain;
using Pulse.Core.Localization;
using Pulse.Core.Storage;
using Pulse.Windows.App.Controls;
using Pulse.Windows.App.State;

namespace Pulse.Windows.App.Views.Dashboard;

public static class InsightsPage
{
    public const string ClearDataButtonName = "ClearDataButton";

    public static UIElement Build(
        PulseAppState state,
        DashboardViewState view,
        Action<string, ProviderId?> navigate,
        Action<string?> openSettings)
    {
        var r = state.ActiveReport;
        var root = new StackPanel { Spacing = 14, Padding = new Thickness(20, 8, 20, 24) };

        var tabBar = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6 };
        string[] tabs = [PulseLocalization.L("深度洞察"), PulseLocalization.L("本地存储"), PulseLocalization.L("数据库与诊断")];
        for (var i = 0; i < tabs.Length; i++)
        {
            var idx = i;
            var btn = new Button
            {
                Content = tabs[i],
                FontSize = 12,
                Padding = new Thickness(10, 4, 10, 4),
                Background = view.InsightsTabIndex == idx ? PulseColors.Brush(global::Windows.UI.Color.FromArgb(42, 51, 140, 237)) : new Microsoft.UI.Xaml.Media.SolidColorBrush(Microsoft.UI.Colors.Transparent),
                BorderThickness = new Thickness(0)
            };
            btn.Click += (_, _) => { view.InsightsTabIndex = idx; state.NotifyChanged(); };
            tabBar.Children.Add(btn);
        }
        root.Children.Add(tabBar);

        if (view.InsightsTabIndex == 0)
        {
            root.Children.Add(DashboardControls.BuildGrowthCard(state));
            root.Children.Add(DashboardControls.BuildFindingsCard(state, navigate, openSettings));

            // Performance KPIs
            var perfSp = new StackPanel { Spacing = 8 };
            perfSp.Children.Add(DashboardControls.Heading(PulseLocalization.L("性能指标")));
            var pGrid = new Grid { ColumnSpacing = 12 };
            for (var i = 0; i < 4; i++) pGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            DashboardControls.AddStatCell(pGrid, 0, "TTFT Avg", r.SessionPerf.AvgTtftMs.HasValue ? $"{r.SessionPerf.AvgTtftMs:F0} ms" : "—");
            DashboardControls.AddStatCell(pGrid, 1, "TTFT P50", r.SessionPerf.MedianTtftMs.HasValue ? $"{r.SessionPerf.MedianTtftMs:F0} ms" : "—");
            DashboardControls.AddStatCell(pGrid, 2, "TPS Avg", r.SessionPerf.AvgTokensPerSec.HasValue ? $"{r.SessionPerf.AvgTokensPerSec:F1}" : "—");
            DashboardControls.AddStatCell(pGrid, 3, "TPS P50", r.SessionPerf.MedianTokensPerSec.HasValue ? $"{r.SessionPerf.MedianTokensPerSec:F1}" : "—");
            perfSp.Children.Add(pGrid);
            root.Children.Add(DashboardControls.Card(perfSp, state));

            // Project compaction habits (truthfully marks "未记录" when no sessions from recording tools)
            if (r.ProjectHabits.Count > 0)
            {
                var hSp = new StackPanel { Spacing = 6 };
                hSp.Children.Add(DashboardControls.Heading(PulseLocalization.L("项目习惯")));
                foreach (var h in r.ProjectHabits.Take(12))
                {
                    var row = new Grid { ColumnSpacing = 8 };
                    row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                    row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(100) });
                    row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(100) });
                    row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(100) });
                    row.Children.Add(DashboardControls.MakeCell(h.DisplayName, 0, true));
                    row.Children.Add(DashboardControls.MakeCell(h.TurnSessions > 0 ? $"{h.AvgTurnsPerSession:F1}" : PulseLocalization.L("未记录"), 1, false, TextAlignment.Right));
                    row.Children.Add(DashboardControls.MakeCell(h.CompactionSessions > 0 ? $"{h.CompactionCount}" : PulseLocalization.L("未记录"), 2, false, TextAlignment.Right));
                    var riskCol = h.RiskLevel is CompactionRiskLevel.Frequent or CompactionRiskLevel.LongRunning ? PulseColors.WarmAmber : PulseColors.Emerald;
                    row.Children.Add(DashboardControls.MakeCell(h.CompactionSessions > 0 ? h.RiskLevel.ToString() : "—", 3, true, TextAlignment.Right, h.CompactionSessions > 0 ? riskCol : PulseColors.CoolSlate));
                    hSp.Children.Add(row);
                }
                root.Children.Add(DashboardControls.Card(hSp, state));
            }
        }
        else if (view.InsightsTabIndex == 1)
        {
            var stSp = new StackPanel { Spacing = 10 };
            var head = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
            var scanBtn = new Button { Content = PulseLocalization.L("重新扫描存储") };
            scanBtn.Click += (_, _) => _ = state.ScanLocalStorageAsync();
            head.Children.Add(scanBtn);
            if (state.DiskSnapshot is { } snap)
            {
                var copyBtn = new Button { Content = PulseLocalization.L("导出 Markdown 报告") };
                copyBtn.Click += (_, _) => DashboardControls.CopyText(snap.MarkdownReport());
                head.Children.Add(copyBtn);
            }
            stSp.Children.Add(head);

            if (state.DiskSnapshot is { } ds)
            {
                stSp.Children.Add(DashboardControls.Subtle($"{DiskStorageSnapshot.FormatBytes(ds.TotalBytes)} · {ds.TotalFiles:N0} files"));
                foreach (var item in ds.Items.OrderByDescending(i => i.Bytes))
                {
                    var row = new Grid { ColumnSpacing = 8 };
                    row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(130) });
                    row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                    row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(95) });
                    row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                    row.Children.Add(DashboardControls.MakeCell($"{item.ToolName} · {PulseLocalization.Display(item.Category)}", 0, true));
                    row.Children.Add(DashboardControls.MakeCell(item.Path, 1, false, TextAlignment.Left, PulseColors.CoolSlate));
                    row.Children.Add(DashboardControls.MakeCell(DiskStorageSnapshot.FormatBytes(item.Bytes), 2, true, TextAlignment.Right));
                    var (riskLabel, riskCol) = item.Risk switch
                    {
                        StorageCleanupRisk.SafeToClear => (PulseLocalization.L("可安全清理"), PulseColors.Emerald),
                        StorageCleanupRisk.ReviewFirst => (PulseLocalization.L("需确认"), PulseColors.WarmAmber),
                        _ => (PulseLocalization.L("请勿删除"), PulseColors.CoralRose)
                    };
                    var badge = DashboardControls.Badge(riskLabel, riskCol);
                    Grid.SetColumn(badge, 3);
                    row.Children.Add(badge);
                    stSp.Children.Add(row);
                }
            }
            else stSp.Children.Add(DashboardControls.Subtle(PulseLocalization.L("暂无数据")));
            root.Children.Add(DashboardControls.Card(stSp, state));
        }
        else
        {
            var diagSp = new StackPanel { Spacing = 10 };
            diagSp.Children.Add(DashboardControls.Heading(PulseLocalization.L("数据库与诊断")));
            diagSp.Children.Add(DashboardControls.Subtle($"Schema v{PulseSqliteStore.TargetSchemaVersion} · {state.DbEventCount:N0} events · {state.DbCursorCount:N0} cursors · Recovery: {state.DbRecoveryMode}"));

            if (!state.UsageIssues.IsEmpty)
            {
                foreach (var kv in state.UsageIssues)
                    diagSp.Children.Add(DashboardControls.Badge($"{kv.Key.DisplayName()}: {PulseLocalization.Display(kv.Value)}", PulseColors.WarmAmber, 11));
            }

            var actions = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
            var orBtn = new Button { Content = PulseLocalization.L("同步 OpenRouter 价格") };
            orBtn.Click += (_, _) => _ = state.SyncOpenRouterPricingAsync();
            var fxBtn = new Button { Content = PulseLocalization.L("同步实时汇率") };
            fxBtn.Click += (_, _) => _ = state.SyncExchangeRatesAsync();
            var clearBtn = new Button { Name = ClearDataButtonName, Content = PulseLocalization.L("清除 Pulse 数据") };
            clearBtn.Click += async (_, _) =>
            {
                try
                {
                    // Anything but the explicit choice keeps the data, including Esc and a dialog that cannot be shown.
                    if (await BuildClearDataDialog(state, clearBtn.XamlRoot).ShowAsync() != ContentDialogResult.Primary) return;
                    await state.Store.ClearAllPulseDataAsync();
                    await state.LoadCachedStateAsync();
                }
                catch { /* Keep existing UI state visible if clear fails */ }
            };
            actions.Children.Add(orBtn);
            actions.Children.Add(fxBtn);
            actions.Children.Add(clearBtn);
            diagSp.Children.Add(actions);

            foreach (var d in NetworkDisclosures.All)
                diagSp.Children.Add(DashboardControls.Subtle($"• {d.Provider} — {d.Endpoint} ({PulseLocalization.Display(d.Nature)})", 11));
            root.Children.Add(DashboardControls.Card(diagSp, state));
        }

        return root;
    }

    /// <summary>Asks before the history, custom prices, project groups and subscriptions are deleted. Enter cancels.</summary>
    private static ContentDialog BuildClearDataDialog(PulseAppState state, XamlRoot xamlRoot) => new()
    {
        XamlRoot = xamlRoot,
        RequestedTheme = DashboardControls.IsDark(state) ? ElementTheme.Dark : ElementTheme.Light,
        Title = PulseLocalization.L("确认清除全部 Pulse 历史统计与缓存？"),
        Content = new TextBlock
        {
            Text = PulseLocalization.L("将删除 Pulse 保存的用量与额度历史、自定义价格、项目分组和订阅，无法撤销。各工具自己的日志不受影响，仍在本机的日志会在下次同步时重新读取。"),
            TextWrapping = TextWrapping.Wrap
        },
        PrimaryButtonText = PulseLocalization.L("清除 Pulse 数据"),
        CloseButtonText = PulseLocalization.L("取消"),
        DefaultButton = ContentDialogButton.Close
    };
}
