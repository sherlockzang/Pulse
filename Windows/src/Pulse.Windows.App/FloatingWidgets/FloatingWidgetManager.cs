using System.Runtime.InteropServices;
using Microsoft.UI;
using Microsoft.UI.Composition.SystemBackdrops;
using Microsoft.UI.Text;
using Microsoft.UI.Windowing;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Pulse.Core.Domain;
using Pulse.Core.Widgets;
using Pulse.Windows.App.Controls;
using Pulse.Windows.App.State;
using Windows.Graphics;
using Windows.UI;
using WinRT.Interop;

namespace Pulse.Windows.App.FloatingWidgets;

/// <summary>
/// Manages optional lightweight native WinUI 3 floating desktop widgets (all 6 macOS widgets).
/// Strictly OFF by default — creates ZERO windows, ZERO timers, and ZERO processes when disabled.
/// Shares the main process's PulseWidgetSnapshot cache (zero duplicate log scans/API calls).
/// </summary>
public sealed class FloatingWidgetManager : IDisposable
{
    private readonly PulseAppState _state;
    private readonly Action<string> _openDeepLink;
    private readonly Dictionary<string, FloatingWidgetWindow> _windows = new(StringComparer.Ordinal);

    public FloatingWidgetManager(PulseAppState state, Action<string> openDeepLink)
    {
        _state = state;
        _openDeepLink = openDeepLink;
        _state.WidgetSnapshotUpdated += OnSnapshotUpdated;
    }

    public void SyncWithPreferences()
    {
        if (!_state.Preferences.FloatingWidgetsEnabled)
        {
            CloseAll();
            return;
        }

        var enabledIds = new HashSet<string>(StringComparer.Ordinal);
        foreach (var cfg in _state.Preferences.FloatingWidgets.Where(w => w.Enabled))
        {
            enabledIds.Add(cfg.KindId);
            if (_windows.TryGetValue(cfg.KindId, out var existing))
            {
                existing.ApplyConfig(cfg);
                existing.Render(_state.LatestWidgetSnapshot);
            }
            else
            {
                var win = new FloatingWidgetWindow(cfg, _state, _openDeepLink, () =>
                {
                    cfg.Enabled = false;
                    _state.SavePreferences();
                    SyncWithPreferences();
                });
                _windows[cfg.KindId] = win;
                win.Render(_state.LatestWidgetSnapshot);
                win.Activate();
            }
        }

        foreach (var id in _windows.Keys.Where(k => !enabledIds.Contains(k)).ToList())
        {
            _windows[id].Close();
            _windows.Remove(id);
        }
    }

    private void OnSnapshotUpdated(PulseWidgetSnapshot snap)
    {
        if (_windows.Count == 0) return;
        foreach (var win in _windows.Values)
            win.DispatcherQueue.TryEnqueue(() => win.Render(snap));
    }

    public void CloseAll()
    {
        foreach (var w in _windows.Values)
        {
            try { w.Close(); } catch { }
        }
        _windows.Clear();
    }

    public void Dispose()
    {
        _state.WidgetSnapshotUpdated -= OnSnapshotUpdated;
        CloseAll();
    }
}

public sealed class FloatingWidgetWindow : Window
{
    private const int GwlExStyle = -20;
    private const int WsExToolWindow = 0x00000080;

    private readonly FloatingWidgetConfig _cfg;
    private readonly PulseAppState _state;
    private readonly Action<string> _openDeepLink;
    private readonly Action _onHide;
    private readonly Border _frame = new();
    private readonly ContentPresenter _host = new();
    private readonly IntPtr _hwnd;

    public FloatingWidgetWindow(FloatingWidgetConfig cfg, PulseAppState state, Action<string> openDeepLink, Action onHide)
    {
        _cfg = cfg;
        _state = state;
        _openDeepLink = openDeepLink;
        _onHide = onHide;

        var kind = PulseWidgetKindExtensions.Parse(cfg.KindId);
        Title = $"Pulse · {kind.DisplayName()}";
        SystemBackdrop = new DesktopAcrylicBackdrop();
        _hwnd = WindowNative.GetWindowHandle(this);

        if (AppWindow.Presenter is OverlappedPresenter p)
        {
            p.SetBorderAndTitleBar(false, false);
            p.IsMaximizable = false;
            p.IsMinimizable = false;
            p.IsResizable = !cfg.Locked;
            p.IsAlwaysOnTop = true;
        }
        AppWindow.IsShownInSwitchers = false;

        // Hide from Alt+Tab / Win+Tab using WS_EX_TOOLWINDOW
        var exStyle = GetWindowLongPtr(_hwnd, GwlExStyle).ToInt64();
        SetWindowLongPtr(_hwnd, GwlExStyle, new IntPtr(exStyle | WsExToolWindow));

        _frame.CornerRadius = new CornerRadius(14);
        _frame.Padding = new Thickness(14);
        _frame.BorderThickness = new Thickness(1);
        _frame.BorderBrush = new SolidColorBrush(Color.FromArgb(55, 255, 255, 255));
        _frame.Child = _host;
        _frame.Opacity = Math.Clamp(cfg.Opacity, 0.4, 1.0);

        // Native borderless drag when unlocked
        _frame.PointerPressed += (_, e) =>
        {
            var pt = e.GetCurrentPoint(_frame);
            if (!pt.Properties.IsLeftButtonPressed || _cfg.Locked) return;
            ReleaseCapture();
            SendMessage(_hwnd, 0x00A1 /* WM_NCLBUTTONDOWN */, new IntPtr(2) /* HTCAPTION */, IntPtr.Zero);
            SaveCurrentBounds();
        };

        _frame.DoubleTapped += (_, _) => _openDeepLink(kind.DeepLink(_state.LatestWidgetSnapshot.TopModelsPeriodLabel));
        _frame.ContextFlyout = BuildContextMenu(kind);

        Content = _frame;
        ApplyConfig(cfg);
    }

    private MenuFlyout BuildContextMenu(PulseWidgetKind kind)
    {
        var menu = new MenuFlyout();
        foreach (var (lbl, sz, w, h) in new[] { ("小尺寸", "small", 190, 165), ("中尺寸", "medium", 340, 190), ("大尺寸", "large", 380, 320) })
        {
            var mi = new MenuFlyoutItem { Text = lbl };
            mi.Click += (_, _) =>
            {
                _cfg.Size = sz; _cfg.Width = w; _cfg.Height = h;
                _state.SavePreferences();
                ApplyConfig(_cfg);
                Render(_state.LatestWidgetSnapshot);
            };
            menu.Items.Add(mi);
        }
        menu.Items.Add(new MenuFlyoutSeparator());
        var lockItem = new ToggleMenuFlyoutItem { Text = "锁定位置与大小", IsChecked = _cfg.Locked };
        lockItem.Click += (_, _) =>
        {
            _cfg.Locked = lockItem.IsChecked;
            if (AppWindow.Presenter is OverlappedPresenter op) op.IsResizable = !_cfg.Locked;
            _state.SavePreferences();
        };
        menu.Items.Add(lockItem);

        var opSub = new MenuFlyoutSubItem { Text = "透明度" };
        foreach (var op in new[] { 1.0, 0.9, 0.75, 0.6, 0.45 })
        {
            var oi = new MenuFlyoutItem { Text = $"{op * 100:F0}%" };
            oi.Click += (_, _) => { _cfg.Opacity = op; _frame.Opacity = op; _state.SavePreferences(); };
            opSub.Items.Add(oi);
        }
        menu.Items.Add(opSub);

        menu.Items.Add(new MenuFlyoutSeparator());
        var openItem = new MenuFlyoutItem { Text = "打开主界面" };
        openItem.Click += (_, _) => _openDeepLink(kind.DeepLink(_state.LatestWidgetSnapshot.TopModelsPeriodLabel));
        var hideItem = new MenuFlyoutItem { Text = "隐藏此组件" };
        hideItem.Click += (_, _) => _onHide();
        menu.Items.Add(openItem); menu.Items.Add(hideItem);
        return menu;
    }

    public void ApplyConfig(FloatingWidgetConfig cfg)
    {
        _frame.Opacity = Math.Clamp(cfg.Opacity, 0.4, 1.0);
        if (AppWindow.Presenter is OverlappedPresenter op) op.IsResizable = !cfg.Locked;

        var target = new PointInt32((int)(cfg.X ?? 60), (int)(cfg.Y ?? 60));
        var work = DisplayArea.GetFromPoint(target, DisplayAreaFallback.Primary).WorkArea;
        var w = Math.Clamp((int)cfg.Width, 160, work.Width - 20);
        var h = Math.Clamp((int)cfg.Height, 120, work.Height - 20);
        var x = Math.Clamp((int)(cfg.X ?? (work.X + work.Width - w - 32)), work.X, work.X + work.Width - w);
        var y = Math.Clamp((int)(cfg.Y ?? (work.Y + 48)), work.Y, work.Y + work.Height - h);
        AppWindow.MoveAndResize(new RectInt32(x, y, w, h));
    }

    private void SaveCurrentBounds()
    {
        var pos = AppWindow.Position;
        var sz = AppWindow.Size;
        _cfg.X = pos.X; _cfg.Y = pos.Y; _cfg.Width = sz.Width; _cfg.Height = sz.Height;
        _state.Preferences.Save();
    }

    public void Render(PulseWidgetSnapshot snap)
    {
        var kind = PulseWidgetKindExtensions.Parse(_cfg.KindId);
        var now = DateTimeOffset.Now;
        var isDark = _frame.ActualTheme != ElementTheme.Light;
        _host.Content = kind switch
        {
            PulseWidgetKind.Summary => BuildSummary(snap, now),
            PulseWidgetKind.Quotas => BuildQuotas(snap, false, now),
            PulseWidgetKind.AntigravityQuotas => BuildQuotas(snap, true, now),
            PulseWidgetKind.DailyModels => BuildModels(snap, true),
            PulseWidgetKind.TopModels => BuildModels(snap, false),
            PulseWidgetKind.Heatmap => BuildHeatmap(snap, isDark),
            _ => BuildSummary(snap, now)
        };
    }

    private UIElement BuildSummary(PulseWidgetSnapshot s, DateTimeOffset now)
    {
        var today = s.IsCurrentDay(now) ? s.TodayTotalTokens : 0;
        var stack = new StackPanel { Spacing = 4, VerticalAlignment = VerticalAlignment.Center };
        stack.Children.Add(new TextBlock { Text = "今日用量", FontSize = 11, FontWeight = FontWeights.SemiBold, Opacity = 0.65 });
        stack.Children.Add(new TextBlock { Text = today > 0 ? s.FormatTokens(today) : "—", FontSize = 32, FontWeight = FontWeights.Bold });
        var delta = s.TodayDeltaPercent.HasValue
            ? (Math.Round(s.TodayDeltaPercent.Value) == 0 ? "持平" : $"{(s.TodayDeltaPercent.Value > 0 ? "▲" : "▼")} {Math.Abs(Math.Round(s.TodayDeltaPercent.Value)):F0}% 较昨日")
            : "—";
        stack.Children.Add(new TextBlock { Text = $"{delta} · API {(today > 0 ? s.FormatCost(s.TodayEstimatedApiEquivalentUsd, s.TodayHasUnpricedUsage) : "—")}", FontSize = 11, Foreground = PulseColors.Brush(PulseColors.Emerald) });
        if (_cfg.Size != "small" && s.DailyTrend.Count >= 2)
        {
            stack.Children.Add(new PulseSparklineControl(s.DailyTrend.Select(p => (double)p.Tokens).ToList(), PulseColors.Sapphire) { Height = 36, Margin = new Thickness(0, 6, 0, 0) });
        }
        return stack;
    }

    private UIElement BuildQuotas(PulseWidgetSnapshot s, bool agOnly, DateTimeOffset now)
    {
        var stack = new StackPanel { Spacing = 7 };
        stack.Children.Add(new TextBlock { Text = agOnly ? "Antigravity 额度" : "实时配额", FontSize = 11, FontWeight = FontWeights.SemiBold, Opacity = 0.65 });
        var rows = s.Quotas
            .Where(q => !agOnly || q.ProviderId == "antigravity")
            .Where(q => q.ProviderId != "deepseek")
            .Take(_cfg.Size == "small" ? 2 : (_cfg.Size == "large" ? 8 : 4)).ToList();
        if (rows.Count == 0)
        {
            stack.Children.Add(new TextBlock { Text = "暂无实时配额数据", FontSize = 12, Opacity = 0.6 });
            return stack;
        }
        foreach (var q in rows)
        {
            var val = s.ShowRemainingMode ? q.RemainingPercent : q.UsedPercent;
            var cd = PulseDateHelpers.CompactCountdown(q.ResetsAt, now);
            var row = new StackPanel { Spacing = 3 };
            var hdr = new Grid();
            hdr.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            hdr.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            hdr.Children.Add(new TextBlock { Text = $"{(agOnly ? q.PoolName : q.ProviderName)} · {q.WindowLabel}", FontSize = 11, TextTrimming = TextTrimming.CharacterEllipsis });
            var rt = new TextBlock { Text = $"{(s.ShowRemainingMode ? "余" : "用")} {val:F0}%{(cd is not null ? $" · {cd}" : "")}", FontSize = 11, FontWeight = FontWeights.SemiBold };
            Grid.SetColumn(rt, 1);
            hdr.Children.Add(rt);
            row.Children.Add(hdr);
            row.Children.Add(new QuotaProgressTrack(val / 100.0, q.UsedPercent / 100.0, null, 5, s.ShowRemainingMode, q.IsAtRisk, q.IsStale));
            stack.Children.Add(row);
        }
        return stack;
    }

    private UIElement BuildModels(PulseWidgetSnapshot s, bool today)
    {
        var stack = new StackPanel { Spacing = 7 };
        stack.Children.Add(new TextBlock { Text = today ? "今日模型" : $"热门模型 · {s.TopModelsPeriodLabel}", FontSize = 11, FontWeight = FontWeights.SemiBold, Opacity = 0.65 });
        var list = (today ? s.TodayModels : s.TopModels).Take(_cfg.Size == "small" ? 3 : (_cfg.Size == "large" ? 6 : 4)).ToList();
        if (list.Count == 0)
        {
            stack.Children.Add(new TextBlock { Text = "暂无模型用量", FontSize = 12, Opacity = 0.6 });
            return stack;
        }
        for (var i = 0; i < list.Count; i++)
        {
            var m = list[i];
            var hdr = new Grid();
            hdr.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            hdr.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            hdr.Children.Add(new TextBlock { Text = m.Name, FontSize = 11, TextTrimming = TextTrimming.CharacterEllipsis });
            var rt = new TextBlock { Text = $"{s.FormatTokens(m.Tokens)} ({m.SharePercent:F0}%)", FontSize = 10, Opacity = 0.72 };
            Grid.SetColumn(rt, 1);
            hdr.Children.Add(rt);
            stack.Children.Add(hdr);
            stack.Children.Add(new ProgressBar { Value = Math.Clamp(m.SharePercent, 0, 100), Maximum = 100, Height = 4, Foreground = PulseColors.Brush(PulseColors.ChartPalette[i % PulseColors.ChartPalette.Length]) });
        }
        return stack;
    }

    private UIElement BuildHeatmap(PulseWidgetSnapshot s, bool isDark)
    {
        var grid = new Grid { RowSpacing = 8 };
        grid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        grid.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
        grid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });

        grid.Children.Add(new TextBlock { Text = $"活跃热力图 · 连续 {s.Heatmap.StreakDays} 天", FontSize = 11, FontWeight = FontWeights.SemiBold, Opacity = 0.72 });
        var weeks = s.Heatmap.Weeks.TakeLast(_cfg.Size == "large" ? 28 : 24).ToList();
        var hm = new PulseHeatmapGridControl(weeks, isDark: isDark);
        Grid.SetRow(hm, 1);
        grid.Children.Add(hm);

        var foot = new TextBlock { Text = $"{s.FormatTokens(s.AllTimeTokens > 0 ? s.AllTimeTokens : s.Last30dTokens)} 总计 · {s.Heatmap.ActiveDays} 活跃天", FontSize = 11, Opacity = 0.7 };
        Grid.SetRow(foot, 2);
        grid.Children.Add(foot);
        return grid;
    }

    [DllImport("user32.dll")] private static extern bool ReleaseCapture();
    [DllImport("user32.dll")] private static extern IntPtr SendMessage(IntPtr hWnd, uint msg, IntPtr wParam, IntPtr lParam);
    [DllImport("user32.dll", EntryPoint = "GetWindowLongPtrW")] private static extern IntPtr GetWindowLongPtr(IntPtr hWnd, int nIndex);
    [DllImport("user32.dll", EntryPoint = "SetWindowLongPtrW")] private static extern IntPtr SetWindowLongPtr(IntPtr hWnd, int nIndex, IntPtr dwNewLong);
}
