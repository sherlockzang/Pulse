using System.Runtime.InteropServices;
using Microsoft.UI;
using Microsoft.UI.Composition.SystemBackdrops;
using Microsoft.UI.Dispatching;
using Microsoft.UI.Text;
using Microsoft.UI.Windowing;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Pulse.Core.Domain;
using Pulse.Core.Localization;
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
/// Auto-hides while fullscreen apps/games/presentations are active (via SHQueryUserNotificationState).
/// Shares the main process's PulseWidgetSnapshot cache (zero duplicate log scans/API calls).
/// </summary>
public sealed class FloatingWidgetManager : IDisposable
{
    private readonly PulseAppState _state;
    private readonly Action<string> _openDeepLink;
    private readonly DispatcherQueue _dispatcher;
    private readonly Dictionary<string, FloatingWidgetWindow> _windows = new(StringComparer.Ordinal);
    private DispatcherTimer? _fullscreenTimer;
    private bool _hiddenForFullscreen;

    public FloatingWidgetManager(PulseAppState state, Action<string> openDeepLink, DispatcherQueue dispatcher)
    {
        _state = state;
        _openDeepLink = openDeepLink;
        _dispatcher = dispatcher;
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
        var spawnIndex = 0;
        foreach (var cfg in _state.Preferences.FloatingWidgets.Where(w => w.Enabled))
        {
            enabledIds.Add(cfg.KindId);
            if (_windows.TryGetValue(cfg.KindId, out var existing))
            {
                existing.ApplyTheme();
                existing.ApplyConfig(cfg, spawnIndex);
                existing.Render(_state.LatestWidgetSnapshot);
            }
            else
            {
                var idx = spawnIndex;
                var win = new FloatingWidgetWindow(cfg, _state, _openDeepLink, idx, () =>
                {
                    cfg.Enabled = false;
                    _state.SavePreferences();
                    SyncWithPreferences();
                });
                win.Closed += (_, _) =>
                {
                    if (_windows.Remove(cfg.KindId) && _windows.Count == 0)
                        StopFullscreenWatcher();
                };
                _windows[cfg.KindId] = win;
                win.Render(_state.LatestWidgetSnapshot);
                if (!_hiddenForFullscreen) win.Activate();
            }
            spawnIndex++;
        }

        foreach (var id in _windows.Keys.Where(k => !enabledIds.Contains(k)).ToList())
        {
            var old = _windows[id];
            _windows.Remove(id);
            try { old.Close(); } catch { }
        }

        if (_windows.Count > 0) StartFullscreenWatcher();
        else StopFullscreenWatcher();
    }

    public int ActiveWindowCount => _windows.Count;

    public void ApplyTheme()
    {
        foreach (var w in _windows.Values.ToList())
        {
            w.ApplyTheme();
            w.Render(_state.LatestWidgetSnapshot);
        }
    }

    public void ApplyLanguage()
    {
        foreach (var w in _windows.Values.ToList())
        {
            w.ApplyLanguage();
        }
    }

    private void OnSnapshotUpdated(PulseWidgetSnapshot snap)
    {
        // Always marshal onto the UI thread BEFORE inspecting _windows to avoid cross-thread races
        _dispatcher.TryEnqueue(() =>
        {
            if (_windows.Count == 0) return;
            foreach (var win in _windows.Values.ToList())
            {
                try { win.Render(snap); } catch { }
            }
        });
    }

    private void StartFullscreenWatcher()
    {
        if (_fullscreenTimer is not null) return;
        _fullscreenTimer = new DispatcherTimer { Interval = TimeSpan.FromSeconds(3) };
        _fullscreenTimer.Tick += (_, _) => CheckFullscreenState();
        _fullscreenTimer.Start();
    }

    private void StopFullscreenWatcher()
    {
        _fullscreenTimer?.Stop();
        _fullscreenTimer = null;
        _hiddenForFullscreen = false;
    }

    private void CheckFullscreenState()
    {
        if (_windows.Count == 0) return;
        try
        {
            if (SHQueryUserNotificationState(out var qstate) != 0) return;
            // 2 = QUNS_BUSY, 3 = QUNS_RUNNING_D3D_FULL_SCREEN, 4 = QUNS_PRESENTATION_MODE
            var shouldHide = qstate is 2 or 3 or 4;
            if (shouldHide == _hiddenForFullscreen) return;
            _hiddenForFullscreen = shouldHide;
            foreach (var w in _windows.Values.ToList())
            {
                if (shouldHide) w.AppWindow.Hide();
                else w.AppWindow.Show();
            }
        }
        catch { }
    }

    public void CloseAll()
    {
        StopFullscreenWatcher();
        foreach (var w in _windows.Values.ToList())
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

    [DllImport("shell32.dll")]
    private static extern int SHQueryUserNotificationState(out int pquns);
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
    private bool _applyingBounds;
    private bool _isClosed;
    private double _lastScale = 1.0;
    private readonly DispatcherTimer _boundsSaveTimer = new() { Interval = TimeSpan.FromMilliseconds(250) };

    public FloatingWidgetWindow(FloatingWidgetConfig cfg, PulseAppState state, Action<string> openDeepLink, int spawnIndex, Action onHide)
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
        // Transparent background ensures hit-testing across empty space (drag / double-tap / context menu)
        _frame.Background = new SolidColorBrush(Colors.Transparent);
        _frame.Child = _host;
        _frame.Opacity = Math.Clamp(cfg.Opacity, 0.4, 1.0);

        // Native borderless drag when unlocked (only after pointer actually moves past drag threshold so DoubleTapped still fires!)
        PointInt32? pressStartScreen = null;
        _frame.PointerPressed += (_, e) =>
        {
            var pt = e.GetCurrentPoint(_frame);
            if (!pt.Properties.IsLeftButtonPressed || _cfg.Locked) return;
            GetCursorPos(out var sp);
            pressStartScreen = new PointInt32(sp.X, sp.Y);
        };
        _frame.PointerMoved += (_, e) =>
        {
            if (pressStartScreen is null || _cfg.Locked) return;
            var pt = e.GetCurrentPoint(_frame);
            if (!pt.Properties.IsLeftButtonPressed) { pressStartScreen = null; return; }
            GetCursorPos(out var sp);
            if (Math.Abs(sp.X - pressStartScreen.Value.X) >= 5 || Math.Abs(sp.Y - pressStartScreen.Value.Y) >= 5)
            {
                pressStartScreen = null;
                ReleaseCapture();
                SendMessage(_hwnd, 0x00A1 /* WM_NCLBUTTONDOWN */, new IntPtr(2) /* HTCAPTION */, IntPtr.Zero);
                SaveCurrentBounds();
            }
        };
        _frame.PointerReleased += (_, _) => pressStartScreen = null;

        _frame.DoubleTapped += (_, _) => _openDeepLink(kind.DeepLink(_state.LatestWidgetSnapshot.TopModelsPeriodLabel));
        _frame.ContextFlyout = BuildContextMenu(kind);

        _boundsSaveTimer.Tick += (_, _) =>
        {
            _boundsSaveTimer.Stop();
            SaveCurrentBoundsNow();
        };
        Closed += (_, _) =>
        {
            _isClosed = true;
            _boundsSaveTimer.Stop();
            _host.Content = null;
            SystemBackdrop = null;
            Content = null;
        };
        AppWindow.Changed += (_, args) =>
        {
            if (!_isClosed && !_applyingBounds && (args.DidPositionChange || args.DidSizeChange))
            {
                _boundsSaveTimer.Stop();
                _boundsSaveTimer.Start();
            }
        };

        Content = _frame;
        ApplyTheme();
        ApplyConfig(cfg, spawnIndex);
    }

    public void ApplyTheme()
    {
        var theme = _state.Preferences.AppearanceEnum switch
        {
            AppAppearanceMode.Light => ElementTheme.Light,
            AppAppearanceMode.Dark => ElementTheme.Dark,
            _ => ElementTheme.Default
        };
        _frame.RequestedTheme = theme;
        var isDark = _state.Preferences.AppearanceEnum switch
        {
            AppAppearanceMode.Light => false,
            AppAppearanceMode.Dark => true,
            _ => Application.Current.RequestedTheme == ApplicationTheme.Dark
        };
        _frame.BorderBrush = new SolidColorBrush(isDark ? Color.FromArgb(55, 255, 255, 255) : Color.FromArgb(45, 0, 0, 0));
    }

    public void ApplyLanguage()
    {
        if (_isClosed) return;
        var kind = PulseWidgetKindExtensions.Parse(_cfg.KindId);
        Title = $"Pulse · {kind.DisplayName()}";
        _frame.ContextFlyout = BuildContextMenu(kind);
        Render(_state.LatestWidgetSnapshot);
    }

    private MenuFlyout BuildContextMenu(PulseWidgetKind kind)
    {
        var menu = new MenuFlyout();
        foreach (var (lbl, sz, w, h) in new[] { (PulseLocalization.L("小尺寸"), "small", 190, 165), (PulseLocalization.L("中尺寸"), "medium", 340, 190), (PulseLocalization.L("大尺寸"), "large", 380, 320) })
        {
            var mi = new MenuFlyoutItem { Text = lbl };
            mi.Click += (_, _) =>
            {
                _cfg.Size = sz; _cfg.Width = w; _cfg.Height = h;
                _state.SavePreferences();
                ApplyConfig(_cfg, 0);
                Render(_state.LatestWidgetSnapshot);
            };
            menu.Items.Add(mi);
        }
        menu.Items.Add(new MenuFlyoutSeparator());
        var lockItem = new ToggleMenuFlyoutItem { Text = PulseLocalization.L("锁定位置与大小"), IsChecked = _cfg.Locked };
        lockItem.Click += (_, _) =>
        {
            _cfg.Locked = lockItem.IsChecked;
            if (AppWindow.Presenter is OverlappedPresenter op) op.IsResizable = !_cfg.Locked;
            _state.SavePreferences();
        };
        menu.Items.Add(lockItem);

        var opSub = new MenuFlyoutSubItem { Text = PulseLocalization.L("透明度") };
        foreach (var op in new[] { 1.0, 0.9, 0.75, 0.6, 0.45 })
        {
            var oi = new MenuFlyoutItem { Text = $"{op * 100:F0}%" };
            oi.Click += (_, _) => { _cfg.Opacity = op; _frame.Opacity = op; _state.SavePreferences(); };
            opSub.Items.Add(oi);
        }
        menu.Items.Add(opSub);

        menu.Items.Add(new MenuFlyoutSeparator());
        var openItem = new MenuFlyoutItem { Text = PulseLocalization.L("打开主界面") };
        openItem.Click += (_, _) => _openDeepLink(kind.DeepLink(_state.LatestWidgetSnapshot.TopModelsPeriodLabel));
        var hideItem = new MenuFlyoutItem { Text = PulseLocalization.L("隐藏此组件") };
        hideItem.Click += (_, _) => _onHide();
        menu.Items.Add(openItem); menu.Items.Add(hideItem);
        return menu;
    }

    public void ApplyConfig(FloatingWidgetConfig cfg, int spawnIndex)
    {
        _applyingBounds = true;
        try
        {
            _frame.Opacity = Math.Clamp(cfg.Opacity, 0.4, 1.0);
            if (AppWindow.Presenter is OverlappedPresenter op) op.IsResizable = !cfg.Locked;

            var ptProbe = new PointInt32((int)(cfg.X ?? 60), (int)(cfg.Y ?? 60));
            var work = DisplayArea.GetFromPoint(ptProbe, DisplayAreaFallback.Primary).WorkArea;
            _lastScale = GetMonitorScale(ptProbe.X, ptProbe.Y);

            // Convert DIP dimensions in config to physical pixels for AppWindow.MoveAndResize
            var w = Math.Clamp((int)Math.Round(cfg.Width * _lastScale), (int)(160 * _lastScale), Math.Max(160, work.Width - 20));
            var h = Math.Clamp((int)Math.Round(cfg.Height * _lastScale), (int)(120 * _lastScale), Math.Max(120, work.Height - 20));
            var defaultX = work.X + work.Width - w - (int)(32 * _lastScale) - (spawnIndex % 3) * (int)(28 * _lastScale);
            var defaultY = work.Y + (int)(48 * _lastScale) + (spawnIndex % 6) * (int)(36 * _lastScale);
            var x = Math.Clamp((int)(cfg.X ?? defaultX), work.X, Math.Max(work.X, work.X + work.Width - w));
            var y = Math.Clamp((int)(cfg.Y ?? defaultY), work.Y, Math.Max(work.Y, work.Y + work.Height - h));
            AppWindow.MoveAndResize(new RectInt32(x, y, w, h));
        }
        finally
        {
            _applyingBounds = false;
        }
    }

    private void SaveCurrentBounds()
    {
        _boundsSaveTimer.Stop();
        _boundsSaveTimer.Start();
    }

    private void SaveCurrentBoundsNow()
    {
        if (_isClosed) return;
        try
        {
            var pos = AppWindow.Position;
            var sz = AppWindow.Size;
            var scale = Math.Max(1.0, _lastScale);
            _cfg.X = pos.X;
            _cfg.Y = pos.Y;
            _cfg.Width = Math.Round(sz.Width / scale);
            _cfg.Height = Math.Round(sz.Height / scale);
            _state.Preferences.Save();
        }
        catch { }
    }

    private static double GetMonitorScale(int x, int y)
    {
        try
        {
            var hMon = MonitorFromPoint(new POINT { X = x, Y = y }, 2);
            if (hMon != IntPtr.Zero && GetDpiForMonitor(hMon, 0, out var dpiX, out _) == 0 && dpiX > 0)
                return Math.Max(1.0, dpiX / 96.0);
        }
        catch { }
        return 1.0;
    }

    public void Render(PulseWidgetSnapshot snap)
    {
        if (_isClosed) return;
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
        stack.Children.Add(new TextBlock { Text = PulseLocalization.L("今日用量"), FontSize = 11, FontWeight = FontWeights.SemiBold, Opacity = 0.65 });
        stack.Children.Add(new TextBlock { Text = today > 0 ? s.FormatTokens(today) : "—", FontSize = 32, FontWeight = FontWeights.Bold });
        var delta = s.TodayDeltaPercent.HasValue
            ? (Math.Round(s.TodayDeltaPercent.Value) == 0 ? PulseLocalization.L("持平") : $"{(s.TodayDeltaPercent.Value > 0 ? "▲" : "▼")} {Math.Abs(Math.Round(s.TodayDeltaPercent.Value)):F0}% {PulseLocalization.L("较昨日")}")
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
        stack.Children.Add(new TextBlock { Text = agOnly ? PulseLocalization.L("Antigravity 额度") : PulseLocalization.L("实时配额"), FontSize = 11, FontWeight = FontWeights.SemiBold, Opacity = 0.65 });
        var rows = s.Quotas
            .Where(q => !agOnly || q.ProviderId == "antigravity")
            .Where(q => q.ProviderId != "deepseek")
            .Take(_cfg.Size == "small" ? 2 : (_cfg.Size == "large" ? 8 : 4)).ToList();
        if (rows.Count == 0)
        {
            stack.Children.Add(new TextBlock { Text = PulseLocalization.L("暂无实时配额数据"), FontSize = 12, Opacity = 0.6 });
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
            hdr.Children.Add(new TextBlock { Text = $"{(agOnly ? q.PoolName : q.ProviderName)} · {PulseLocalization.Display(q.WindowLabel)}", FontSize = 11, TextTrimming = TextTrimming.CharacterEllipsis });
            var rt = new TextBlock { Text = $"{(s.ShowRemainingMode ? PulseLocalization.L("余") : PulseLocalization.L("用"))} {val:F0}%{(cd is not null ? $" · {cd}" : "")}", FontSize = 11, FontWeight = FontWeights.SemiBold };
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
        stack.Children.Add(new TextBlock { Text = today ? PulseLocalization.L("今日模型") : $"{PulseLocalization.L("热门模型")} · {PulseLocalization.Display(s.TopModelsPeriodLabel)}", FontSize = 11, FontWeight = FontWeights.SemiBold, Opacity = 0.65 });
        var list = (today ? s.TodayModels : s.TopModels).Take(_cfg.Size == "small" ? 3 : (_cfg.Size == "large" ? 6 : 4)).ToList();
        if (list.Count == 0)
        {
            stack.Children.Add(new TextBlock { Text = PulseLocalization.L("暂无模型用量"), FontSize = 12, Opacity = 0.6 });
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

        grid.Children.Add(new TextBlock { Text = $"{PulseLocalization.L("活跃热力图")} · {PulseLocalization.L("连续")} {s.Heatmap.StreakDays} {PulseLocalization.L("天")}", FontSize = 11, FontWeight = FontWeights.SemiBold, Opacity = 0.72 });
        var weeks = s.Heatmap.Weeks.TakeLast(_cfg.Size == "large" ? 28 : 24).ToList();
        var hm = new PulseHeatmapGridControl(weeks, isDark: isDark);
        Grid.SetRow(hm, 1);
        grid.Children.Add(hm);

        var foot = new TextBlock { Text = $"{s.FormatTokens(s.AllTimeTokens > 0 ? s.AllTimeTokens : s.Last30dTokens)} {PulseLocalization.L("总计")} · {s.Heatmap.ActiveDays} {PulseLocalization.L("活跃天")}", FontSize = 11, Opacity = 0.7 };
        Grid.SetRow(foot, 2);
        grid.Children.Add(foot);
        return grid;
    }

    [StructLayout(LayoutKind.Sequential)] private struct POINT { public int X, Y; }
    [DllImport("user32.dll")] private static extern bool GetCursorPos(out POINT pt);
    [DllImport("user32.dll")] private static extern IntPtr MonitorFromPoint(POINT pt, uint dwFlags);
    [DllImport("shcore.dll")] private static extern int GetDpiForMonitor(IntPtr hmonitor, int dpiType, out uint dpiX, out uint dpiY);
    [DllImport("user32.dll")] private static extern bool ReleaseCapture();
    [DllImport("user32.dll")] private static extern IntPtr SendMessage(IntPtr hWnd, uint msg, IntPtr wParam, IntPtr lParam);
    [DllImport("user32.dll", EntryPoint = "GetWindowLongPtrW")] private static extern IntPtr GetWindowLongPtr(IntPtr hWnd, int nIndex);
    [DllImport("user32.dll", EntryPoint = "SetWindowLongPtrW")] private static extern IntPtr SetWindowLongPtr(IntPtr hWnd, int nIndex, IntPtr dwNewLong);
}
