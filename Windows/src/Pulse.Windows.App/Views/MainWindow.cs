using Microsoft.UI;
using Microsoft.UI.Composition.SystemBackdrops;
using Microsoft.UI.Text;
using Microsoft.UI.Windowing;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using Pulse.Core.Domain;
using Pulse.Windows.App.Controls;
using Pulse.Windows.App.State;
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
    private readonly TextBlock _quotaCardText = new() { FontSize = 11, TextWrapping = TextWrapping.Wrap };
    private readonly StackPanel _rangeBar = new() { Orientation = Orientation.Horizontal, Spacing = 4 };
    private readonly Button _currencyBtn = new();
    private readonly Button _refreshBtn = new();
    private string _activePage = "overview";
    private DispatcherTimer? _suspendTimer;

    public MainWindow(PulseAppState state, Action<string?> openSettings)
    {
        _state = state;
        _openSettings = openSettings;

        Title = "Pulse";
        SystemBackdrop = new MicaBackdrop();
        AppWindow.Resize(new SizeInt32(1220, 780));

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
        _nav.MenuItems.Add(new NavigationViewItemHeader { Content = "监测" });
        _nav.MenuItems.Add(MakeNavItem("overview", "总览", "\uE80F"));
        _nav.MenuItems.Add(MakeNavItem("quotas", "实时配额", "\uE9D9"));
        _nav.MenuItems.Add(MakeNavItem("sessions", "会话与项目", "\uE8BD"));
        // 分析 group
        _nav.MenuItems.Add(new NavigationViewItemHeader { Content = "分析" });
        _nav.MenuItems.Add(MakeNavItem("activity", "时段与热力图", "\uE787"));
        _nav.MenuItems.Add(MakeNavItem("costs", "成本与订阅", "\uE8C7"));
        _nav.MenuItems.Add(MakeNavItem("insights", "洞察与诊断", "\uE9D2"));

        // Sidebar footer: compact quota card + live status + version
        var footerPanel = new StackPanel { Spacing = 8, Padding = new Thickness(12, 8, 12, 12) };
        var quotaBtn = new Button
        {
            Content = _quotaCardText,
            HorizontalAlignment = HorizontalAlignment.Stretch,
            HorizontalContentAlignment = HorizontalAlignment.Left,
            Padding = new Thickness(10, 8, 10, 8)
        };
        quotaBtn.Click += (_, _) => Navigate("quotas", null);
        footerPanel.Children.Add(quotaBtn);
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

        // Right content host with unified top toolbar
        var rightRoot = new Grid();
        rightRoot.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        rightRoot.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });

        var toolbar = BuildToolbar();
        rightRoot.Children.Add(toolbar);
        Grid.SetRow(_pageHost, 1);
        rightRoot.Children.Add(_pageHost);
        _nav.Content = rightRoot;

        // Keyboard shortcuts: Ctrl+R refresh, Ctrl+, settings, Ctrl+Shift+S sidebar, Ctrl+1..6 pages
        _nav.KeyDown += (_, e) =>
        {
            var ctrl = Microsoft.UI.Input.InputKeyboardSource.GetKeyStateForCurrentThread(VirtualKey.Control).HasFlag(global::Windows.UI.Core.CoreVirtualKeyStates.Down);
            var shift = Microsoft.UI.Input.InputKeyboardSource.GetKeyStateForCurrentThread(VirtualKey.Shift).HasFlag(global::Windows.UI.Core.CoreVirtualKeyStates.Down);
            if (!ctrl) return;
            if (e.Key == VirtualKey.R) { _ = _state.RefreshAllAsync(true); e.Handled = true; }
            else if (e.Key == (VirtualKey)188 /* VK_OEM_COMMA */) { _openSettings(null); e.Handled = true; }
            else if (shift && e.Key == VirtualKey.S) { _nav.IsPaneOpen = !_nav.IsPaneOpen; e.Handled = true; }
            else if (e.Key == VirtualKey.Number1) { Navigate("overview", null); e.Handled = true; }
            else if (e.Key == VirtualKey.Number2) { Navigate("quotas", null); e.Handled = true; }
            else if (e.Key == VirtualKey.Number3) { Navigate("sessions", null); e.Handled = true; }
            else if (e.Key == VirtualKey.Number4) { Navigate("activity", null); e.Handled = true; }
            else if (e.Key == VirtualKey.Number5) { Navigate("costs", null); e.Handled = true; }
            else if (e.Key == VirtualKey.Number6) { Navigate("insights", null); e.Handled = true; }
        };

        Content = _nav;
        ApplyTheme();

        _state.StateChanged += () => DispatcherQueue.TryEnqueue(RenderCurrentPage);
        Closed += (_, _) => _state.SetDashboardVisible(false);
        AppWindow.Changed += (_, e) =>
        {
            if (e.DidPresenterChange && AppWindow.Presenter is OverlappedPresenter op)
            {
                if (op.State == OverlappedPresenterState.Minimized) ScheduleSuspend();
                else CancelSuspendAndResume();
            }
        };

        _nav.SelectedItem = _nav.MenuItems[1];
        _state.SetDashboardVisible(true);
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

        var presets = new (string Label, TimeRangePreset Preset)[]
        {
            ("今天", TimeRangePreset.Today),
            ("7 天", TimeRangePreset.Days7),
            ("30 天", TimeRangePreset.Days30),
            ("90 天", TimeRangePreset.Days90),
            ("全部", TimeRangePreset.All)
        };
        foreach (var (lbl, preset) in presets)
        {
            var b = new Button { Content = lbl, FontSize = 12, Padding = new Thickness(10, 4, 10, 4), Tag = preset };
            b.Click += (_, _) => { _state.SelectedRangePreset = preset; _state.SelectedBucketId = null; _ = _state.ReloadReportsAsync(); };
            _rangeBar.Children.Add(b);
        }

        // Custom date range Flyout
        var customBtn = new Button { Content = "自定义", FontSize = 12, Padding = new Thickness(10, 4, 10, 4) };
        var startPick = new DatePicker { Header = "开始日期", Date = _state.CustomStartDate };
        var endPick = new DatePicker { Header = "结束日期", Date = _state.CustomEndDate };
        var applyBtn = new Button { Content = "应用", HorizontalAlignment = HorizontalAlignment.Right };
        applyBtn.Click += (_, _) =>
        {
            _state.CustomStartDate = startPick.Date;
            _state.CustomEndDate = endPick.Date;
            _state.SelectedRangePreset = TimeRangePreset.Custom;
            customBtn.Flyout?.Hide();
            _ = _state.ReloadReportsAsync();
        };
        customBtn.Flyout = new Flyout { Content = new StackPanel { Spacing = 10, Padding = new Thickness(8), Children = { startPick, endPick, applyBtn } } };
        _rangeBar.Children.Add(customBtn);

        bar.Children.Add(_rangeBar);

        var right = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6 };
        _currencyBtn.Content = _state.Preferences.Currency == "CNY" ? "¥ CNY" : "$ USD";
        _currencyBtn.Click += (_, _) =>
        {
            _state.Preferences.Currency = _state.Preferences.Currency == "CNY" ? "USD" : "CNY";
            _currencyBtn.Content = _state.Preferences.Currency == "CNY" ? "¥ CNY" : "$ USD";
            _state.SavePreferences();
        };

        _refreshBtn.Content = new FontIcon { Glyph = "\uE72C", FontSize = 14 };
        ToolTipService.SetToolTip(_refreshBtn, "刷新数据 (Ctrl+R)");
        _refreshBtn.Click += (_, _) => _ = _state.RefreshAllAsync(true);

        var exportBtn = new Button { Content = new FontIcon { Glyph = "\uEDE1", FontSize = 14 } };
        var expMenu = new MenuFlyout();
        var ej = new MenuFlyoutItem { Text = "导出 JSON…" };
        ej.Click += async (_, _) => await ExportAsync("json");
        var ec = new MenuFlyoutItem { Text = "导出 CSV…" };
        ec.Click += async (_, _) => await ExportAsync("csv");
        expMenu.Items.Add(ej); expMenu.Items.Add(ec);
        exportBtn.Flyout = expMenu;
        ToolTipService.SetToolTip(exportBtn, "导出当前筛选数据");

        var setBtn = new Button { Content = new FontIcon { Glyph = "\uE713", FontSize = 14 } };
        ToolTipService.SetToolTip(setBtn, "设置 (Ctrl+,)");
        setBtn.Click += (_, _) => _openSettings(null);

        right.Children.Add(_currencyBtn);
        right.Children.Add(_refreshBtn);
        right.Children.Add(exportBtn);
        right.Children.Add(setBtn);
        Grid.SetColumn(right, 1);
        bar.Children.Add(right);
        return bar;
    }

    private async Task ExportAsync(string fmt)
    {
        var picker = new FileSavePicker { SuggestedFileName = $"pulse-export-{DateTime.Now:yyyy-MM-dd}" };
        picker.FileTypeChoices.Add(fmt == "json" ? "JSON" : "CSV", [fmt == "json" ? ".json" : ".csv"]);
        InitializeWithWindow.Initialize(picker, WindowNative.GetWindowHandle(this));
        var file = await picker.PickSaveFileAsync();
        if (file is null) return;
        var range = PulseDateHelpers.DateRange(_state.SelectedRangePreset, customStart: _state.CustomStartDate, customEnd: _state.CustomEndDate);
        var sel = new UsageSelection(_state.SelectedProviderFilter, _state.SelectedBucketId, _state.SelectedProjectId, _state.ProjectSearchQuery);
        var data = fmt == "json"
            ? await _state.Store.ExportJsonAsync(range.Start, range.End, sel, _state.ProjectGroups)
            : await _state.Store.ExportCsvAsync(range.Start, range.End, sel, _state.ProjectGroups);
        await File.WriteAllBytesAsync(file.Path, data);
    }

    private void RenderCurrentPage()
    {
        // Compact sidebar quota summary (Codex + Antigravity Gemini/Claude-GPT)
        var lines = new List<string>();
        foreach (var pid in new[] { ProviderId.Codex, ProviderId.Antigravity })
        {
            if (!_state.QuotaStates.TryGetValue(pid, out var st) || st.DisplayWindows.Count == 0) continue;
            var w5 = st.DisplayWindows.FirstOrDefault(w => w.WindowId == "session");
            var ww = st.DisplayWindows.FirstOrDefault(w => w.WindowId == "weekly");
            lines.Add($"{pid.Abbreviation()}  5h:{(w5?.EffectiveRemainingPercent is { } p5 ? $"{p5:F0}%" : "—")}  周:{(ww?.EffectiveRemainingPercent is { } pw ? $"{pw:F0}%" : "—")}");
        }
        _quotaCardText.Text = lines.Count > 0 ? string.Join("\n", lines) : "点击查看实时配额";
        _footerStatus.Text = $"{(_state.IsRefreshing ? "正在同步…" : $"更新于 {(_state.LastUpdatedAt?.ToLocalTime().ToString("HH:mm") ?? "—")}")} · v{_state.Updater.CurrentVersion}";

        _rangeBar.Visibility = _activePage == "quotas" ? Visibility.Collapsed : Visibility.Visible;
        _pageHost.Content = DashboardPageBuilder.BuildPage(
            _activePage, _state, Navigate,
            () => _openSettings(null),
            modelId => _openSettings($"pricing:{modelId}"));
    }

    private static NavigationViewItem MakeNavItem(string tag, string title, string glyph) => new()
    {
        Content = title,
        Tag = tag,
        Icon = new FontIcon { Glyph = glyph }
    };
}
