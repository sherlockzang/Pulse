using System.Runtime.InteropServices;
using Microsoft.UI;
using Microsoft.UI.Composition.SystemBackdrops;
using Microsoft.UI.Windowing;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Shapes;
using Pulse.Core.Aggregation;
using Pulse.Core.Domain;
using Pulse.Core.Localization;
using Pulse.Windows.App.Controls;
using Pulse.Windows.App.State;
using Windows.ApplicationModel.DataTransfer;
using Windows.Graphics;
using Windows.System;
using Windows.UI;
using WinRT.Interop;

namespace Pulse.Windows.App.Tray;

/// <summary>
/// Borderless Acrylic tray quick-panel anchored near the cursor/taskbar on the active monitor.
/// Never opens the main Dashboard window unless the user clicks the corresponding entry.
/// Dismisses cleanly on Esc or deactivation.
/// </summary>
public sealed class QuickPanelWindow : Window
{
    private const int GwlExStyle = -20;
    private const int WsExToolWindow = 0x00000080;
    private const double PanelWidth = 400;
    public const double PanelMinHeight = 220;
    public const double PanelMaxHeight = 620;

    private readonly PulseAppState _state;
    private readonly Action<string, ProviderId?> _openDashboard;
    private readonly Action _openSettings;
    private readonly Func<bool> _isShuttingDown;
    private readonly StackPanel _cardsHost = new() { Spacing = 10 };
    private readonly ScrollViewer _cardsScroll;
    private readonly Border _frame;
    /// <summary>Holds the cards of a tab only while they are measured.</summary>
    private readonly StackPanel _sample = new();
    private readonly Border _serviceAlertBadge = new();
    private readonly TextBlock _serviceAlertText = new() { FontSize = 11, TextWrapping = TextWrapping.Wrap };
    private readonly TextBlock _statusText = new() { FontSize = 11, Opacity = 0.72 };
    private readonly TextBlock _todaySummaryText = new() { FontSize = 12, FontWeight = Microsoft.UI.Text.FontWeights.SemiBold };
    private readonly Button _modeQuotaBtn;
    private readonly Button _modeTodayBtn;
    private readonly Button _valRemBtn;
    private readonly Button _valUsedBtn;
    private readonly ToggleButton _pinBtn;
    private readonly Button _updatePill;
    private readonly Action _onStateChanged;
    private DateTimeOffset _lastDeactivatedUtc = DateTimeOffset.MinValue;
    private ProviderId? _expandedProvider;
    private bool _dirty = true;
    private bool _fitQueued;
    private POINT _anchor;

    public QuickPanelWindow(PulseAppState state, Action<string, ProviderId?> openDashboard, Action openSettings, Func<bool> isShuttingDown)
    {
        _state = state;
        _openDashboard = openDashboard;
        _openSettings = openSettings;
        _isShuttingDown = isShuttingDown;
        _onStateChanged = () =>
        {
            if (!AppWindow.IsVisible)
            {
                _dirty = true;
                return;
            }
            DispatcherQueue.TryEnqueue(Render);
        };

        Title = "Pulse Quick Panel";
        SystemBackdrop = new DesktopAcrylicBackdrop();

        // Hide from Alt+Tab / Win+Tab using WS_EX_TOOLWINDOW
        var hwnd = WindowNative.GetWindowHandle(this);
        var exStyle = GetWindowLongPtr(hwnd, GwlExStyle).ToInt64();
        SetWindowLongPtr(hwnd, GwlExStyle, new IntPtr(exStyle | WsExToolWindow));

        if (AppWindow.Presenter is OverlappedPresenter p)
        {
            p.SetBorderAndTitleBar(false, false);
            p.IsResizable = false;
            p.IsMaximizable = false;
            p.IsMinimizable = false;
            p.IsAlwaysOnTop = true;
        }
        AppWindow.IsShownInSwitchers = false;

        // Build UI faithfully mirroring macOS v2.6.2 PopoverView
        var root = new Grid
        {
            Padding = new Thickness(14),
            RowSpacing = 10,
            Background = new SolidColorBrush(Colors.Transparent)
        };
        root.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto }); // Header
        root.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto }); // Service alert banner
        root.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) }); // Cards
        root.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto }); // Footer

        // Esc closes immediately via KeyboardAccelerator (works regardless of child focus)
        var escAccel = new KeyboardAccelerator { Key = VirtualKey.Escape };
        escAccel.Invoked += (_, e) => { HidePanel(); e.Handled = true; };
        root.KeyboardAccelerators.Add(escAccel);
        root.KeyDown += (_, e) =>
        {
            if (e.Key == VirtualKey.Escape)
            {
                HidePanel();
                e.Handled = true;
            }
        };

        // Header
        var header = new Grid { ColumnSpacing = 8 };
        header.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        header.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        header.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        header.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

        var modeGroup = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 2 };
        _modeQuotaBtn = MakeSegmentButton("额度", () => SwitchTab(false));
        _modeTodayBtn = MakeSegmentButton("今日用量", () => SwitchTab(true));
        modeGroup.Children.Add(_modeQuotaBtn);
        modeGroup.Children.Add(_modeTodayBtn);
        header.Children.Add(new Border { CornerRadius = new CornerRadius(7), Padding = new Thickness(2), Background = new SolidColorBrush(Color.FromArgb(26, 128, 128, 128)), Child = modeGroup });

        var valGroup = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 2 };
        _valRemBtn = MakeSegmentButton("剩余", () => { _state.Preferences.ShowRemainingMode = true; _state.SavePreferences(); Render(); });
        _valUsedBtn = MakeSegmentButton("已用", () => { _state.Preferences.ShowRemainingMode = false; _state.SavePreferences(); Render(); });
        valGroup.Children.Add(_valRemBtn);
        valGroup.Children.Add(_valUsedBtn);
        var valWrap = new Border { CornerRadius = new CornerRadius(7), Padding = new Thickness(2), Background = new SolidColorBrush(Color.FromArgb(26, 128, 128, 128)), Child = valGroup };
        Grid.SetColumn(valWrap, 2);
        header.Children.Add(valWrap);

        _pinBtn = new ToggleButton
        {
            Content = new FontIcon { Glyph = "\uE718", FontSize = 13 },
            IsChecked = _state.Preferences.QuickPanelPinnedOnly,
            Padding = new Thickness(7, 5, 7, 5)
        };
        ToolTipService.SetToolTip(_pinBtn, "仅显示常显工具");
        _pinBtn.Click += (_, _) => { _state.Preferences.QuickPanelPinnedOnly = _pinBtn.IsChecked == true; _state.SavePreferences(); Render(); };
        Grid.SetColumn(_pinBtn, 3);
        header.Children.Add(_pinBtn);
        root.Children.Add(header);

        // Service outage alert badge (mounted between header and cards)
        _serviceAlertBadge.CornerRadius = new CornerRadius(8);
        _serviceAlertBadge.Padding = new Thickness(10, 6, 10, 6);
        _serviceAlertBadge.Background = new SolidColorBrush(Color.FromArgb(40, 239, 68, 68));
        _serviceAlertBadge.BorderBrush = new SolidColorBrush(Color.FromArgb(110, 239, 68, 68));
        _serviceAlertBadge.BorderThickness = new Thickness(1);
        _serviceAlertBadge.Visibility = Visibility.Collapsed;
        _serviceAlertBadge.Child = _serviceAlertText;
        Grid.SetRow(_serviceAlertBadge, 1);
        root.Children.Add(_serviceAlertBadge);

        // Cards scroll area
        _cardsScroll = new ScrollViewer
        {
            Content = _cardsHost,
            VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
            MaxHeight = 560
        };
        Grid.SetRow(_cardsScroll, 2);
        root.Children.Add(_cardsScroll);
        var sampleHost = new Canvas { Opacity = 0, IsHitTestVisible = false, Children = { _sample } };
        Grid.SetRow(sampleHost, 2);
        root.Children.Add(sampleHost);

        // Footer
        var footer = new Grid { ColumnSpacing = 8, Padding = new Thickness(2, 6, 2, 0) };
        footer.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        footer.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        footer.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

        var footLeft = new StackPanel { Spacing = 2 };
        footLeft.Children.Add(_statusText);
        var todayBtn = new Button
        {
            Content = _todaySummaryText,
            Padding = new Thickness(0),
            Background = new SolidColorBrush(Colors.Transparent),
            BorderThickness = new Thickness(0)
        };
        todayBtn.Click += (_, _) => SwitchTab(!_state.Preferences.QuickPanelTodayMode);
        footLeft.Children.Add(todayBtn);
        footer.Children.Add(footLeft);

        _updatePill = new Button
        {
            Content = "发现更新",
            FontSize = 11,
            Visibility = Visibility.Collapsed,
            Background = PulseColors.Brush(PulseColors.Sapphire),
            Foreground = new SolidColorBrush(Colors.White)
        };
        _updatePill.Click += (_, _) => { HidePanel(); _openSettings(); };
        Grid.SetColumn(_updatePill, 1);
        footer.Children.Add(_updatePill);

        var actions = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 4 };
        var dashBtn = new Button { Content = new FontIcon { Glyph = "\uE9D2", FontSize = 14 }, Padding = new Thickness(8, 6, 8, 6) };
        ToolTipService.SetToolTip(dashBtn, "打开主窗口总览 (Ctrl+0)");
        dashBtn.Click += (_, _) => { HidePanel(); _openDashboard("overview", null); };

        var refreshBtn = new Button { Content = new FontIcon { Glyph = "\uE72C", FontSize = 14 }, Padding = new Thickness(8, 6, 8, 6) };
        ToolTipService.SetToolTip(refreshBtn, "立即刷新 (Ctrl+R)");
        refreshBtn.Click += (_, _) => _ = _state.RefreshAllAsync(force: true);

        var settingsBtn = new Button { Content = new FontIcon { Glyph = "\uE713", FontSize = 14 }, Padding = new Thickness(8, 6, 8, 6) };
        ToolTipService.SetToolTip(settingsBtn, "设置 (Ctrl+,)");
        settingsBtn.Click += (_, _) => { HidePanel(); _openSettings(); };

        actions.Children.Add(dashBtn);
        actions.Children.Add(refreshBtn);
        actions.Children.Add(settingsBtn);
        Grid.SetColumn(actions, 2);
        footer.Children.Add(actions);

        Grid.SetRow(footer, 3);
        root.Children.Add(footer);

        _frame = new Border
        {
            CornerRadius = new CornerRadius(12),
            BorderThickness = new Thickness(1),
            BorderBrush = ResolveBrush("SurfaceStrokeColorFlyoutBrush", Color.FromArgb(64, 128, 128, 128)),
            Child = root
        };
        Content = _frame;

        Activated += (_, e) =>
        {
            if (e.WindowActivationState == WindowActivationState.Deactivated)
            {
                _lastDeactivatedUtc = DateTimeOffset.UtcNow;
                HidePanel();
            }
        };

        // Never destroy anchor QuickPanelWindow on Alt+F4 unless the app is shutting down
        AppWindow.Closing += (_, args) =>
        {
            if (!_isShuttingDown())
            {
                args.Cancel = true;
                HidePanel();
            }
        };

        _state.StateChanged += _onStateChanged;
        Closed += (_, _) => _state.StateChanged -= _onStateChanged;
        ApplyTheme();
        Render();
    }

    public void ApplyTheme()
    {
        if (Content is FrameworkElement fe)
        {
            fe.RequestedTheme = _state.Preferences.AppearanceEnum switch
            {
                AppAppearanceMode.Light => ElementTheme.Light,
                AppAppearanceMode.Dark => ElementTheme.Dark,
                _ => ElementTheme.Default
            };
        }
        if (AppWindow.IsVisible) Render();
        else _dirty = true;
    }

    public void ApplyLanguage()
    {
        _modeQuotaBtn.Content = PulseLocalization.L("额度");
        _modeTodayBtn.Content = PulseLocalization.L("今日用量");
        _valRemBtn.Content = PulseLocalization.L("剩余");
        _valUsedBtn.Content = PulseLocalization.L("已用");
        ToolTipService.SetToolTip(_pinBtn, PulseLocalization.L("仅显示常显工具"));
        if (AppWindow.IsVisible) Render();
        else _dirty = true;
    }

    public void RenderForTest() => Render();
    public void SwitchTabForTest(bool todayMode) => SwitchTab(todayMode);

    public void ToggleNearCursor()
    {
        if (AppWindow.IsVisible)
        {
            HidePanel();
            return;
        }
        // Prevent taskbar click-to-dismiss bounce (deactivation fires ~20ms before WM_LBUTTONUP)
        if ((DateTimeOffset.UtcNow - _lastDeactivatedUtc).TotalMilliseconds < 250)
            return;

        ApplyTheme();
        if (_dirty || !AppWindow.IsVisible)
        {
            Render();
            _dirty = false;
        }

        GetCursorPos(out _anchor);
        Fit();
        AppWindow.Show();
        SetForegroundWindow(WindowNative.GetWindowHandle(this));
        Activate();
        QueueFit(); // The first time, the controls get their final size only once they are on screen.
    }

    /// <summary>Makes the panel as tall as its cards. The bottom edge stays next to the taskbar.</summary>
    private void Fit()
    {
        var work = DisplayArea.GetFromPoint(new PointInt32(_anchor.X, _anchor.Y), DisplayAreaFallback.Primary).WorkArea;
        var scale = GetMonitorScaleAtPoint(_anchor);
        var widthPx = Math.Min((int)(PanelWidth * scale), Math.Max(200, work.Width - 16));
        var border = Math.Max(0, AppWindow.Size.Height - AppWindow.ClientSize.Height);
        var heightPx = Math.Min((int)Math.Ceiling(MeasureHeight(widthPx / scale) * scale) + border, Math.Max(240, work.Height - 24));

        var maxX = Math.Max(work.X + 8, work.X + work.Width - widthPx - 8);
        var maxY = Math.Max(work.Y + 8, work.Y + work.Height - heightPx - 8);
        var x = Math.Clamp(_anchor.X - widthPx / 2, work.X + 8, maxX);
        var y = Math.Clamp(work.Y + work.Height - heightPx - 10, work.Y + 8, maxY);

        if (AppWindow.Position.X == x && AppWindow.Position.Y == y && AppWindow.Size.Width == widthPx && AppWindow.Size.Height == heightPx) return;
        AppWindow.MoveAndResize(new RectInt32(x, y, widthPx, heightPx));
    }

    /// <summary>A refresh can add or remove lines while the panel is open. One pass covers all changes made until it runs.</summary>
    private void QueueFit()
    {
        if (_fitQueued) return;
        _fitQueued = DispatcherQueue.TryEnqueue(Microsoft.UI.Dispatching.DispatcherQueuePriority.Low, () =>
        {
            _fitQueued = false;
            if (AppWindow.IsVisible) Fit();
        });
    }

    private double MeasureHeight(double width)
    {
        _frame.Measure(new global::Windows.Foundation.Size(width, double.PositiveInfinity));
        var chrome = _frame.DesiredSize.Height - _cardsScroll.DesiredSize.Height;
        _frame.InvalidateMeasure(); // The next layout pass uses the real size of the window again.
        return Math.Clamp(Math.Ceiling(chrome + MeasureCards(width)), PanelMinHeight, PanelMaxHeight);
    }

    /// <summary>The height of the taller tab with every card collapsed, so that switching tabs does not move the buttons.</summary>
    private double MeasureCards(double width)
    {
        var expanded = _expandedProvider;
        _expandedProvider = null;
        try
        {
            var tallest = 0.0;
            foreach (var todayMode in new[] { false, true })
            {
                FillCards(_sample, todayMode);
                _sample.Measure(new global::Windows.Foundation.Size(width - 30, double.PositiveInfinity)); // Padding and border of the panel
                tallest = Math.Max(tallest, _sample.DesiredSize.Height);
            }
            return tallest;
        }
        finally
        {
            _sample.Children.Clear();
            _expandedProvider = expanded;
        }
    }

    public bool IsOpenForTest => AppWindow.IsVisible;

    /// <summary>Whether the content has the size of the window. Only reads, so it cannot hide a layout that never catches up.</summary>
    public bool IsLaidOutForTest => Math.Abs(_frame.ActualHeight - AppWindow.ClientSize.Height / GetMonitorScaleAtPoint(_anchor)) <= 1.5;

    /// <summary>The height of the panel, of the room for the cards and of the cards of the taller tab.</summary>
    public (double Panel, double Room, double Cards) HeightsForTest() =>
        (_frame.ActualHeight, ((Grid)_frame.Child).RowDefinitions[2].ActualHeight, MeasureCards(_frame.ActualWidth));

    private void SwitchTab(bool todayMode)
    {
        if (_state.Preferences.QuickPanelTodayMode == todayMode && _expandedProvider is null) return;
        _state.Preferences.QuickPanelTodayMode = todayMode;
        _expandedProvider = null;
        _state.SavePreferences();
        Render();
        _cardsScroll.ChangeView(null, 0, null, disableAnimation: true);
    }

    private static double GetMonitorScaleAtPoint(POINT pt)
    {
        try
        {
            var hMon = MonitorFromPoint(pt, 2 /* MONITOR_DEFAULTTONEAREST */);
            if (hMon != IntPtr.Zero && GetDpiForMonitor(hMon, 0 /* MDT_EFFECTIVE_DPI */, out var dpiX, out _) == 0 && dpiX > 0)
                return Math.Max(1.0, dpiX / 96.0);
        }
        catch { }
        return 1.0;
    }

    public void HidePanel() => AppWindow.Hide();

    private void Render()
    {
        var todayMode = _state.Preferences.QuickPanelTodayMode;
        var showRem = _state.Preferences.ShowRemainingMode;
        var pinnedOnly = _state.Preferences.QuickPanelPinnedOnly;
        var now = DateTimeOffset.Now;

        HighlightSeg(_modeQuotaBtn, !todayMode);
        HighlightSeg(_modeTodayBtn, todayMode);
        HighlightSeg(_valRemBtn, showRem);
        HighlightSeg(_valUsedBtn, !showRem);
        _valRemBtn.IsEnabled = !todayMode;
        _valUsedBtn.IsEnabled = !todayMode;
        _pinBtn.IsChecked = pinnedOnly;

        // Show upstream service outage badge or local log read warnings
        var alertParts = new List<string>();
        var incidents = _state.ServiceStatuses
            .Where(s => s.Status is "degraded" or "outage")
            .ToList();
        if (incidents.Count > 0)
            alertParts.Add(string.Join(" · ", incidents.Select(i => $"{i.Name} ({PulseLocalization.Display(i.Detail)})")));
        if (!_state.UsageIssues.IsEmpty)
            alertParts.AddRange(_state.UsageIssues.Values.Select(PulseLocalization.Display));
        if (alertParts.Count > 0)
        {
            _serviceAlertText.Text = string.Join(" · ", alertParts);
            _serviceAlertBadge.Visibility = Visibility.Visible;
        }
        else
        {
            _serviceAlertBadge.Visibility = Visibility.Collapsed;
        }

        _statusText.Text = _state.IsRefreshing ? "正在同步…" : $"检查于 {PulseDateHelpers.RelativeTimeLabel(_state.LastUpdatedAt, now)}";
        var cur = _state.Preferences.CurrencyEnum;
        var est = _state.TodaySummary.TotalTokens <= 0 ? "—"
            : (_state.TodaySummary.EstimatedApiEquivalentUsd <= 0 && _state.TodaySummary.HasUnpricedUsage ? "未定价"
                : (_state.TodaySummary.HasUnpricedUsage ? "≥ " : "") + PulseDateHelpers.FormatCurrency(_state.TodaySummary.EstimatedApiEquivalentUsd, cur, _state.ExchangeRates));
        _todaySummaryText.Text = $"今日 {PulseDateHelpers.FormatCompactTokens(_state.TodaySummary.TotalTokens, _state.Preferences.TokenUnitEnum)} · API {est}";

        if (!string.IsNullOrEmpty(_state.Updater.Status.AvailableVersion))
        {
            _updatePill.Content = $"更新 v{_state.Updater.Status.AvailableVersion}";
            _updatePill.Visibility = Visibility.Visible;
        }
        else _updatePill.Visibility = Visibility.Collapsed;

        FillCards(_cardsHost, todayMode);
        if (AppWindow.IsVisible) QueueFit();
    }

    private void FillCards(StackPanel host, bool todayMode)
    {
        var showRem = _state.Preferences.ShowRemainingMode;
        var pinnedOnly = _state.Preferences.QuickPanelPinnedOnly;
        var now = DateTimeOffset.Now;
        host.Spacing = _state.Preferences.TrayDensityEnum switch
        {
            TrayDisplayDensity.Minimal => 6,
            TrayDisplayDensity.Compact => 8,
            _ => 10
        };
        host.Children.Clear();
        var list = todayMode ? _state.TrackedUsageProviders : _state.TrackedQuotaProviders;
        if (pinnedOnly)
            list = list.Where(p => _state.Preferences.TrayVisibleProviders.Contains(p.ToIdString())).ToList();

        if (list.Count == 0)
        {
            host.Children.Add(new TextBlock
            {
                Text = pinnedOnly ? PulseLocalization.L("没有常显工具，点击右上角图钉切换全部") : (todayMode ? PulseLocalization.L("还没有追踪工具") : PulseLocalization.L("暂无订阅额度（切换至「今日用量」查看按量工具）")),
                FontSize = 12,
                Opacity = 0.65,
                Margin = new Thickness(8, 24, 8, 24),
                TextWrapping = TextWrapping.Wrap,
                HorizontalAlignment = HorizontalAlignment.Center
            });
            return;
        }

        foreach (var pid in list)
            host.Children.Add(BuildProviderCard(pid, todayMode, showRem, now));

        if (todayMode && _state.TodaySummary.TotalTokens > 0)
            host.Children.Insert(0, BuildTodayOverviewCard(now));
    }

    private Border BuildTodayOverviewCard(DateTimeOffset now)
    {
        var isDark = _state.Preferences.AppearanceEnum switch
        {
            AppAppearanceMode.Light => false,
            AppAppearanceMode.Dark => true,
            _ => Application.Current.RequestedTheme == ApplicationTheme.Dark
        };
        var cur = _state.Preferences.CurrencyEnum;
        var unit = _state.Preferences.TokenUnitEnum;
        var ts = _state.TodaySummary;
        var slots = new SeriesSlots(_state.ModelRanking, PulseColors.SeriesCount);

        var sp = new StackPanel { Spacing = 8 };
        var top = new Grid();
        top.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        top.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        top.Children.Add(new TextBlock { Text = PulseDateHelpers.FormatCompactTokens(ts.TotalTokens, unit), FontSize = 22, FontWeight = Microsoft.UI.Text.FontWeights.Bold });
        var costText = new TextBlock
        {
            Text = EstimateText.Label(ts.EstimatedApiEquivalentUsd, ts.HasUnpricedUsage ? 1 : 0, Math.Max(ts.TotalTokens, 2), cur, _state.ExchangeRates),
            FontSize = 14,
            FontWeight = Microsoft.UI.Text.FontWeights.SemiBold,
            Foreground = PulseColors.Brush(PulseColors.Emerald),
            VerticalAlignment = VerticalAlignment.Center
        };
        Grid.SetColumn(costText, 1);
        top.Children.Add(costText);
        sp.Children.Add(top);

        if (ts.ResolvedHourly.Count == 24)
        {
            var bars = Enumerable.Range(0, 24).Select(h =>
                (h.ToString(), h % 6 == 0 ? $"{h:D2}" : "", (double)ts.ResolvedHourly[h],
                 PulseColors.SeriesColor(0, isDark), $"{h:D2}:00 · {PulseDateHelpers.FormatCompactTokens(ts.ResolvedHourly[h], unit)}")).ToList();
            sp.Children.Add(new PulseBarChartControl(bars) { Height = 56 });
        }

        if (ts.ResolvedTopModels.Count > 0)
        {
            foreach (var m in ts.ResolvedTopModels.Take(3))
            {
                var row = new Grid { ColumnSpacing = 6 };
                row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                var dot = new Border { Width = 7, Height = 7, CornerRadius = new CornerRadius(3.5), Background = PulseColors.Brush(PulseColors.ForModel(m.ModelId, slots, isDark)), VerticalAlignment = VerticalAlignment.Center };
                var name = new TextBlock { Text = m.ModelId, FontSize = 11, TextTrimming = TextTrimming.CharacterEllipsis };
                var val = new TextBlock { Text = $"{PulseDateHelpers.FormatCompactTokens(m.TotalTokens, unit)} ({m.Share * 100:F0}%)", FontSize = 11, Opacity = 0.72 };
                Grid.SetColumn(name, 1); Grid.SetColumn(val, 2);
                row.Children.Add(dot); row.Children.Add(name); row.Children.Add(val);
                sp.Children.Add(row);
            }
        }

        return new Border
        {
            CornerRadius = new CornerRadius(12),
            Padding = new Thickness(12),
            Background = PulseColors.SurfaceCardBrush(isDark),
            BorderBrush = PulseColors.SurfaceStrokeBrush(isDark),
            BorderThickness = new Thickness(1),
            Child = sp
        };
    }

    private Border BuildProviderCard(ProviderId pid, bool todayMode, bool showRem, DateTimeOffset now)
    {
        var st = _state.QuotaStates[pid];
        var expanded = _expandedProvider == pid;
        var isDark = (Content as FrameworkElement)?.ActualTheme != ElementTheme.Light;
        var card = new Border
        {
            CornerRadius = new CornerRadius(12),
            Padding = new Thickness(12),
            Background = ResolveBrush("LayerFillColorDefaultBrush", isDark ? Color.FromArgb(28, 255, 255, 255) : Color.FromArgb(220, 255, 255, 255)),
            BorderBrush = expanded ? new SolidColorBrush(Color.FromArgb(110, 76, 141, 246)) : ResolveBrush("CardStrokeColorDefaultBrush", Color.FromArgb(45, 128, 128, 128)),
            BorderThickness = new Thickness(1)
        };
        var body = new StackPanel { Spacing = 8 };

        // Header row (Transparent background ensures empty space is hit-testable for tap/expand)
        var head = new Grid { ColumnSpacing = 8, Background = new SolidColorBrush(Colors.Transparent) };
        head.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        head.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        head.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        head.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

        head.Children.Add(ProviderIconFactory.Create(pid, 18, true));
        var titleStack = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6, VerticalAlignment = VerticalAlignment.Center };
        titleStack.Children.Add(new TextBlock { Text = pid.DisplayName(), FontSize = 13, FontWeight = Microsoft.UI.Text.FontWeights.SemiBold });
        var plan = st.Windows.FirstOrDefault(w => !string.IsNullOrEmpty(w.PlanName))?.PlanName
                   ?? (pid == ProviderId.DeepSeek ? "按量计费" : null);
        if (!string.IsNullOrEmpty(plan))
        {
            titleStack.Children.Add(new Border
            {
                CornerRadius = new CornerRadius(4),
                Padding = new Thickness(5, 1, 5, 1),
                Background = new SolidColorBrush(Color.FromArgb(36, 76, 141, 246)),
                Child = new TextBlock { Text = plan, FontSize = 10, Opacity = 0.88 }
            });
        }
        Grid.SetColumn(titleStack, 1);
        head.Children.Add(titleStack);

        var hiddenPools = pid == ProviderId.Antigravity
            ? _state.Preferences.SnapshotHiddenAgPools()
            : [];
        var visibleWindows = hiddenPools.Count == 0
            ? st.DisplayWindows
            : st.DisplayWindows.Where(w => !hiddenPools.Contains(w.PoolId, StringComparer.OrdinalIgnoreCase)).ToList();

        if (!todayMode && visibleWindows.Count > 0)
        {
            var cap = new TextBlock { Text = PulseDateHelpers.RelativeTimeLabel(visibleWindows[0].CapturedAt, now), FontSize = 10, Opacity = 0.55, VerticalAlignment = VerticalAlignment.Center };
            Grid.SetColumn(cap, 2);
            head.Children.Add(cap);
        }

        // Quick actions "..." flyout
        var moreBtn = new Button { Content = new FontIcon { Glyph = "\uE712", FontSize = 12 }, Padding = new Thickness(4, 2, 4, 2), Background = new SolidColorBrush(Colors.Transparent), BorderThickness = new Thickness(0) };
        var menu = new MenuFlyout();
        var miRef = new MenuFlyoutItem { Text = "单独刷新" };
        miRef.Click += (_, _) => _ = _state.RefreshProviderAsync(pid, true);
        var miOv = new MenuFlyoutItem { Text = "查看用量明细" };
        miOv.Click += (_, _) => { HidePanel(); _openDashboard("overview", pid); };
        var miSes = new MenuFlyoutItem { Text = "查看项目与会话" };
        miSes.Click += (_, _) => { HidePanel(); _openDashboard("sessions", pid); };
        var isPinned = _state.Preferences.TrayVisibleProviders.Contains(pid.ToIdString());
        var miPin = new MenuFlyoutItem { Text = isPinned ? "从托盘常显移除" : "加入托盘常显" };
        miPin.Click += (_, _) =>
        {
            if (isPinned) _state.Preferences.TrayVisibleProviders.Remove(pid.ToIdString());
            else _state.Preferences.TrayVisibleProviders.Add(pid.ToIdString());
            _state.SavePreferences();
        };
        menu.Items.Add(miRef); menu.Items.Add(miOv); menu.Items.Add(miSes); menu.Items.Add(new MenuFlyoutSeparator()); menu.Items.Add(miPin);
        moreBtn.Flyout = menu;
        Grid.SetColumn(moreBtn, 3);
        head.Children.Add(moreBtn);

        head.Tapped += (_, _) => { _expandedProvider = expanded ? null : pid; Render(); };
        body.Children.Add(head);

        if (todayMode)
        {
            body.Children.Add(BuildTodayUsageBody(pid));
        }
        else if (pid == ProviderId.Codex && _state.CodexAccounts.Accounts.Count > 1)
        {
            // v2.7.0 multi-account Codex quick list (click to pin/unpin display account — read-only!)
            foreach (var acct in _state.CodexAccounts.Accounts)
            {
                if (!_state.CodexAccountStates.TryGetValue(acct.Id, out var aState)) continue;
                var isPinnedAcct = string.Equals(_state.Preferences.CodexPinnedAccountId, acct.Id, StringComparison.OrdinalIgnoreCase);
                var isSelected = string.Equals(_state.SelectedCodexAccountId, acct.Id, StringComparison.OrdinalIgnoreCase);
                var aRow = new StackPanel { Spacing = 5, Padding = new Thickness(6), Background = new SolidColorBrush(isSelected ? Color.FromArgb(26, 76, 141, 246) : Colors.Transparent) };
                var aHead = new Grid { ColumnSpacing = 6 };
                aHead.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                aHead.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                var acctDisplay = _state.Preferences.ShowCodexAccountLabel()
                    ? acct.DisplayName(_state.Preferences.CodexAccountNotes)
                    : acct.ShortId;
                aHead.Children.Add(new TextBlock { Text = $"{acctDisplay}{(isPinnedAcct ? " 📌" : isSelected ? " · 当前" : "")}", FontSize = 11, FontWeight = Microsoft.UI.Text.FontWeights.SemiBold });
                var pinToggle = new Button { Content = isPinnedAcct ? "取消固定" : "固定", FontSize = 10, Padding = new Thickness(6, 1, 6, 1) };
                var acctId = acct.Id;
                pinToggle.Click += (_, _) => { _state.SelectCodexAccountPin(isPinnedAcct ? null : acctId); Render(); };
                Grid.SetColumn(pinToggle, 1);
                aHead.Children.Add(pinToggle);
                aRow.Children.Add(aHead);

                var wins = aState.DisplayWindows.Where(w => w.PoolId == "codex").ToList();
                if (wins.Count > 0)
                {
                    var wGrid = new Grid { ColumnSpacing = 10 };
                    for (var i = 0; i < wins.Count; i++)
                    {
                        wGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                        var t = BuildQuotaTile(pid, wins[i], showRem, now, aState.Health.Status == ProviderHealthStatus.Stale);
                        Grid.SetColumn(t, i);
                        wGrid.Children.Add(t);
                    }
                    aRow.Children.Add(wGrid);
                }
                else
                {
                    aRow.Children.Add(new TextBlock { Text = aState.Health.ErrorMessage ?? "等待同步", FontSize = 10, Opacity = 0.65 });
                }
                aRow.Children.Add(BuildCodexResetCardsRow(aState.ResetCardWindow, expanded, now));
                body.Children.Add(new Border { CornerRadius = new CornerRadius(8), BorderThickness = new Thickness(1), BorderBrush = new SolidColorBrush(Color.FromArgb(30, 128, 128, 128)), Child = aRow });
            }
        }
        else if (visibleWindows.Count > 0)
        {
            // Group into paired pool rows (Antigravity strictly Gemini -> Claude / GPT -> Argon!)
            // Chunk by 2 so pools with 3+ windows never silently drop extra windows.
            foreach (var group in visibleWindows.GroupBy(w => w.PoolId))
            {
                var wins = group.ToList();
                for (var offset = 0; offset < wins.Count; offset += 2)
                {
                    var row = new Grid { ColumnSpacing = 12 };
                    var cols = Math.Min(2, wins.Count - offset);
                    for (var i = 0; i < cols; i++)
                    {
                        row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                        var tile = BuildQuotaTile(pid, wins[offset + i], showRem, now, st.Health.Status == ProviderHealthStatus.Stale);
                        Grid.SetColumn(tile, i);
                        row.Children.Add(tile);
                    }
                    body.Children.Add(row);
                }
            }

            // Codex reset cards (read-only)
            if (pid == ProviderId.Codex)
            {
                body.Children.Add(BuildCodexResetCardsRow(st.ResetCardWindow, expanded, now));
            }
            // Claude stale snapshot age note + Settings shortcut
            if (pid == ProviderId.Claude && st.Health.Status == ProviderHealthStatus.Stale)
            {
                var staleRow = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
                var note = !string.IsNullOrWhiteSpace(st.Health.ErrorMessage)
                    ? st.Health.ErrorMessage
                    : PulseLocalization.L("上次快照已过期，点击设置检查 Claude 数据源");
                staleRow.Children.Add(new TextBlock { Text = note, FontSize = 10, Opacity = 0.72, TextWrapping = TextWrapping.Wrap, MaxWidth = 250, VerticalAlignment = VerticalAlignment.Center });
                var settingsLink = new Button { Content = PulseLocalization.L("设置"), FontSize = 10, Padding = new Thickness(6, 1, 6, 1) };
                settingsLink.Click += (_, _) => { HidePanel(); _openSettings(); };
                staleRow.Children.Add(settingsLink);
                body.Children.Add(staleRow);
            }
        }
        else
        {
            var errText = new TextBlock
            {
                Text = st.Health.ErrorMessage ?? PulseLocalization.L("未接入实时额度"),
                FontSize = 11,
                Opacity = 0.65,
                TextWrapping = TextWrapping.Wrap
            };
            body.Children.Add(errText);
            if (pid == ProviderId.Claude)
            {
                var settingsLink = new Button { Content = PulseLocalization.L("前往设置配置 Claude 数据源"), FontSize = 10, Padding = new Thickness(8, 2, 8, 2) };
                settingsLink.Click += (_, _) => { HidePanel(); _openSettings(); };
                body.Children.Add(settingsLink);
            }
        }

        // Inline expanded details
        if (expanded)
        {
            body.Children.Add(new Border { Height = 1, Background = new SolidColorBrush(Color.FromArgb(30, 128, 128, 128)) });
            var det = new StackPanel { Spacing = 6 };
            det.Children.Add(new TextBlock { Text = $"来源：{st.Health.SourceLabel}", FontSize = 11, Opacity = 0.72 });
            if (_state.Recent30dByProvider.TryGetValue(pid, out var rec))
                det.Children.Add(new TextBlock { Text = $"近 30 天：{PulseDateHelpers.FormatCompactTokens(rec.Tokens, _state.Preferences.TokenUnitEnum)} · {rec.Sessions} 会话", FontSize = 11, Opacity = 0.72 });

            var actionRow = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
            var refB = new Button { Content = "刷新", FontSize = 11, Padding = new Thickness(8, 3, 8, 3) };
            refB.Click += (_, _) => _ = _state.RefreshProviderAsync(pid, true);
            var copyB = new Button { Content = "复制摘要", FontSize = 11, Padding = new Thickness(8, 3, 8, 3) };
            copyB.Click += (_, _) => CopySummaryToClipboard(pid, st, now);
            var sesB = new Button { Content = "查看会话 ↗", FontSize = 11, Padding = new Thickness(8, 3, 8, 3) };
            sesB.Click += (_, _) => { HidePanel(); _openDashboard("sessions", pid); };
            actionRow.Children.Add(refB); actionRow.Children.Add(copyB); actionRow.Children.Add(sesB);
            det.Children.Add(actionRow);
            body.Children.Add(det);
        }

        card.Child = body;
        return card;
    }

    private StackPanel BuildTodayUsageBody(ProviderId pid)
    {
        var panel = new StackPanel { Spacing = 6 };
        _state.TodaySummary.ByProvider.TryGetValue(pid, out var s);
        var tokens = s?.TotalTokens ?? 0;
        var usd = s?.EstimatedUsd ?? 0;
        var grid = new Grid { ColumnSpacing = 12 };
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });

        var left = new StackPanel { Spacing = 2 };
        left.Children.Add(new TextBlock { Text = "今日 Token", FontSize = 10, Opacity = 0.6 });
        left.Children.Add(new TextBlock { Text = PulseDateHelpers.FormatCompactTokens(tokens, _state.Preferences.TokenUnitEnum), FontSize = 18, FontWeight = Microsoft.UI.Text.FontWeights.Bold });
        left.Children.Add(new TextBlock { Text = tokens > 0 ? $"命中 {(s!.CacheHitRate * 100):F1}% · {s.EventCount} 次" : "今日暂无新调用", FontSize = 10, Opacity = 0.6 });

        var right = new StackPanel { Spacing = 2 };
        right.Children.Add(new TextBlock { Text = "估算 API", FontSize = 10, Opacity = 0.6 });
        var apiTxt = tokens <= 0 ? "—" : (usd <= 0 && (s?.UnpricedEvents ?? 0) > 0 ? "未定价" : PulseDateHelpers.FormatCurrency(usd, _state.Preferences.CurrencyEnum, _state.ExchangeRates));
        right.Children.Add(new TextBlock { Text = apiTxt, FontSize = 18, FontWeight = Microsoft.UI.Text.FontWeights.Bold, Foreground = PulseColors.Brush(PulseColors.Emerald) });
        right.Children.Add(new TextBlock { Text = s?.TopModel ?? "—", FontSize = 10, Opacity = 0.6, TextTrimming = TextTrimming.CharacterEllipsis });

        Grid.SetColumn(right, 1);
        grid.Children.Add(left); grid.Children.Add(right);
        panel.Children.Add(grid);
        return panel;
    }

    private StackPanel BuildQuotaTile(ProviderId pid, QuotaWindowSnapshot w, bool showRem, DateTimeOffset now, bool isStale)
    {
        var panel = new StackPanel { Spacing = 4 };
        var title = pid == ProviderId.Antigravity
            ? $"{w.PoolName} {w.WindowLabel}"
            : w.PoolId is "codex" or "claude" ? w.WindowLabel : $"{w.PoolName} · {w.WindowLabel}";
        var used = w.EffectiveUsedPercent ?? 0;
        var rem = w.EffectiveRemainingPercent ?? 0;
        var val = showRem ? rem : used;
        var atRisk = !isStale && w.IsAtRisk(now);
        var color = PulseColors.QuotaStatus(used, atRisk, isStale);

        var top = new Grid();
        top.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        top.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        top.Children.Add(new TextBlock { Text = title, FontSize = 11, Opacity = 0.8, TextTrimming = TextTrimming.CharacterEllipsis });
        var isDark = (Content as FrameworkElement)?.ActualTheme != ElementTheme.Light;
        var pctTxt = new TextBlock { Text = $"{val:F0}%", FontSize = 15, FontWeight = Microsoft.UI.Text.FontWeights.Bold, Foreground = PulseColors.Brush(used >= 70 || atRisk ? color : (isDark ? Colors.White : Colors.Black)) };
        Grid.SetColumn(pctTxt, 1);
        top.Children.Add(pctTxt);
        panel.Children.Add(top);

        panel.Children.Add(new QuotaProgressTrack(val / 100.0, used / 100.0, w.ExpectedUsedFraction(now), 7, showRem, atRisk, isStale));

        var ex = !isStale && _state.QuotaPaces.TryGetValue(w.Id, out var pace) && pace.IsFresh(now)
            ? pace.Exhaustion(now)
            : (!isStale ? w.ProjectedExhaustion() : null);
        var cd = PulseDateHelpers.CompactCountdown(w.ResetsAt, now);

        // v3.0: Always display reset countdown FIRST; append verified pace forecast on a separate line
        string resetLine;
        if (cd is not null)
            resetLine = $"重置 {cd}";
        else if (w.ResetsAt.HasValue && w.ResetsAt.Value <= now)
            resetLine = "已到重置时间，待确认";
        else
            resetLine = "暂无重置时间";

        panel.Children.Add(new TextBlock { Text = resetLine, FontSize = 10, Opacity = 0.68 });
        if (ex.HasValue)
        {
            var exCd = PulseDateHelpers.CompactCountdown(ex, now);
            if (exCd is not null)
            {
                var rateNote = _state.QuotaPaces.TryGetValue(w.Id, out var pInfo) && pInfo.IsFresh(now)
                    ? $"（约 {pInfo.PointsPerHour:F1}%/h）"
                    : "";
                panel.Children.Add(new TextBlock { Text = $"⏳ 预计 {exCd} 用完{rateNote}", FontSize = 10, Foreground = PulseColors.Brush(PulseColors.WarmAmber) });
            }
        }
        return panel;
    }

    private StackPanel BuildCodexResetCardsRow(QuotaWindowSnapshot? rw, bool expanded, DateTimeOffset now)
    {
        var stack = new StackPanel { Spacing = 4, Padding = new Thickness(0, 4, 0, 0) };
        string countLabel;
        if (!_state.Preferences.CodexOnlineOptIn) countLabel = "未开启联网查询";
        else if (rw is null || rw.ResetsAvailableCount is null) countLabel = "服务暂未提供卡数";
        else
        {
            var ar = rw.ActiveResets(now);
            countLabel = $"{ar.RemainingCount} 张可用";
            if (ar.NextExpiration.HasValue)
            {
                var cd = PulseDateHelpers.CompactCountdown(ar.NextExpiration.Value, now);
                var urgent = (ar.NextExpiration.Value - now).TotalHours <= 24;
                countLabel += $" · 最近到期 {(cd ?? "即将到期")}";
                var rText = new TextBlock { Text = $"重置卡：{countLabel}", FontSize = 11, Foreground = urgent ? PulseColors.Brush(PulseColors.WarmAmber) : null, Opacity = urgent ? 1.0 : 0.78 };
                stack.Children.Add(rText);
                if (expanded && ar.ActiveExpirations.Count > 0)
                {
                    for (var i = 0; i < ar.ActiveExpirations.Count; i++)
                    {
                        var d = ar.ActiveExpirations[i];
                        var urgItem = (d - now).TotalHours <= 24;
                        stack.Children.Add(new TextBlock
                        {
                            Text = $"  第 {i + 1} 张 · {d.ToLocalTime():yyyy-MM-dd HH:mm} 到期",
                            FontSize = 10,
                            Foreground = urgItem ? PulseColors.Brush(PulseColors.CoralRose) : null,
                            Opacity = urgItem ? 1.0 : 0.7
                        });
                    }
                    var unknown = Math.Max(0, ar.RemainingCount - ar.ActiveExpirations.Count);
                    if (unknown > 0)
                        stack.Children.Add(new TextBlock { Text = $"  {unknown} 张未提供到期时间", FontSize = 10, Opacity = 0.6 });
                }
                return stack;
            }
        }
        stack.Children.Add(new TextBlock { Text = $"重置卡（只读）：{countLabel}", FontSize = 11, Opacity = 0.68 });
        return stack;
    }

    private static void CopySummaryToClipboard(ProviderId pid, ProviderQuotaState st, DateTimeOffset now)
    {
        try
        {
            var lines = new List<string> { $"[{pid.DisplayName()}]" };
            foreach (var w in st.DisplayWindows)
            {
                var cd = PulseDateHelpers.CompactCountdown(w.ResetsAt, now);
                var remStr = w.EffectiveRemainingPercent is double r ? $"余 {r:F0}%" : "未知";
                lines.Add($"- {w.PoolName} {w.WindowLabel}: {remStr}{(cd is not null ? $" (重置 {cd})" : "")}");
            }
            var dp = new DataPackage();
            dp.SetText(string.Join("\n", lines));
            Clipboard.SetContent(dp);
        }
        catch { }
    }

    private static Button MakeSegmentButton(string text, Action onClick)
    {
        var b = new Button { Content = text, FontSize = 11, Padding = new Thickness(9, 4, 9, 4), BorderThickness = new Thickness(0) };
        b.Click += (_, _) => onClick();
        return b;
    }

    private static void HighlightSeg(Button b, bool active) =>
        b.Background = active ? new SolidColorBrush(Color.FromArgb(64, 76, 141, 246)) : new SolidColorBrush(Colors.Transparent);

    private static Brush ResolveBrush(string key, Color fallback) =>
        Application.Current.Resources.TryGetValue(key, out var obj) && obj is Brush b
            ? b
            : new SolidColorBrush(fallback);

    [StructLayout(LayoutKind.Sequential)] private struct POINT { public int X, Y; }
    [DllImport("user32.dll")] private static extern bool GetCursorPos(out POINT pt);
    [DllImport("user32.dll")] private static extern bool SetForegroundWindow(IntPtr hWnd);
    [DllImport("user32.dll")] private static extern IntPtr MonitorFromPoint(POINT pt, uint dwFlags);
    [DllImport("shcore.dll")] private static extern int GetDpiForMonitor(IntPtr hmonitor, int dpiType, out uint dpiX, out uint dpiY);
    [DllImport("user32.dll", EntryPoint = "GetWindowLongPtrW")] private static extern IntPtr GetWindowLongPtr(IntPtr hWnd, int nIndex);
    [DllImport("user32.dll", EntryPoint = "SetWindowLongPtrW")] private static extern IntPtr SetWindowLongPtr(IntPtr hWnd, int nIndex, IntPtr dwNewLong);
}
