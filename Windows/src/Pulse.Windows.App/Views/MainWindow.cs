using Microsoft.UI;
using Microsoft.UI.Composition.SystemBackdrops;
using Microsoft.UI.Text;
using Microsoft.UI.Windowing;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using Pulse.Core.Domain;
using Pulse.Core.Localization;
using Pulse.Core.Storage;
using Pulse.Windows.App.Controls;
using Pulse.Windows.App.State;
using Pulse.Windows.App.Views.Dashboard;
using Windows.Graphics;
using Windows.Storage.Pickers;
using Windows.System;
using WinRT.Interop;

namespace Pulse.Windows.App.Views;

/// <summary>
/// Main Dashboard window with Win11 Mica backdrop, collapsible NavigationView sidebar (Ctrl+Shift+S),
/// unified date-range &amp; export toolbar, compact sidebar quota summary, and automatic memory release on close/minimize.
/// </summary>
public sealed class MainWindow : Window
{
    private readonly PulseAppState _state;
    private readonly Action<string?> _openSettings;
    private readonly NavigationView _nav;
    private readonly ContentPresenter _pageHost = new();
    private readonly TextBlock _footerStatus = new() { FontSize = 11, Opacity = 0.72 };
    private readonly Button _quotaCard = new();
    private readonly StackPanel _rangeBar = new() { Orientation = Orientation.Horizontal, Spacing = 6, VerticalAlignment = VerticalAlignment.Center };
    private readonly StackPanel _quotasModeBar = new() { Orientation = Orientation.Horizontal, Spacing = 2, VerticalAlignment = VerticalAlignment.Center, Visibility = Visibility.Collapsed };
    private readonly List<Button> _presetButtons = [];
    private readonly Button _customRangeBtn = new();
    private readonly Flyout _customRangeFlyout = new();
    private readonly DatePicker _customStartPicker = new() { Header = "开始日期" };
    private readonly DatePicker _customEndPicker = new() { Header = "结束日期" };
    private readonly Button _clearCustomRangeBtn = new() { Content = PulseLocalization.L("清除保留"), FontSize = 12 };
    private readonly MenuFlyoutItem _ctxClearCustomItem = new() { Text = PulseLocalization.L("清除已保留时段") };
    private readonly MenuFlyoutItem _ctxEditCustomItem = new() { Text = PulseLocalization.L("编辑自定义时段…") };
    private readonly MenuFlyoutItem _exportJsonItem = new() { Text = PulseLocalization.L("导出 JSON…") };
    private readonly MenuFlyoutItem _exportCsvItem = new() { Text = PulseLocalization.L("导出 CSV…") };
    private readonly NavigationViewItemHeader _monitorHeader = new() { Content = PulseLocalization.L("监测") };
    private readonly NavigationViewItemHeader _analysisHeader = new() { Content = PulseLocalization.L("分析") };
    private readonly Button _clearFilterBtn = new() { Content = PulseLocalization.L("清除全部筛选"), FontSize = 11, Padding = new Thickness(8, 3, 8, 3) };
    private readonly Button _applyCustomRangeBtn = new() { Content = PulseLocalization.L("应用") };
    private readonly Button _quotaRemBtn = new();
    private readonly Button _quotaUsedBtn = new();
    private readonly Button _exportBtn = new();
    private readonly Button _inspectorToggleBtn = new();
    private readonly Border _filterBanner = new();
    private readonly TextBlock _filterBannerText = new() { FontSize = 12, VerticalAlignment = VerticalAlignment.Center };
    private readonly InfoBar _noticeBar = new() { IsOpen = false, IsClosable = true, Margin = new Thickness(20, 0, 20, 6) };
    private readonly DashboardViewState _viewState = new();
    private readonly Button _currencyBtn = new();
    private readonly Button _refreshBtn = new();
    private readonly FontIcon _refreshIcon = new() { Glyph = "\uE72C", FontSize = 14 };
    private readonly ProgressRing _refreshSpinner = new() { Width = 14, Height = 14, IsActive = true };
    private readonly Action _onStateChanged;
    private readonly DispatcherTimer _renderDebounce = new() { Interval = TimeSpan.FromMilliseconds(60) };
    private string _activePage = "overview";
    private string _lastRenderedPage = "";
    private DispatcherTimer? _suspendTimer;
    private bool _clampingSize;
    private bool _isClosed;

    public MainWindow(PulseAppState state, Action<string?> openSettings)
    {
        _state = state;
        _openSettings = openSettings;
        _renderDebounce.Tick += (_, _) =>
        {
            _renderDebounce.Stop();
            if (!_isClosed) RenderCurrentPage();
        };
        _onStateChanged = () =>
        {
            if (_isClosed) return;
            DispatcherQueue.TryEnqueue(() =>
            {
                if (_isClosed) return;
                _renderDebounce.Stop();
                _renderDebounce.Start();
            });
        };

        Title = "Pulse";
        SystemBackdrop = new MicaBackdrop();
        ExtendsContentIntoTitleBar = true;
        AppWindow.TitleBar.ButtonBackgroundColor = Colors.Transparent;
        AppWindow.TitleBar.ButtonInactiveBackgroundColor = Colors.Transparent;
        AppWindow.Resize(new SizeInt32(1240, 780));

        _nav = new NavigationView
        {
            IsSettingsVisible = false,
            IsBackButtonVisible = NavigationViewBackButtonVisible.Collapsed,
            PaneDisplayMode = _state.Preferences.SidebarHidden ? NavigationViewPaneDisplayMode.LeftCompact : NavigationViewPaneDisplayMode.Left,
            OpenPaneLength = 212,
            IsPaneToggleButtonVisible = true,
            PaneTitle = "Pulse"
        };

        // 监测 group
        _nav.MenuItems.Add(_monitorHeader);
        _nav.MenuItems.Add(MakeNavItem("overview", PulseLocalization.L("总览"), "\uE80F"));
        _nav.MenuItems.Add(MakeNavItem("quotas", PulseLocalization.L("实时配额"), "\uE9D9"));
        _nav.MenuItems.Add(MakeNavItem("sessions", PulseLocalization.L("会话与项目"), "\uE8BD"));
        // 分析 group
        _nav.MenuItems.Add(_analysisHeader);
        _nav.MenuItems.Add(MakeNavItem("activity", PulseLocalization.L("时段与热力图"), "\uE787"));
        _nav.MenuItems.Add(MakeNavItem("costs", PulseLocalization.L("成本与订阅"), "\uE8C7"));
        _nav.MenuItems.Add(MakeNavItem("insights", PulseLocalization.L("洞察与诊断"), "\uE9D2"));
        _nav.MenuItems.Add(MakeNavItem("recap", PulseLocalization.L("使用回顾"), "\uE787"));

        // Sidebar footer: compact quota card + live status + version
        var footerPanel = new StackPanel { Spacing = 8, Padding = new Thickness(12, 8, 12, 12) };
        _quotaCard.HorizontalAlignment = HorizontalAlignment.Stretch;
        _quotaCard.HorizontalContentAlignment = HorizontalAlignment.Stretch;
        _quotaCard.Padding = new Thickness(10, 8, 10, 8);
        _quotaCard.Click += (_, _) => Navigate("quotas", null);
        footerPanel.Children.Add(_quotaCard);
        footerPanel.Children.Add(_footerStatus);
        _nav.PaneFooter = footerPanel;

        _nav.PaneOpened += (_, _) => { _state.Preferences.SidebarHidden = false; _state.Preferences.Save(); };
        _nav.PaneClosed += (_, _) => { _state.Preferences.SidebarHidden = true; _state.Preferences.Save(); };
        _nav.SelectionChanged += (_, e) =>
        {
            if (e.SelectedItem is NavigationViewItem item && item.Tag is string tag && tag != _activePage)
            {
                _activePage = tag;
                RenderCurrentPage();
            }
        };

        // Right content host with unified top toolbar + active filter banner
        var rightRoot = new Grid();
        rightRoot.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        rightRoot.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        rightRoot.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        rightRoot.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });

        var toolbar = BuildToolbar();
        rightRoot.Children.Add(toolbar);

        Grid.SetRow(_noticeBar, 1);
        rightRoot.Children.Add(_noticeBar);

        _clearFilterBtn.Click += (_, _) => { _ = _state.ClearAllFiltersAsync(); };
        var bannerRow = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 10, Children = { _filterBannerText, _clearFilterBtn } };
        _filterBanner.Margin = new Thickness(20, 0, 20, 6);
        _filterBanner.Padding = new Thickness(12, 6, 12, 6);
        _filterBanner.CornerRadius = new CornerRadius(8);
        _filterBanner.Background = new SolidColorBrush(global::Windows.UI.Color.FromArgb(36, 76, 141, 246));
        _filterBanner.BorderBrush = new SolidColorBrush(global::Windows.UI.Color.FromArgb(90, 76, 141, 246));
        _filterBanner.BorderThickness = new Thickness(1);
        _filterBanner.Visibility = Visibility.Collapsed;
        _filterBanner.Child = bannerRow;
        Grid.SetRow(_filterBanner, 2);
        rightRoot.Children.Add(_filterBanner);

        Grid.SetRow(_pageHost, 3);
        rightRoot.Children.Add(_pageHost);
        _nav.Content = rightRoot;

        // Keyboard shortcuts: Ctrl+R refresh, Ctrl+, settings, Ctrl+Shift+S sidebar, Ctrl+Shift+C currency, Ctrl+Alt+I inspector, Ctrl+0 overview, Ctrl+1..6 pages
        _nav.KeyDown += (_, e) =>
        {
            var ctrl = Microsoft.UI.Input.InputKeyboardSource.GetKeyStateForCurrentThread(VirtualKey.Control).HasFlag(global::Windows.UI.Core.CoreVirtualKeyStates.Down);
            var shift = Microsoft.UI.Input.InputKeyboardSource.GetKeyStateForCurrentThread(VirtualKey.Shift).HasFlag(global::Windows.UI.Core.CoreVirtualKeyStates.Down);
            var alt = Microsoft.UI.Input.InputKeyboardSource.GetKeyStateForCurrentThread(VirtualKey.Menu).HasFlag(global::Windows.UI.Core.CoreVirtualKeyStates.Down);
            if (!ctrl) return;
            if (alt && e.Key == VirtualKey.I)
            {
                _state.Preferences.ShowInspector = !_state.Preferences.ShowInspector;
                _state.SavePreferences();
                e.Handled = true;
            }
            else if (shift && e.Key == VirtualKey.C)
            {
                _state.Preferences.Currency = _state.Preferences.Currency == "CNY" ? "USD" : "CNY";
                _currencyBtn.Content = _state.Preferences.Currency == "CNY" ? "¥ CNY" : "$ USD";
                _state.SavePreferences();
                e.Handled = true;
            }
            else if (e.Key == VirtualKey.R) { _ = _state.RefreshAllAsync(true); e.Handled = true; }
            else if (e.Key == (VirtualKey)188 /* VK_OEM_COMMA */) { _openSettings(null); e.Handled = true; }
            else if (shift && e.Key == VirtualKey.S) { _nav.IsPaneOpen = !_nav.IsPaneOpen; e.Handled = true; }
            else if (e.Key == VirtualKey.Number0) { Navigate("overview", null); e.Handled = true; }
            else if (e.Key == VirtualKey.Number1) { Navigate("overview", null); e.Handled = true; }
            else if (e.Key == VirtualKey.Number2) { Navigate("quotas", null); e.Handled = true; }
            else if (e.Key == VirtualKey.Number3) { Navigate("sessions", null); e.Handled = true; }
            else if (e.Key == VirtualKey.Number4) { Navigate("activity", null); e.Handled = true; }
            else if (e.Key == VirtualKey.Number5) { Navigate("costs", null); e.Handled = true; }
            else if (e.Key == VirtualKey.Number6) { Navigate("insights", null); e.Handled = true; }
            else if (e.Key == VirtualKey.Number7) { Navigate("recap", null); e.Handled = true; }
        };

        var titleBar = new Grid
        {
            Height = 32,
            Background = new SolidColorBrush(Colors.Transparent),
            Padding = new Thickness(14, 0, 140, 0)
        };
        titleBar.Children.Add(new TextBlock
        {
            Text = "Pulse",
            FontSize = 12,
            Opacity = 0.78,
            VerticalAlignment = VerticalAlignment.Center
        });

        var windowRoot = new Grid();
        windowRoot.RowDefinitions.Add(new RowDefinition { Height = new GridLength(32) });
        windowRoot.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
        windowRoot.Children.Add(titleBar);
        Grid.SetRow(_nav, 1);
        windowRoot.Children.Add(_nav);

        Content = windowRoot;
        SetTitleBar(titleBar);
        ApplyTheme();

        _state.StateChanged += _onStateChanged;
        Closed += (_, _) =>
        {
            _isClosed = true;
            _renderDebounce.Stop();
            _suspendTimer?.Stop();
            _state.StateChanged -= _onStateChanged;
            _pageHost.Content = null;
            SystemBackdrop = null;
            Content = null;
            _state.SetDashboardVisible(false);
        };
        AppWindow.Changed += (_, e) =>
        {
            if (e.DidPresenterChange && AppWindow.Presenter is OverlappedPresenter op)
            {
                if (op.State == OverlappedPresenterState.Minimized) ScheduleSuspend();
                else CancelSuspendAndResume();
            }
            if (!_clampingSize && e.DidSizeChange && AppWindow.Presenter is OverlappedPresenter opSize && opSize.State == OverlappedPresenterState.Restored)
            {
                var scale = Content?.XamlRoot?.RasterizationScale ?? 1.0;
                var work = DisplayArea.GetFromWindowId(AppWindow.Id, DisplayAreaFallback.Primary).WorkArea;
                var minW = Math.Min(work.Width, (int)Math.Round(1120 * scale));
                var minH = Math.Min(work.Height, (int)Math.Round(660 * scale));
                var cur = AppWindow.Size;
                if (cur.Width < minW || cur.Height < minH)
                {
                    _clampingSize = true;
                    try { AppWindow.Resize(new SizeInt32(Math.Max(cur.Width, minW), Math.Max(cur.Height, minH))); }
                    finally { _clampingSize = false; }
                }
            }
        };

        _nav.SelectedItem = _nav.MenuItems[1];
        _state.SetDashboardVisible(true);
    }

    public DashboardViewState ViewState => _viewState;
    public string ActivePage => _activePage;
    public string? GetNavLabel(string tag)
    {
        foreach (var obj in _nav.MenuItems)
            if (obj is NavigationViewItem item && item.Tag is string t && t == tag)
                return item.Content?.ToString();
        return null;
    }
    public UIElement? PageHostContent => _pageHost.Content as UIElement;
    public UIElement SidebarQuotaCard => _quotaCard;
    public void ForceRenderNow()
    {
        _renderDebounce.Stop();
        RenderCurrentPage();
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
        if (!_isClosed) RenderCurrentPage();
    }

    public void ApplyLanguage()
    {
        if (_isClosed) return;
        _monitorHeader.Content = PulseLocalization.L("监测");
        _analysisHeader.Content = PulseLocalization.L("分析");
        _clearFilterBtn.Content = PulseLocalization.L("清除全部筛选");
        _clearCustomRangeBtn.Content = PulseLocalization.L("清除保留");
        _applyCustomRangeBtn.Content = PulseLocalization.L("应用");
        _ctxEditCustomItem.Text = PulseLocalization.L("编辑自定义时段…");
        _ctxClearCustomItem.Text = PulseLocalization.L("清除已保留时段");
        _exportJsonItem.Text = PulseLocalization.L("导出 JSON…");
        _exportCsvItem.Text = PulseLocalization.L("导出 CSV…");
        _customStartPicker.Header = PulseLocalization.L("开始日期");
        _customEndPicker.Header = PulseLocalization.L("结束日期");
        _quotaRemBtn.Content = PulseLocalization.L("剩余");
        _quotaUsedBtn.Content = PulseLocalization.L("已用");
        foreach (var b in _presetButtons)
        {
            if (b.Tag is TimeRangePreset tp)
            {
                b.Content = tp switch
                {
                    TimeRangePreset.Today => PulseLocalization.L("今天"),
                    TimeRangePreset.Days7 => PulseLocalization.L("7天"),
                    TimeRangePreset.Days30 => PulseLocalization.L("30天"),
                    TimeRangePreset.Days90 => PulseLocalization.L("90天"),
                    TimeRangePreset.All => PulseLocalization.L("全部"),
                    _ => b.Content
                };
            }
        }
        foreach (var obj in _nav.MenuItems)
        {
            if (obj is NavigationViewItem item && item.Tag is string tag)
            {
                item.Content = tag switch
                {
                    "overview" => PulseLocalization.L("总览"),
                    "quotas" => PulseLocalization.L("实时配额"),
                    "sessions" => PulseLocalization.L("会话与项目"),
                    "activity" => PulseLocalization.L("时段与热力图"),
                    "costs" => PulseLocalization.L("成本与订阅"),
                    "insights" => PulseLocalization.L("洞察与诊断"),
                    "recap" => PulseLocalization.L("使用回顾"),
                    _ => item.Content
                };
            }
        }
        RenderCurrentPage();
    }

    public void Navigate(string pageKey, ProviderId? providerFilter)
    {
        _activePage = pageKey;
        if (providerFilter.HasValue)
            _state.SelectedProviderFilter = providerFilter.Value;

        foreach (var obj in _nav.MenuItems)
        {
            if (obj is NavigationViewItem item && item.Tag is string tag && tag == pageKey)
            {
                _nav.SelectedItem = item;
                break;
            }
        }
        _ = _state.ReloadReportsAsync();
        RenderCurrentPage();
    }

    private void ScheduleSuspend()
    {
        _suspendTimer?.Stop();
        _suspendTimer = new DispatcherTimer { Interval = TimeSpan.FromSeconds(12) };
        _suspendTimer.Tick += (_, _) =>
        {
            _suspendTimer?.Stop();
            _pageHost.Content = null;
            _state.SetDashboardVisible(false);
        };
        _suspendTimer.Start();
    }

    private void CancelSuspendAndResume()
    {
        _suspendTimer?.Stop();
        if (!_state.IsDashboardVisible) _state.SetDashboardVisible(true);
        RenderCurrentPage();
    }

    private Grid BuildToolbar()
    {
        var bar = new Grid { Padding = new Thickness(20, 12, 20, 8), ColumnSpacing = 10 };
        bar.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        bar.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

        // Compact 5-segment preset picker (今天 / 7天 / 30天 / 90天 / 全部)
        var segGroup = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 2 };
        var presets = new (string Label, TimeRangePreset Preset)[]
        {
            (PulseLocalization.L("今天"), TimeRangePreset.Today),
            (PulseLocalization.L("7天"), TimeRangePreset.Days7),
            (PulseLocalization.L("30天"), TimeRangePreset.Days30),
            (PulseLocalization.L("90天"), TimeRangePreset.Days90),
            (PulseLocalization.L("全部"), TimeRangePreset.All)
        };
        foreach (var (lbl, preset) in presets)
        {
            var b = new Button
            {
                Content = lbl,
                FontSize = 12,
                Padding = new Thickness(9, 4, 9, 4),
                BorderThickness = new Thickness(0),
                CornerRadius = new CornerRadius(5),
                Tag = preset
            };
            b.Click += (_, _) => _ = _state.SelectPresetAsync(preset);
            _presetButtons.Add(b);
            segGroup.Children.Add(b);
        }
        var segHost = new Border
        {
            CornerRadius = new CornerRadius(7),
            Padding = new Thickness(2),
            Background = ResolveThemeBrush("ControlFillColorDefaultBrush", global::Windows.UI.Color.FromArgb(26, 128, 128, 128)),
            BorderBrush = ResolveThemeBrush("ControlStrokeColorDefaultBrush", global::Windows.UI.Color.FromArgb(32, 128, 128, 128)),
            BorderThickness = new Thickness(1),
            Child = segGroup
        };
        _rangeBar.Children.Add(segHost);

        // Merged custom range button (calendar icon + compact date e.g. 12/11-12/20)
        var flyoutBody = new StackPanel { Spacing = 10, Padding = new Thickness(4), MinWidth = 280 };
        flyoutBody.Children.Add(_customStartPicker);
        flyoutBody.Children.Add(_customEndPicker);

        var applyRow = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, HorizontalAlignment = HorizontalAlignment.Right };
        _clearCustomRangeBtn.Click += (_, _) =>
        {
            _customRangeFlyout.Hide();
            _ = _state.ClearSavedCustomIntervalAsync();
        };
        _applyCustomRangeBtn.Style = Application.Current.Resources.TryGetValue("AccentButtonStyle", out var accStyle) ? accStyle as Style : null;
        _applyCustomRangeBtn.Click += (_, _) =>
        {
            _customRangeFlyout.Hide();
            _ = _state.SaveAndSelectCustomIntervalAsync(_customStartPicker.Date, _customEndPicker.Date, exclusiveEnd: false);
        };
        applyRow.Children.Add(_clearCustomRangeBtn);
        applyRow.Children.Add(_applyCustomRangeBtn);
        flyoutBody.Children.Add(applyRow);

        flyoutBody.Children.Add(new Border { Height = 1, Background = new SolidColorBrush(global::Windows.UI.Color.FromArgb(40, 128, 128, 128)), Margin = new Thickness(0, 2, 0, 2) });
        flyoutBody.Children.Add(new TextBlock { Text = "快捷区间", FontSize = 11, Opacity = 0.65 });

        var chipsPanel = new StackPanel { Spacing = 6 };
        var chipRow1 = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6 };
        var chipRow2 = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6 };

        Button MakeQuickChip(string title, Action onClick)
        {
            var cb = new Button { Content = title, FontSize = 11, Padding = new Thickness(8, 3, 8, 3) };
            cb.Click += (_, _) => { _customRangeFlyout.Hide(); onClick(); };
            return cb;
        }

        chipRow1.Children.Add(MakeQuickChip("24h", () => _ = _state.SelectPresetAsync(TimeRangePreset.Hours24)));
        chipRow1.Children.Add(MakeQuickChip("本周", () =>
        {
            var today = DateTimeOffset.Now.Date;
            var offset = ((int)today.DayOfWeek + 6) % 7;
            _ = _state.SaveAndSelectCustomIntervalAsync(new DateTimeOffset(today.AddDays(-offset)), new DateTimeOffset(today), exclusiveEnd: false);
        }));
        chipRow1.Children.Add(MakeQuickChip("本月", () =>
        {
            var today = DateTimeOffset.Now.Date;
            _ = _state.SaveAndSelectCustomIntervalAsync(new DateTimeOffset(new DateTime(today.Year, today.Month, 1)), new DateTimeOffset(today), exclusiveEnd: false);
        }));
        chipRow1.Children.Add(MakeQuickChip("上月", () =>
        {
            var today = DateTimeOffset.Now.Date;
            var thisStart = new DateTime(today.Year, today.Month, 1);
            var prevStart = thisStart.AddMonths(-1);
            var prevEnd = thisStart.AddDays(-1);
            _ = _state.SaveAndSelectCustomIntervalAsync(new DateTimeOffset(prevStart), new DateTimeOffset(prevEnd), exclusiveEnd: false);
        }));
        chipRow2.Children.Add(MakeQuickChip("近 14 天", () =>
        {
            var today = DateTimeOffset.Now.Date;
            _ = _state.SaveAndSelectCustomIntervalAsync(new DateTimeOffset(today.AddDays(-13)), new DateTimeOffset(today), exclusiveEnd: false);
        }));
        chipRow2.Children.Add(MakeQuickChip("近 90 天", () => _ = _state.SelectPresetAsync(TimeRangePreset.Days90)));
        chipRow2.Children.Add(MakeQuickChip("今年", () =>
        {
            var today = DateTimeOffset.Now.Date;
            _ = _state.SaveAndSelectCustomIntervalAsync(new DateTimeOffset(new DateTime(today.Year, 1, 1)), new DateTimeOffset(today), exclusiveEnd: false);
        }));
        chipsPanel.Children.Add(chipRow1);
        chipsPanel.Children.Add(chipRow2);
        flyoutBody.Children.Add(chipsPanel);

        _customRangeFlyout.Content = flyoutBody;

        _customRangeBtn.Padding = new Thickness(9, 5, 9, 5);
        _customRangeBtn.CornerRadius = new CornerRadius(7);
        _customRangeBtn.Click += (_, _) =>
        {
            if (_state.SelectedRangePreset != TimeRangePreset.Custom && _state.SavedCustomInterval.HasValue)
            {
                _ = _state.SelectSavedCustomIntervalAsync();
            }
            else
            {
                PrepareCustomRangePickers();
                _customRangeFlyout.ShowAt(_customRangeBtn);
            }
        };

        var customCtx = new MenuFlyout();
        _ctxEditCustomItem.Click += (_, _) =>
        {
            PrepareCustomRangePickers();
            _customRangeFlyout.ShowAt(_customRangeBtn);
        };
        _ctxClearCustomItem.Click += (_, _) => _ = _state.ClearSavedCustomIntervalAsync();
        customCtx.Items.Add(_ctxEditCustomItem);
        customCtx.Items.Add(_ctxClearCustomItem);
        _customRangeBtn.ContextFlyout = customCtx;
        _rangeBar.Children.Add(_customRangeBtn);

        // Quotas page mode toggle (剩余 / 已用)
        _quotaRemBtn.Content = "剩余";
        _quotaRemBtn.FontSize = 12;
        _quotaRemBtn.Padding = new Thickness(10, 4, 10, 4);
        _quotaRemBtn.BorderThickness = new Thickness(0);
        _quotaRemBtn.CornerRadius = new CornerRadius(5);
        _quotaRemBtn.Click += (_, _) => { _state.Preferences.ShowRemainingMode = true; _state.SavePreferences(); };

        _quotaUsedBtn.Content = "已用";
        _quotaUsedBtn.FontSize = 12;
        _quotaUsedBtn.Padding = new Thickness(10, 4, 10, 4);
        _quotaUsedBtn.BorderThickness = new Thickness(0);
        _quotaUsedBtn.CornerRadius = new CornerRadius(5);
        _quotaUsedBtn.Click += (_, _) => { _state.Preferences.ShowRemainingMode = false; _state.SavePreferences(); };

        var qSegHost = new Border
        {
            CornerRadius = new CornerRadius(7),
            Padding = new Thickness(2),
            Background = ResolveThemeBrush("ControlFillColorDefaultBrush", global::Windows.UI.Color.FromArgb(26, 128, 128, 128)),
            BorderBrush = ResolveThemeBrush("ControlStrokeColorDefaultBrush", global::Windows.UI.Color.FromArgb(32, 128, 128, 128)),
            BorderThickness = new Thickness(1),
            Child = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 2, Children = { _quotaRemBtn, _quotaUsedBtn } }
        };
        _quotasModeBar.Children.Add(qSegHost);

        var leftHost = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, Children = { _rangeBar, _quotasModeBar } };
        bar.Children.Add(leftHost);

        var right = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6, VerticalAlignment = VerticalAlignment.Center };
        _currencyBtn.Content = _state.Preferences.Currency == "CNY" ? "¥ CNY" : "$ USD";
        ToolTipService.SetToolTip(_currencyBtn, "切换币种 (Ctrl+Shift+C)");
        _currencyBtn.Click += (_, _) =>
        {
            _state.Preferences.Currency = _state.Preferences.Currency == "CNY" ? "USD" : "CNY";
            _currencyBtn.Content = _state.Preferences.Currency == "CNY" ? "¥ CNY" : "$ USD";
            _state.SavePreferences();
        };

        _refreshBtn.Content = _refreshIcon;
        ToolTipService.SetToolTip(_refreshBtn, "刷新数据 (Ctrl+R)");
        _refreshBtn.Click += (_, _) => _ = _state.RefreshAllAsync(true);

        _exportBtn.Content = new FontIcon { Glyph = "\uEDE1", FontSize = 14 };
        var expMenu = new MenuFlyout();
        _exportJsonItem.Click += async (_, _) => await SafeExportAsync("json");
        _exportCsvItem.Click += async (_, _) => await SafeExportAsync("csv");
        expMenu.Items.Add(_exportJsonItem); expMenu.Items.Add(_exportCsvItem);
        _exportBtn.Flyout = expMenu;
        ToolTipService.SetToolTip(_exportBtn, "导出当前筛选数据");

        var setBtn = new Button { Content = new FontIcon { Glyph = "\uE713", FontSize = 14 } };
        ToolTipService.SetToolTip(setBtn, "设置 (Ctrl+,)");
        setBtn.Click += (_, _) => _openSettings(null);

        _inspectorToggleBtn.Content = new FontIcon { Glyph = "\uE8A0", FontSize = 14 };
        ToolTipService.SetToolTip(_inspectorToggleBtn, "显示或隐藏会话检查器 (Ctrl+Alt+I)");
        _inspectorToggleBtn.Click += (_, _) =>
        {
            _state.Preferences.ShowInspector = !_state.Preferences.ShowInspector;
            _state.SavePreferences();
        };

        right.Children.Add(_currencyBtn);
        right.Children.Add(_refreshBtn);
        right.Children.Add(_exportBtn);
        right.Children.Add(setBtn);
        right.Children.Add(_inspectorToggleBtn);
        Grid.SetColumn(right, 1);
        bar.Children.Add(right);
        return bar;
    }

    private void PrepareCustomRangePickers()
    {
        var src = _state.SelectedRangePreset == TimeRangePreset.Custom && _state.CustomStartDate <= _state.CustomEndDate
            ? (_state.CustomStartDate, _state.CustomEndDate, _state.CustomRangeExclusiveEnd)
            : (_state.SavedCustomInterval ?? (DateTimeOffset.Now.AddDays(-29), DateTimeOffset.Now, false));
        _customStartPicker.Date = src.Item1;
        _customEndPicker.Date = src.Item3 ? src.Item2.AddSeconds(-1) : src.Item2;
        _clearCustomRangeBtn.Visibility = _state.SavedCustomInterval.HasValue ? Visibility.Visible : Visibility.Collapsed;
    }

    private static Brush ResolveThemeBrush(string key, global::Windows.UI.Color fallback) =>
        Application.Current.Resources.TryGetValue(key, out var obj) && obj is Brush b
            ? b
            : new SolidColorBrush(fallback);

    private async Task SafeExportAsync(string fmt)
    {
        try
        {
            await ExportAsync(fmt);
        }
        catch (Exception ex)
        {
            _footerStatus.Text = $"导出失败：{ex.Message}";
        }
    }

    private async Task ExportAsync(string fmt)
    {
        var picker = new FileSavePicker { SuggestedFileName = $"pulse-export-{DateTime.Now:yyyy-MM-dd}" };
        picker.FileTypeChoices.Add(fmt == "json" ? "JSON" : "CSV", [fmt == "json" ? ".json" : ".csv"]);
        InitializeWithWindow.Initialize(picker, WindowNative.GetWindowHandle(this));
        var file = await picker.PickSaveFileAsync();
        if (file is null) return;
        var range = PulseDateHelpers.DateRange(_state.SelectedRangePreset, customStart: _state.CustomStartDate, customEnd: _state.CustomEndDate, exclusiveEnd: _state.CustomRangeExclusiveEnd);
        var sel = new UsageSelection(_state.SelectedProviderFilter, _state.SelectedBucketId, _state.SelectedProjectId, _state.ProjectSearchQuery, null, _state.SelectedCompanyFilter, _state.SelectedModelFilter);
        var data = fmt == "json"
            ? await _state.Store.ExportJsonAsync(range.Start, range.End, sel, _state.ProjectGroups)
            : await _state.Store.ExportCsvAsync(range.Start, range.End, sel, _state.ProjectGroups);
        await File.WriteAllBytesAsync(file.Path, data);
    }

    /// <summary>Every tracked tool with a 5-hour or weekly percentage, in the order set in Settings.</summary>
    private UIElement BuildQuotaCard()
    {
        var grid = new Grid { ColumnSpacing = 6, RowSpacing = 6 };
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto, MinWidth = 34, MaxWidth = 46 });
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto, MinWidth = 34, MaxWidth = 46 });

        void Add(FrameworkElement cell, int column, int span = 1)
        {
            cell.VerticalAlignment = VerticalAlignment.Center;
            Grid.SetRow(cell, grid.RowDefinitions.Count - 1);
            Grid.SetColumn(cell, column);
            Grid.SetColumnSpan(cell, span);
            grid.Children.Add(cell);
        }
        static TextBlock Caption(string text, TextAlignment alignment = TextAlignment.Right) =>
            new() { Text = text, FontSize = 10, Opacity = 0.72, TextAlignment = alignment, TextTrimming = TextTrimming.CharacterEllipsis };

        grid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        Add(Caption(PulseLocalization.L("剩余额度"), TextAlignment.Left), 0, 2);
        Add(Caption(PulseLocalization.L("5 小时")), 2);
        Add(Caption(PulseLocalization.L("周额度")), 3);

        foreach (var provider in _state.TrackedQuotaProviders)
        {
            if (!_state.QuotaStates.TryGetValue(provider, out var quota)
                || quota.SummaryWindows(_state.Preferences.AntigravityPinnedPoolId) is not { } summary) continue;
            grid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            Add(ProviderIconFactory.Create(provider, 14), 0);
            var name = new TextBlock { Text = QuotaCardName(provider), FontSize = 11, TextTrimming = TextTrimming.CharacterEllipsis };
            ToolTipService.SetToolTip(name, name.Text == provider.DisplayName() ? name.Text : $"{provider.DisplayName()} · {name.Text}");
            Add(name, 1);
            Add(QuotaNumber(quota, summary.Session), 2);
            Add(QuotaNumber(quota, summary.Weekly), 3);
        }
        return grid.RowDefinitions.Count > 1 ? grid : new TextBlock { Text = "点击查看实时配额", FontSize = 11, TextWrapping = TextWrapping.Wrap };
    }

    private string QuotaCardName(ProviderId provider)
    {
        switch (provider)
        {
            case ProviderId.Codex when _state.CodexAccounts.Accounts.Count > 1 && _state.SelectedCodexAccountId is { } selected:
                var account = _state.CodexAccounts.Accounts.FirstOrDefault(a => a.Id == selected);
                return account is null ? "Codex" : $"Codex · {account.DisplayName(_state.Preferences.CodexAccountNotes)}";
            case ProviderId.Antigravity:
                return _state.Preferences.AntigravityPinnedPoolId switch { "3p" => "Claude / GPT", "argon" => "Argon", _ => "AG · Gemini" };
            default:
                return provider.DisplayName();
        }
    }

    private static TextBlock QuotaNumber(ProviderQuotaState quota, QuotaWindowSnapshot? window)
    {
        var text = new TextBlock { Text = "—", FontSize = 11, FontWeight = FontWeights.SemiBold, TextAlignment = TextAlignment.Right, TextTrimming = TextTrimming.CharacterEllipsis };
        if (window?.EffectiveRemainingPercent is not { } left)
        {
            text.Opacity = 0.72;
            return text;
        }
        // A window that has already reset says nothing about the current one.
        var ended = window.ResetsAt is { } reset && reset <= DateTimeOffset.Now;
        text.Text = ended ? PulseLocalization.L("待刷新") : $"{left:F0}%";
        text.Foreground = PulseColors.Brush(PulseColors.QuotaStatus(100 - left, isStale: ended || quota.HasRefreshIssue));
        if (window.ResetsAt is { } time)
            ToolTipService.SetToolTip(text, (ended ? text.Text + " · " : "") + PulseLocalization.L("重置 %@", time.ToLocalTime().ToString("MM-dd HH:mm")));
        return text;
    }

    private void RenderCurrentPage()
    {
        if (_isClosed) return;

        // Always update toolbar, sidebar quota card, footer status, and notices even while typing in a TextBox.
        _refreshBtn.Content = _state.IsRefreshing ? _refreshSpinner : _refreshIcon;
        _refreshBtn.IsEnabled = !_state.IsRefreshing;

        // Database recovery / usage log read issue InfoBar
        if (_state.DbRecoveryMode != DatabaseRecoveryMode.None)
        {
            _noticeBar.Severity = InfoBarSeverity.Warning;
            _noticeBar.Message = _state.DbRecoveryMode == DatabaseRecoveryMode.RestoredBackup
                ? PulseLocalization.L("本地数据库已损坏，已从最近的备份恢复。备份之后的用量会从原始日志重新读取。")
                : PulseLocalization.L("本地数据库已损坏且没有可用备份，已重新建立。仍保留在本机的日志会重新读取，更早的记录可能缺失。");
            _noticeBar.IsOpen = true;
        }
        else if (!_state.UsageIssues.IsEmpty)
        {
            _noticeBar.Severity = InfoBarSeverity.Warning;
            _noticeBar.Message = string.Join(" ", _state.UsageIssues.Values.Select(PulseLocalization.Display));
            _noticeBar.IsOpen = true;
        }
        else
        {
            _noticeBar.IsOpen = false;
        }

        _quotaCard.Content = BuildQuotaCard();
        _footerStatus.Text = $"{(_state.IsRefreshing ? "正在同步…" : $"更新于 {(_state.LastUpdatedAt?.ToLocalTime().ToString("HH:mm") ?? "—")}")} · v{_state.Updater.CurrentVersion}";

        // Highlight active date preset (5 compact segments)
        foreach (var b in _presetButtons)
        {
            var isActive = b.Tag is TimeRangePreset tp && tp == _state.SelectedRangePreset;
            b.Background = isActive ? new SolidColorBrush(global::Windows.UI.Color.FromArgb(64, 76, 141, 246)) : new SolidColorBrush(Colors.Transparent);
            b.FontWeight = isActive ? FontWeights.SemiBold : FontWeights.Normal;
        }

        // Merged custom range button (calendar icon + compact date e.g. 12/11-12/20)
        (DateTimeOffset Start, DateTimeOffset End, bool ExclusiveEnd)? customInterval =
            _state.SelectedRangePreset == TimeRangePreset.Custom && _state.CustomStartDate <= _state.CustomEndDate
                ? (_state.CustomStartDate, _state.CustomEndDate, _state.CustomRangeExclusiveEnd)
                : _state.SavedCustomInterval;
        var isCustomActive = _state.SelectedRangePreset == TimeRangePreset.Custom;
        if (customInterval is { } ci)
        {
            var labelText = CustomRangeFormatter.FormatCompact(ci.Start, ci.End, ci.ExclusiveEnd);
            var fullText = CustomRangeFormatter.FormatFullInterval(ci.Start, ci.End, ci.ExclusiveEnd);
            var row = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 5 };
            row.Children.Add(new FontIcon { Glyph = "\uE787", FontSize = 12, Foreground = isCustomActive ? PulseColors.Brush(PulseColors.Sapphire) : null });
            row.Children.Add(new TextBlock
            {
                Text = labelText,
                FontSize = 12,
                FontWeight = isCustomActive ? FontWeights.SemiBold : FontWeights.Normal,
                Foreground = isCustomActive ? PulseColors.Brush(PulseColors.Sapphire) : null
            });
            _customRangeBtn.Content = row;
            _customRangeBtn.Background = isCustomActive ? new SolidColorBrush(global::Windows.UI.Color.FromArgb(52, 76, 141, 246)) : null;
            ToolTipService.SetToolTip(_customRangeBtn, isCustomActive
                ? $"当前自定义时段：{fullText} · 点击编辑（右键可清除）"
                : $"已保留自定义时段：{fullText} · 点击切回（右键编辑或清除）");
        }
        else
        {
            _customRangeBtn.Content = new FontIcon { Glyph = "\uE787", FontSize = 13 };
            _customRangeBtn.Background = null;
            ToolTipService.SetToolTip(_customRangeBtn, "选择自定义日期与快捷区间");
        }
        _ctxClearCustomItem.Visibility = _state.SavedCustomInterval.HasValue ? Visibility.Visible : Visibility.Collapsed;

        // Quotas mode segmented toggle
        var showRem = _state.Preferences.ShowRemainingMode;
        _quotaRemBtn.Background = showRem ? new SolidColorBrush(global::Windows.UI.Color.FromArgb(64, 76, 141, 246)) : new SolidColorBrush(Colors.Transparent);
        _quotaRemBtn.FontWeight = showRem ? FontWeights.SemiBold : FontWeights.Normal;
        _quotaUsedBtn.Background = !showRem ? new SolidColorBrush(global::Windows.UI.Color.FromArgb(64, 76, 141, 246)) : new SolidColorBrush(Colors.Transparent);
        _quotaUsedBtn.FontWeight = !showRem ? FontWeights.SemiBold : FontWeights.Normal;

        // Toolbar visibility per page
        var onQuotas = _activePage == "quotas";
        var onSessions = _activePage == "sessions";
        var onRecap = _activePage == "recap";
        _rangeBar.Visibility = onQuotas || onRecap ? Visibility.Collapsed : Visibility.Visible;
        _quotasModeBar.Visibility = onQuotas ? Visibility.Visible : Visibility.Collapsed;
        _exportBtn.Visibility = onQuotas || onRecap ? Visibility.Collapsed : Visibility.Visible;
        _inspectorToggleBtn.Visibility = onSessions ? Visibility.Visible : Visibility.Collapsed;
        _inspectorToggleBtn.Background = onSessions && _state.Preferences.ShowInspector
            ? new SolidColorBrush(global::Windows.UI.Color.FromArgb(52, 76, 141, 246))
            : null;
        _currencyBtn.Content = _state.Preferences.Currency == "CNY" ? "¥ CNY" : "$ USD";

        // Active filter / drilldown clear banner
        var filters = new List<string>();
        if (_state.SelectedProviderFilter.HasValue) filters.Add($"平台：{_state.SelectedProviderFilter.Value.DisplayName()}");
        if (_state.SelectedCompanyFilter.HasValue) filters.Add($"公司：{_state.SelectedCompanyFilter.Value.DisplayName()}");
        if (!string.IsNullOrEmpty(_state.SelectedModelFilter)) filters.Add($"模型：{_state.SelectedModelFilter}");
        if (!string.IsNullOrEmpty(_state.SelectedBucketId)) filters.Add($"时段：{_state.SelectedBucketId}");
        if (!string.IsNullOrEmpty(_state.SelectedProjectId)) filters.Add($"项目：{_state.SelectedProjectId}");
        if (filters.Count > 0 && !onQuotas)
        {
            _filterBannerText.Text = "当前筛选 · " + string.Join(" · ", filters);
            _filterBanner.Visibility = Visibility.Visible;
        }
        else
        {
            _filterBanner.Visibility = Visibility.Collapsed;
        }

        // Only skip rebuilding the SAME page while user is typing in a TextBox / PasswordBox.
        // Never block page navigation (Ctrl+1..7, pulse:// deep links, sidebar switches).
        if (_lastRenderedPage == _activePage
            && Content?.XamlRoot is not null
            && FocusManager.GetFocusedElement(Content.XamlRoot) is TextBox or PasswordBox)
        {
            return;
        }

        var prevScroll = _lastRenderedPage == _activePage && _pageHost.Content is ScrollViewer existingSv
            ? existingSv.VerticalOffset
            : 0;
        UIElement nextContent = _activePage switch
        {
            "quotas" => new ScrollViewer { Content = QuotasPage.Build(_state, Navigate, s => _openSettings(s)) },
            "sessions" => SessionsPage.Build(_state, _viewState),
            "activity" => new ScrollViewer { Content = ActivityPage.Build(_state, _viewState) },
            "costs" => new ScrollViewer { Content = CostsPage.Build(_state, _viewState, s => _openSettings(s)) },
            "insights" => new ScrollViewer { Content = InsightsPage.Build(_state, _viewState, Navigate, s => _openSettings(s)) },
            "recap" => new ScrollViewer { Content = RecapPage.Build(_state, _viewState, () => WindowNative.GetWindowHandle(this)) },
            _ => new ScrollViewer { Content = OverviewPage.Build(_state, _viewState, Navigate, s => _openSettings(s)) }
        };
        if (prevScroll > 0 && nextContent is ScrollViewer nextSv)
        {
            var targetOffset = prevScroll;
            nextSv.Loaded += (_, _) => nextSv.ChangeView(null, targetOffset, null, disableAnimation: true);
        }
        _lastRenderedPage = _activePage;
        _pageHost.Content = nextContent;
    }

    private static NavigationViewItem MakeNavItem(string tag, string title, string glyph) => new()
    {
        Content = title,
        Tag = tag,
        Icon = new FontIcon { Glyph = glyph }
    };
}
