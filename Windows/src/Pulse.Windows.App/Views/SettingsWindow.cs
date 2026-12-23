using System.Globalization;
using Microsoft.UI;
using Microsoft.UI.Composition.SystemBackdrops;
using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Pulse.Core.Domain;
using Pulse.Core.Localization;
using Pulse.Core.Providers;
using Pulse.Core.Widgets;
using Pulse.Windows.App.FloatingWidgets;
using Pulse.Windows.App.State;
using Pulse.Windows.Services.Paths;
using Pulse.Windows.Services.System;
using Pulse.Windows.Services.Updates;
using Windows.Graphics;
using Windows.Storage.Pickers;
using WinRT.Interop;

namespace Pulse.Windows.App.Views;

/// <summary>
/// Native Fluent Settings window with all 8 sections:
/// 通用, 托盘与快速面板, 桌面小组件, 数据源与 WSL, 模型价格, 通知提醒, 软件更新 (Velopack + ECDSA), 关于与致谢.
/// </summary>
public sealed class SettingsWindow : Window
{
    private readonly PulseAppState _state;
    private readonly FloatingWidgetManager _floating;
    private readonly Action _onThemeChanged;
    private readonly NavigationView _nav;
    private readonly ContentPresenter _host = new();
    private readonly TextBlock _titleText = new() { Text = PulseLocalization.L("Pulse 设置"), FontSize = 12, Opacity = 0.78, VerticalAlignment = VerticalAlignment.Center };
    private readonly Action<PulseUpdateStatus> _onUpdateStatusChanged;
    private readonly DispatcherTimer _opacitySaveTimer = new() { Interval = TimeSpan.FromMilliseconds(250) };
    private string _section = "general";
    private string? _pricingDraft;
    private bool _isBinding;
    private bool _isClosed;

    public SettingsWindow(PulseAppState state, FloatingWidgetManager floating, string? initialSection = null, Action? onThemeChanged = null)
    {
        _state = state;
        _floating = floating;
        _onThemeChanged = onThemeChanged ?? ApplyTheme;
        _opacitySaveTimer.Tick += (_, _) =>
        {
            _opacitySaveTimer.Stop();
            _state.Preferences.Save();
        };
        _onUpdateStatusChanged = _ =>
        {
            if (!_isClosed && _section == "updates")
                DispatcherQueue.TryEnqueue(Render);
        };
        ParseSection(initialSection);

        Title = "Pulse 设置";
        SystemBackdrop = new MicaBackdrop();
        ExtendsContentIntoTitleBar = true;
        AppWindow.TitleBar.ButtonBackgroundColor = Colors.Transparent;
        AppWindow.TitleBar.ButtonInactiveBackgroundColor = Colors.Transparent;
        AppWindow.Resize(new SizeInt32(880, 640));

        _nav = new NavigationView
        {
            IsSettingsVisible = false,
            IsBackButtonVisible = NavigationViewBackButtonVisible.Collapsed,
            PaneDisplayMode = NavigationViewPaneDisplayMode.Left,
            OpenPaneLength = 190,
            IsPaneToggleButtonVisible = false
        };
        _nav.MenuItems.Add(Item("general", "通用", "\uE713"));
        _nav.MenuItems.Add(Item("tray", "托盘与快速面板", "\uE7F4"));
        _nav.MenuItems.Add(Item("widgets", "桌面小组件", "\uE71E"));
        _nav.MenuItems.Add(Item("sources", "数据源与 WSL", "\uE8B7"));
        _nav.MenuItems.Add(Item("pricing", "模型价格", "\uE8C7"));
        _nav.MenuItems.Add(Item("alerts", "通知提醒", "\uEA8F"));
        _nav.MenuItems.Add(Item("updates", "软件更新", "\uE895"));
        _nav.MenuItems.Add(Item("about", "关于与致谢", "\uE946"));

        _nav.Content = new ScrollViewer { Content = _host, Padding = new Thickness(24, 16, 24, 24) };
        _nav.SelectionChanged += (_, e) =>
        {
            if (e.SelectedItem is NavigationViewItem i && i.Tag is string t) { _section = t; Render(); }
        };

        var titleBar = new Grid
        {
            Height = 32,
            Background = new SolidColorBrush(Colors.Transparent),
            Padding = new Thickness(14, 0, 140, 0)
        };
        titleBar.Children.Add(_titleText);

        var windowRoot = new Grid();
        windowRoot.RowDefinitions.Add(new RowDefinition { Height = new GridLength(32) });
        windowRoot.RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
        windowRoot.Children.Add(titleBar);
        Grid.SetRow(_nav, 1);
        windowRoot.Children.Add(_nav);

        Content = windowRoot;
        SetTitleBar(titleBar);
        ApplyTheme();
        SelectNavItem(_section);
        _state.Updater.StatusChanged += _onUpdateStatusChanged;
        Closed += (_, _) =>
        {
            _isClosed = true;
            _opacitySaveTimer.Stop();
            _state.Updater.StatusChanged -= _onUpdateStatusChanged;
            _host.Content = null;
            SystemBackdrop = null;
            Content = null;
        };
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
    }

    public string ActiveSection => _section;
    public void ForceRenderNow() => Render();

    public void ApplyLanguage()
    {
        if (_isClosed) return;
        Title = PulseLocalization.L("Pulse 设置");
        _titleText.Text = PulseLocalization.L("Pulse 设置");
        foreach (var obj in _nav.MenuItems)
        {
            if (obj is NavigationViewItem item && item.Tag is string tag)
            {
                item.Content = tag switch
                {
                    "general" => PulseLocalization.L("通用"),
                    "tray" => PulseLocalization.L("托盘与快速面板"),
                    "widgets" => PulseLocalization.L("桌面小组件"),
                    "sources" => PulseLocalization.L("数据源与 WSL"),
                    "pricing" => PulseLocalization.L("模型价格"),
                    "alerts" => PulseLocalization.L("通知提醒"),
                    "updates" => PulseLocalization.L("软件更新"),
                    "about" => PulseLocalization.L("关于与致谢"),
                    _ => item.Content
                };
            }
        }
        Render();
    }

    public void NavigateTo(string? section)
    {
        ParseSection(section);
        SelectNavItem(_section);
        Render();
    }

    private void ParseSection(string? initialSection)
    {
        if (string.IsNullOrEmpty(initialSection)) return;
        if (initialSection.StartsWith("pricing:"))
        {
            _section = "pricing";
            var draft = initialSection["pricing:".Length..];
            _pricingDraft = string.IsNullOrEmpty(draft) ? null : draft;
        }
        else _section = initialSection;
    }

    private void SelectNavItem(string tag)
    {
        foreach (var o in _nav.MenuItems)
            if (o is NavigationViewItem i && i.Tag is string t && t == tag) { _nav.SelectedItem = i; break; }
    }

    private void Render()
    {
        if (_isBinding) return;
        _isBinding = true;
        try
        {
            _host.Content = _section switch
            {
                "tray" => BuildTraySection(),
                "widgets" => BuildWidgetsSection(),
                "sources" => BuildSourcesSection(),
                "pricing" => BuildPricingSection(),
                "alerts" => BuildAlertsSection(),
                "updates" => BuildUpdatesSection(),
                "about" => BuildAboutSection(),
                _ => BuildGeneralSection()
            };
        }
        finally
        {
            _isBinding = false;
        }
    }

    private UIElement BuildGeneralSection()
    {
        var p = new StackPanel { Spacing = 14 };
        p.Children.Add(TitleBlock("通用设置"));

        var loginToggle = new ToggleSwitch { Header = "开机自启动（静默驻留托盘）", IsOn = LaunchAtStartupService.IsEnabled };
        loginToggle.Toggled += (_, _) => { if (_isBinding) return; try { LaunchAtStartupService.SetEnabled(loginToggle.IsOn); } catch { } };
        p.Children.Add(loginToggle);

        var wakeToggle = new ToggleSwitch { Header = "系统从睡眠唤醒后立即刷新", IsOn = _state.Preferences.WakeRefreshEnabled };
        wakeToggle.Toggled += (_, _) => { if (_isBinding) return; _state.Preferences.WakeRefreshEnabled = wakeToggle.IsOn; _state.SavePreferences(); };
        p.Children.Add(wakeToggle);

        var intervalBox = new ComboBox { Header = "后台刷新间隔", ItemsSource = new[] { "60 秒（推荐）", "120 秒", "300 秒", "900 秒", "1800 秒" } };
        intervalBox.SelectedIndex = _state.Preferences.RefreshIntervalSeconds switch { <= 60 => 0, <= 120 => 1, <= 300 => 2, <= 900 => 3, _ => 4 };
        intervalBox.SelectionChanged += (_, _) =>
        {
            if (_isBinding) return;
            _state.Preferences.RefreshIntervalSeconds = intervalBox.SelectedIndex switch { 1 => 120, 2 => 300, 3 => 900, 4 => 1800, _ => 60 };
            _state.SavePreferences(); _state.RestartCadence();
        };
        p.Children.Add(intervalBox);

        var themeBox = new ComboBox { Header = "外观主题", ItemsSource = new[] { "跟随系统", "浅色", "深色" } };
        themeBox.SelectedIndex = _state.Preferences.AppearanceMode switch { "light" => 1, "dark" => 2, _ => 0 };
        themeBox.SelectionChanged += (_, _) =>
        {
            if (_isBinding) return;
            _state.Preferences.AppearanceMode = themeBox.SelectedIndex switch { 1 => "light", 2 => "dark", _ => "system" };
            _state.SavePreferences();
            _onThemeChanged();
        };
        p.Children.Add(themeBox);

        var unitBox = new ComboBox { Header = "Token 数字单位", ItemsSource = new[] { "英文 (K/M/B)", "中文 (万/亿)", "完整数字" } };
        unitBox.SelectedIndex = _state.Preferences.TokenUnitStyle switch { "chinese" => 1, "full" => 2, _ => 0 };
        unitBox.SelectionChanged += (_, _) =>
        {
            if (_isBinding) return;
            _state.Preferences.TokenUnitStyle = unitBox.SelectedIndex switch { 1 => "chinese", 2 => "full", _ => "english" };
            _state.SavePreferences();
        };
        p.Children.Add(unitBox);

        var langBox = new ComboBox
        {
            Header = PulseLocalization.L("语言 / Language"),
            ItemsSource = new[] { AppLanguage.System.Label(), AppLanguage.Chinese.Label(), AppLanguage.English.Label() },
            SelectedIndex = _state.Preferences.LanguageEnum switch { AppLanguage.Chinese => 1, AppLanguage.English => 2, _ => 0 }
        };
        langBox.SelectionChanged += (_, _) =>
        {
            if (_isBinding) return;
            var chosen = langBox.SelectedIndex switch { 1 => AppLanguage.Chinese, 2 => AppLanguage.English, _ => AppLanguage.System };
            _state.SetLanguage(chosen);
        };
        p.Children.Add(langBox);

        var shareToggle = new ToggleSwitch { Header = "导出只读 usage.json（不含密钥与对话内容）", IsOn = _state.Preferences.SharingEnabled };
        shareToggle.Toggled += (_, _) =>
        {
            _state.Preferences.SharingEnabled = shareToggle.IsOn;
            if (shareToggle.IsOn) _state.WriteSharedUsageJsonIfEnabled();
            else Pulse.Core.Sharing.UsageSharingExporter.Remove();
            _state.SavePreferences();
        };
        p.Children.Add(shareToggle);
        return p;
    }

    private UIElement BuildTraySection()
    {
        var p = new StackPanel { Spacing = 14 };
        p.Children.Add(TitleBlock("托盘与快速面板"));

        string ComputePreviewText()
        {
            var densityNow = _state.Preferences.TrayDensityEnum;
            var now = DateTimeOffset.Now;
            var previewEntries = new List<TrayTooltipEntry>();
            foreach (var raw in _state.Preferences.ProviderOrder)
            {
                if (!_state.Preferences.TrayVisibleProviders.Contains(raw)) continue;
                var pid = ProviderIdExtensions.Parse(raw);
                if (!pid.HasValue || !_state.QuotaStates.TryGetValue(pid.Value, out var st)) continue;
                var w5 = st.DisplayWindows.FirstOrDefault(w => w.WindowId == "session") ?? st.DisplayWindows.FirstOrDefault();
                if (w5 is null) continue;
                string? acctLabel = null;
                if (pid.Value == ProviderId.Codex && _state.SelectedCodexAccountId is { } selId)
                {
                    var acct = _state.CodexAccounts.Accounts.FirstOrDefault(a => string.Equals(a.Id, selId, StringComparison.OrdinalIgnoreCase));
                    acctLabel = acct?.DisplayName(_state.Preferences.CodexAccountNotes);
                }
                var isStale = st.Health.Status == ProviderHealthStatus.Stale;
                previewEntries.Add(new TrayTooltipEntry(pid.Value.Abbreviation(), acctLabel, w5.EffectiveRemainingPercent, w5.ResetsAt, !isStale ? w5.ProjectedExhaustion() : null, !isStale && w5.IsAtRisk(now), isStale));
            }
            if (previewEntries.Count == 0)
            {
                previewEntries.Add(new TrayTooltipEntry("Codex", "个人", 74, now.AddHours(4).AddMinutes(12), now.AddHours(2), true, false));
                previewEntries.Add(new TrayTooltipEntry("AG", null, 85, now.AddHours(3), null, false, false));
            }
            return TrayTooltipFormatter.FormatMultiline(
                PulseDateHelpers.FormatCompactTokens(_state.TodaySummary.TotalTokens > 0 ? _state.TodaySummary.TotalTokens : 561_900_000, _state.Preferences.TokenUnitEnum),
                previewEntries,
                densityNow,
                _state.Preferences.ShowRemainingMode,
                _state.Preferences.ShowCodexAccountLabel(densityNow),
                now);
        }

        var density = _state.Preferences.TrayDensityEnum;
        var previewTextBlock = new TextBlock { Text = ComputePreviewText(), FontSize = 12, FontFamily = new FontFamily("Consolas"), TextWrapping = TextWrapping.Wrap };
        var acctToggle = new ToggleSwitch
        {
            Header = $"显示 Codex 账号名称（当前「{density.Label()}」档位独立记忆）",
            IsOn = _state.Preferences.ShowCodexAccountLabel(density)
        };

        void RefreshPreviewInPlace()
        {
            var curDensity = _state.Preferences.TrayDensityEnum;
            _isBinding = true;
            try
            {
                acctToggle.Header = $"显示 Codex 账号名称（当前「{curDensity.Label()}」档位独立记忆）";
                acctToggle.IsOn = _state.Preferences.ShowCodexAccountLabel(curDensity);
            }
            finally { _isBinding = false; }
            previewTextBlock.Text = ComputePreviewText();
        }

        var modeBox = new ComboBox { Header = "百分比口径", ItemsSource = new[] { "剩余比例", "已用比例" }, SelectedIndex = _state.Preferences.ShowRemainingMode ? 0 : 1 };
        modeBox.SelectionChanged += (_, _) =>
        {
            if (_isBinding) return;
            _state.Preferences.ShowRemainingMode = modeBox.SelectedIndex == 0;
            _state.SavePreferences();
            RefreshPreviewInPlace();
        };
        p.Children.Add(modeBox);

        var densityBox = new ComboBox
        {
            Header = "显示密度",
            ItemsSource = new[] { "标准", "精简", "极简（省略百分号与沙漏）" },
            SelectedIndex = density switch { TrayDisplayDensity.Compact => 1, TrayDisplayDensity.Minimal => 2, _ => 0 }
        };
        densityBox.SelectionChanged += (_, _) =>
        {
            if (_isBinding) return;
            var next = densityBox.SelectedIndex switch { 1 => TrayDisplayDensity.Compact, 2 => TrayDisplayDensity.Minimal, _ => TrayDisplayDensity.Standard };
            _state.Preferences.TrayDensity = next.ToIdString();
            _state.Preferences.CompactTray = next != TrayDisplayDensity.Standard;
            _state.SavePreferences();
            RefreshPreviewInPlace();
        };
        p.Children.Add(densityBox);

        var iconStyleBox = new ComboBox
        {
            Header = PulseLocalization.L("托盘图标样式"),
            ItemsSource = new[] { PulseLocalization.L("品牌标志"), PulseLocalization.L("字母缩写"), PulseLocalization.L("仅文字") },
            SelectedIndex = _state.Preferences.TrayIconStyleEnum switch { TrayIconStyle.Letters => 1, TrayIconStyle.None => 2, _ => 0 }
        };
        iconStyleBox.SelectionChanged += (_, _) =>
        {
            if (_isBinding) return;
            _state.Preferences.TrayIconStyle = iconStyleBox.SelectedIndex switch { 1 => "letters", 2 => "none", _ => "logo" };
            _state.SavePreferences();
        };
        var todayStatsBox = new ComboBox
        {
            Header = PulseLocalization.L("今日统计显示"),
            ItemsSource = new[] { PulseLocalization.L("Token 与费用"), PulseLocalization.L("仅 Token"), PulseLocalization.L("仅费用") },
            SelectedIndex = _state.Preferences.TrayTodayStatsEnum switch { TrayTodayStatsMode.Tokens => 1, TrayTodayStatsMode.Cost => 2, _ => 0 }
        };
        todayStatsBox.SelectionChanged += (_, _) =>
        {
            if (_isBinding) return;
            _state.Preferences.TrayTodayStats = todayStatsBox.SelectedIndex switch { 1 => "tokens", 2 => "cost", _ => "tokensAndCost" };
            _state.SavePreferences();
        };
        var symbolBox = new ComboBox
        {
            Header = PulseLocalization.L("托盘符号风格"),
            ItemsSource = new[] { PulseLocalization.L("柱状条"), PulseLocalization.L("波形"), PulseLocalization.L("仪表"), PulseLocalization.L("圆环") },
            SelectedIndex = _state.Preferences.TraySymbolEnum switch { TraySymbolStyle.Wave => 1, TraySymbolStyle.Gauge => 2, TraySymbolStyle.Ring => 3, _ => 0 }
        };
        symbolBox.SelectionChanged += (_, _) =>
        {
            if (_isBinding) return;
            _state.Preferences.TraySymbol = symbolBox.SelectedIndex switch { 1 => "wave", 2 => "gauge", 3 => "ring", _ => "bars" };
            _state.SavePreferences();
        };
        p.Children.Add(new StackPanel { Orientation = Orientation.Horizontal, Spacing = 12, Children = { iconStyleBox, todayStatsBox, symbolBox } });

        acctToggle.Toggled += (_, _) =>
        {
            if (_isBinding) return;
            _state.Preferences.SetShowCodexAccountLabel(_state.Preferences.TrayDensityEnum, acctToggle.IsOn);
            _state.SavePreferences();
            RefreshPreviewInPlace();
        };
        p.Children.Add(acctToggle);

        var previewCard = new Border
        {
            CornerRadius = new CornerRadius(8),
            Padding = new Thickness(12),
            Background = Application.Current.Resources.TryGetValue("CardBackgroundFillColorDefaultBrush", out var cb) && cb is Brush b ? b : new SolidColorBrush(global::Windows.UI.Color.FromArgb(22, 128, 128, 128)),
            BorderBrush = Application.Current.Resources.TryGetValue("CardStrokeColorDefaultBrush", out var sb) && sb is Brush br ? br : new SolidColorBrush(global::Windows.UI.Color.FromArgb(40, 128, 128, 128)),
            BorderThickness = new Thickness(1),
            Child = new StackPanel
            {
                Spacing = 4,
                Children =
                {
                    new TextBlock { Text = "实时托盘悬停预览（多行 · 含重置与预计用尽）", FontSize = 11, Opacity = 0.68 },
                    previewTextBlock
                }
            }
        };
        p.Children.Add(previewCard);

        p.Children.Add(new TextBlock { Text = PulseLocalization.L("追踪、常显与卡片顺序"), FontWeight = FontWeights.SemiBold, Margin = new Thickness(0, 8, 0, 0) });
        var orderedProviders = _state.Preferences.SnapshotProviderOrder()
            .Select(ProviderIdExtensions.Parse)
            .Where(x => x.HasValue && x.Value != ProviderId.Doubao)
            .Select(x => x!.Value)
            .ToList();
        for (var idx = 0; idx < orderedProviders.Count; idx++)
        {
            var pid = orderedProviders[idx];
            var idStr = pid.ToIdString();
            var row = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 12 };
            var tr = new CheckBox { Content = $"{pid.DisplayName()} · {PulseLocalization.L("追踪")}", IsChecked = _state.Preferences.TrackedProviders.Contains(idStr), Width = 200 };
            tr.Click += (_, _) =>
            {
                if (tr.IsChecked == true && !_state.Preferences.TrackedProviders.Contains(idStr)) _state.Preferences.TrackedProviders.Add(idStr);
                else if (tr.IsChecked == false) _state.Preferences.TrackedProviders.Remove(idStr);
                _state.SavePreferences();
                RefreshPreviewInPlace();
            };
            var pin = new CheckBox { Content = PulseLocalization.L("快速面板常显"), IsChecked = _state.Preferences.TrayVisibleProviders.Contains(idStr), Width = 140 };
            pin.Click += (_, _) =>
            {
                if (pin.IsChecked == true && !_state.Preferences.TrayVisibleProviders.Contains(idStr)) _state.Preferences.TrayVisibleProviders.Add(idStr);
                else if (pin.IsChecked == false) _state.Preferences.TrayVisibleProviders.Remove(idStr);
                _state.SavePreferences();
                RefreshPreviewInPlace();
            };
            var upBtn = new Button { Content = "↑", FontSize = 11, Padding = new Thickness(6, 2, 6, 2), IsEnabled = idx > 0 };
            var dnBtn = new Button { Content = "↓", FontSize = 11, Padding = new Thickness(6, 2, 6, 2), IsEnabled = idx < orderedProviders.Count - 1 };
            var captured = pid;
            upBtn.Click += (_, _) => { _state.MoveProviderOrder(captured, -1); Render(); };
            dnBtn.Click += (_, _) => { _state.MoveProviderOrder(captured, 1); Render(); };
            row.Children.Add(tr); row.Children.Add(pin); row.Children.Add(upBtn); row.Children.Add(dnBtn);
            p.Children.Add(row);
        }

        if (_state.CodexAccounts.Accounts.Count > 1)
        {
            p.Children.Add(new TextBlock { Text = PulseLocalization.L("托盘显示的 Codex 账号"), FontWeight = FontWeights.SemiBold, Margin = new Thickness(0, 8, 0, 0) });
            foreach (var acct in _state.CodexAccounts.Accounts)
            {
                var aid = acct.Id;
                var acctCb = new CheckBox
                {
                    Content = $"{acct.DisplayName(_state.Preferences.CodexAccountNotes)} ({acct.ShortId})",
                    IsChecked = _state.Preferences.TrayCodexAccounts.Count == 0 || _state.Preferences.TrayCodexAccounts.Contains(aid, StringComparer.OrdinalIgnoreCase)
                };
                acctCb.Click += (_, _) =>
                {
                    var list = _state.Preferences.TrayCodexAccounts.ToList();
                    if (acctCb.IsChecked == true && !list.Contains(aid, StringComparer.OrdinalIgnoreCase)) list.Add(aid);
                    else if (acctCb.IsChecked == false) list.RemoveAll(x => string.Equals(x, aid, StringComparison.OrdinalIgnoreCase));
                    _state.Preferences.TrayCodexAccounts = list;
                    _state.SavePreferences();
                    RefreshPreviewInPlace();
                };
                p.Children.Add(acctCb);
            }
        }
        return p;
    }

    private UIElement BuildWidgetsSection()
    {
        var p = new StackPanel { Spacing = 14 };
        p.Children.Add(TitleBlock("桌面小组件与 Windows 11 Widgets"));
        p.Children.Add(new TextBlock
        {
            Text = "Windows 11 原生小组件通过 PulseWidgetProvider.exe 接入系统小组件面板（共享缓存 JSON，零重复扫描）。如需传统桌面悬浮卡片，可开启下方开关（默认关闭，关闭时不创建任何额外窗口或常驻进程）。",
            FontSize = 12, Opacity = 0.72, TextWrapping = TextWrapping.Wrap
        });

        var winWidgetsRow = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
        var regBtn = new Button { Content = "注册 Windows 11 系统小组件" };
        var regStatus = new TextBlock { FontSize = 11, Opacity = 0.72, VerticalAlignment = VerticalAlignment.Center };
        regBtn.Click += (_, _) =>
        {
            try
            {
                var script = Path.Combine(AppContext.BaseDirectory, "register-win11-widgets.ps1");
                if (!File.Exists(script)) { regStatus.Text = "未找到 register-win11-widgets.ps1（便携版请从发布包运行）"; return; }
                var shell = _state.Runner.FindExecutable("pwsh") ?? "powershell.exe";
                global::System.Diagnostics.Process.Start(new global::System.Diagnostics.ProcessStartInfo(shell, $"-ExecutionPolicy Bypass -File \"{script}\"") { UseShellExecute = true });
                regStatus.Text = PulseLocalization.L("已启动系统小组件注册（需要开发者模式）");
            }
            catch (Exception ex) { regStatus.Text = $"启动失败：{ex.Message}"; }
        };
        winWidgetsRow.Children.Add(regBtn);
        winWidgetsRow.Children.Add(regStatus);
        p.Children.Add(winWidgetsRow);

        var masterToggle = new ToggleSwitch { Header = "启用桌面悬浮小组件（默认关闭）", IsOn = _state.Preferences.FloatingWidgetsEnabled };
        masterToggle.Toggled += (_, _) =>
        {
            _state.Preferences.FloatingWidgetsEnabled = masterToggle.IsOn;
            _state.SavePreferences();
            _floating.SyncWithPreferences();
            Render();
        };
        p.Children.Add(masterToggle);

        foreach (var cfg in _state.Preferences.FloatingWidgets)
        {
            var kind = Pulse.Core.Widgets.PulseWidgetKindExtensions.Parse(cfg.KindId);
            var row = new Grid { ColumnSpacing = 12 };
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(170) });
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(110) });
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(120) });
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

            var cb = new CheckBox { Content = kind.DisplayName(), IsChecked = cfg.Enabled, IsEnabled = _state.Preferences.FloatingWidgetsEnabled };
            cb.Click += (_, _) => { cfg.Enabled = cb.IsChecked == true; _state.SavePreferences(); _floating.SyncWithPreferences(); };

            var sz = new ComboBox { ItemsSource = new[] { "小", "中", "大" }, SelectedIndex = cfg.Size switch { "medium" => 1, "large" => 2, _ => 0 }, IsEnabled = _state.Preferences.FloatingWidgetsEnabled };
            sz.SelectionChanged += (_, _) =>
            {
                (cfg.Size, cfg.Width, cfg.Height) = sz.SelectedIndex switch
                {
                    1 => ("medium", 340, 190),
                    2 => ("large", 380, 320),
                    _ => ("small", 190, 165)
                };
                _state.SavePreferences(); _floating.SyncWithPreferences();
            };

            var op = new Slider { Minimum = 0.45, Maximum = 1.0, StepFrequency = 0.05, Value = cfg.Opacity, IsEnabled = _state.Preferences.FloatingWidgetsEnabled };
            op.ValueChanged += (_, _) =>
            {
                if (_isBinding) return;
                cfg.Opacity = op.Value;
                _floating.SyncWithPreferences();
                _opacitySaveTimer.Stop();
                _opacitySaveTimer.Start();
            };

            var lk = new CheckBox { Content = "锁定位置", IsChecked = cfg.Locked, IsEnabled = _state.Preferences.FloatingWidgetsEnabled };
            lk.Click += (_, _) => { cfg.Locked = lk.IsChecked == true; _state.SavePreferences(); _floating.SyncWithPreferences(); };

            Grid.SetColumn(sz, 1); Grid.SetColumn(op, 2); Grid.SetColumn(lk, 3);
            row.Children.Add(cb); row.Children.Add(sz); row.Children.Add(op); row.Children.Add(lk);
            p.Children.Add(row);
        }
        return p;
    }

    private UIElement BuildSourcesSection()
    {
        var p = new StackPanel { Spacing = 14 };
        p.Children.Add(TitleBlock("数据源、凭据与 WSL 兼容"));

        var autoAuth = new ToggleSwitch { Header = "只读复用本机已登录会话凭据（Codex / Antigravity / Claude）", IsOn = _state.Preferences.AutoAuthEnabled };
        autoAuth.Toggled += (_, _) => { _state.Preferences.AutoAuthEnabled = autoAuth.IsOn; _state.SavePreferences(); };
        p.Children.Add(autoAuth);

        var codexOnline = new ToggleSwitch { Header = "Codex · 只读查询实时额度与重置卡（不兑换、不改写登录信息）", IsOn = _state.Preferences.CodexOnlineOptIn };
        codexOnline.Toggled += (_, _) => { _state.Preferences.CodexOnlineOptIn = codexOnline.IsOn; _state.SavePreferences(); };
        p.Children.Add(codexOnline);

        // Claude Code & Desktop data sources (v3.2.0 — online defaults OFF)
        p.Children.Add(new TextBlock { Text = "Claude Code / Claude Desktop", FontWeight = FontWeights.SemiBold, Margin = new Thickness(0, 6, 0, 0) });
        var claudeOnline = new ToggleSwitch { Header = PulseLocalization.L("允许 Claude 在线额度查询"), IsOn = _state.Preferences.ClaudeOnlineOptIn };
        claudeOnline.Toggled += (_, _) => { _state.Preferences.ClaudeOnlineOptIn = claudeOnline.IsOn; _state.SavePreferences(); _ = _state.RefreshProviderAsync(ProviderId.Claude, true); };
        var claudeDesktop = new ToggleSwitch { Header = PulseLocalization.L("检测 Claude Desktop 会话"), IsOn = _state.Preferences.ClaudeDetectDesktop };
        claudeDesktop.Toggled += (_, _) => { _state.Preferences.ClaudeDetectDesktop = claudeDesktop.IsOn; _state.SavePreferences(); _ = _state.RefreshProviderAsync(ProviderId.Claude, true); };
        var claudeCache = new ToggleSwitch { Header = PulseLocalization.L("读取本机额度缓存"), IsOn = _state.Preferences.ClaudeReadUsageCache };
        claudeCache.Toggled += (_, _) => { _state.Preferences.ClaudeReadUsageCache = claudeCache.IsOn; _state.SavePreferences(); _ = _state.RefreshProviderAsync(ProviderId.Claude, true); };
        var copySlBtn = new Button { Content = PulseLocalization.L("复制 StatusLine 配置") };
        var slStatus = new TextBlock { FontSize = 11, Opacity = 0.72, VerticalAlignment = VerticalAlignment.Center };
        copySlBtn.Click += (_, _) =>
        {
            var exe = Environment.ProcessPath ?? "Pulse.exe";
            var json = $"{{\n  \"statusLine\": {{\n    \"type\": \"command\",\n    \"command\": \"\\\"{exe.Replace("\\", "\\\\")}\\\" --claude-statusline\"\n  }}\n}}";
            try
            {
                var dp = new global::Windows.ApplicationModel.DataTransfer.DataPackage();
                dp.SetText(json);
                global::Windows.ApplicationModel.DataTransfer.Clipboard.SetContent(dp);
                slStatus.Text = PulseLocalization.L("已复制配置");
            }
            catch { }
        };
        p.Children.Add(claudeOnline);
        p.Children.Add(claudeDesktop);
        p.Children.Add(claudeCache);
        p.Children.Add(new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, Children = { copySlBtn, slStatus } });

        // Claude extra log directories
        var extraRoots = _state.Preferences.SnapshotClaudeExtraRoots();
        var addRootBox = new TextBox { Header = PulseLocalization.L("额外 Claude 日志目录"), PlaceholderText = @"例如：D:\logs\claude-projects", MinWidth = 280 };
        var addRootBtn = new Button { Content = PulseLocalization.L("添加"), VerticalAlignment = VerticalAlignment.Bottom };
        addRootBtn.Click += (_, _) =>
        {
            var val = addRootBox.Text.Trim();
            if (string.IsNullOrEmpty(val)) return;
            if (!_state.Preferences.ClaudeExtraLogRoots.Contains(val, StringComparer.OrdinalIgnoreCase))
            {
                _state.Preferences.ClaudeExtraLogRoots.Add(val);
                _state.SavePreferences();
                Render();
            }
        };
        p.Children.Add(new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, Children = { addRootBox, addRootBtn } });
        foreach (var root in extraRoots)
        {
            var rVal = root;
            var rmBtn = new Button { Content = PulseLocalization.L("移除"), FontSize = 11, Padding = new Thickness(8, 2, 8, 2) };
            rmBtn.Click += (_, _) =>
            {
                _state.Preferences.ClaudeExtraLogRoots.RemoveAll(x => string.Equals(x, rVal, StringComparison.OrdinalIgnoreCase));
                _state.SavePreferences();
                Render();
            };
            p.Children.Add(new StackPanel
            {
                Orientation = Orientation.Horizontal,
                Spacing = 8,
                Children = { new TextBlock { Text = rVal, FontSize = 11, Opacity = 0.78, VerticalAlignment = VerticalAlignment.Center }, rmBtn }
            });
        }

        // Antigravity quota pool visibility toggles
        p.Children.Add(new TextBlock { Text = PulseLocalization.L("Antigravity 显示额度池"), FontWeight = FontWeights.SemiBold, Margin = new Thickness(0, 6, 0, 0) });
        var hiddenPools = _state.Preferences.SnapshotHiddenAgPools();
        var poolRow = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 16 };
        foreach (var (poolId, poolLabel) in new[] { ("gemini", "Gemini"), ("3p", "Claude / GPT"), ("argon", "Argon") })
        {
            var id = poolId;
            var pcb = new CheckBox { Content = poolLabel, IsChecked = !hiddenPools.Contains(id, StringComparer.OrdinalIgnoreCase) };
            pcb.Click += (_, _) => _state.ToggleAntigravityPool(id, pcb.IsChecked == true);
            poolRow.Children.Add(pcb);
        }
        p.Children.Add(poolRow);

        // Custom data directories (persisted in Preferences.CustomPaths)
        p.Children.Add(new TextBlock { Text = PulseLocalization.L("自定义数据目录（留空则自动发现）"), FontWeight = FontWeights.SemiBold, Margin = new Thickness(0, 6, 0, 0) });
        var cp = _state.Preferences.CustomPaths;
        TextBox PathField(string header, string? value, Action<string?> assign)
        {
            var tb = new TextBox { Header = header, Text = value ?? "", PlaceholderText = "" };
            tb.LostFocus += (_, _) => { assign(string.IsNullOrWhiteSpace(tb.Text) ? null : tb.Text.Trim()); _state.Preferences.Save(); };
            return tb;
        }
        p.Children.Add(PathField(PulseLocalization.L("Codex 主目录"), cp.CodexHome, v => cp.CodexHome = v));
        p.Children.Add(PathField(PulseLocalization.L("Antigravity 主目录"), cp.AntigravityHome, v => cp.AntigravityHome = v));
        p.Children.Add(PathField(PulseLocalization.L("DeepSeek (DSH) 主目录"), cp.DeepSeekHome, v => cp.DeepSeekHome = v));
        p.Children.Add(PathField(PulseLocalization.L("Claude 主目录"), cp.ClaudeHome, v => cp.ClaudeHome = v));
        p.Children.Add(PathField(PulseLocalization.L("Gemini 主目录"), cp.GeminiHome, v => cp.GeminiHome = v));
        p.Children.Add(PathField(PulseLocalization.L("OpenCode 主目录"), cp.OpenCodeHome, v => cp.OpenCodeHome = v));
        p.Children.Add(PathField(PulseLocalization.L("agy CLI 路径"), cp.AgyCliPath, v => cp.AgyCliPath = v));

        var wslBox = new ComboBox { Header = "WSL 扫描模式", ItemsSource = new[] { "自动合并（Windows 原生 + WSL）", "仅 Windows 原生目录", "仅 WSL 发行版" } };
        wslBox.SelectedIndex = _state.Preferences.WslMode switch { WslScanMode.WindowsOnly => 1, WslScanMode.WslOnly => 2, _ => 0 };
        wslBox.SelectionChanged += (_, _) =>
        {
            _state.Preferences.WslMode = wslBox.SelectedIndex switch { 1 => WslScanMode.WindowsOnly, 2 => WslScanMode.WslOnly, _ => WslScanMode.AutoUnion };
            _state.SavePreferences();
        };
        p.Children.Add(wslBox);

        var agyWatch = new TextBox { Header = "Antigravity 持续读取额度 JSON 文件（可选）", Text = _state.Preferences.AntigravityWatchFile, PlaceholderText = @"例如：C:\Users\you\.gemini\antigravity-usage.json" };
        agyWatch.LostFocus += (_, _) => { _state.Preferences.AntigravityWatchFile = agyWatch.Text.Trim(); _state.Preferences.Save(); };
        p.Children.Add(agyWatch);

        // v2.7.0 Codex account pin selector
        if (_state.CodexAccounts.Accounts.Count > 0)
        {
            var acctItems = new List<string> { "自动跟随当前账号" };
            acctItems.AddRange(_state.CodexAccounts.Accounts.Select(a => $"{a.DisplayName(_state.Preferences.CodexAccountNotes)} ({a.ShortId})"));
            var selIdx = 0;
            if (!string.IsNullOrEmpty(_state.Preferences.CodexPinnedAccountId))
            {
                var found = _state.CodexAccounts.Accounts.ToList().FindIndex(a => string.Equals(a.Id, _state.Preferences.CodexPinnedAccountId, StringComparison.OrdinalIgnoreCase));
                if (found >= 0) selIdx = found + 1;
            }
            var codexPinBox = new ComboBox { Header = "菜单栏 / 侧栏 / 小组件 Codex 账号", ItemsSource = acctItems, SelectedIndex = selIdx };
            codexPinBox.SelectionChanged += (_, _) =>
            {
                var target = codexPinBox.SelectedIndex <= 0 ? null : _state.CodexAccounts.Accounts[codexPinBox.SelectedIndex - 1].Id;
                _state.SelectCodexAccountPin(target);
            };
            p.Children.Add(codexPinBox);
        }

        // v3.0.0 Custom Credits Gateway budget settings
        p.Children.Add(new TextBlock { Text = "自定义积分网关预算（v3.0）", FontWeight = FontWeights.SemiBold, Margin = new Thickness(0, 8, 0, 0) });
        var gwUrl = new TextBox { Header = "网关地址（如 https://gateway.example.com）", Text = _state.Preferences.CustomGatewayUrl };
        gwUrl.LostFocus += (_, _) => { _state.Preferences.CustomGatewayUrl = gwUrl.Text.Trim(); _state.Preferences.Save(); };
        var gwName = new TextBox { Header = "显示名称", Text = _state.Preferences.CustomGatewayName };
        gwName.LostFocus += (_, _) => { _state.Preferences.CustomGatewayName = gwName.Text.Trim(); _state.Preferences.Save(); };
        var gwBudgets = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
        var gwDay = new TextBox { Header = "日预算 (Credit)", Text = _state.Preferences.CustomGatewayDailyLimit, PlaceholderText = "留空不设上限", Width = 130 };
        gwDay.LostFocus += (_, _) => { _state.Preferences.CustomGatewayDailyLimit = gwDay.Text.Trim(); _state.Preferences.Save(); };
        var gwWeek = new TextBox { Header = "周预算 (Credit)", Text = _state.Preferences.CustomGatewayWeeklyLimit, PlaceholderText = "留空", Width = 130 };
        gwWeek.LostFocus += (_, _) => { _state.Preferences.CustomGatewayWeeklyLimit = gwWeek.Text.Trim(); _state.Preferences.Save(); };
        var gwMonth = new TextBox { Header = "月预算 (Credit)", Text = _state.Preferences.CustomGatewayMonthlyLimit, PlaceholderText = "留空", Width = 130 };
        gwMonth.LostFocus += (_, _) => { _state.Preferences.CustomGatewayMonthlyLimit = gwMonth.Text.Trim(); _state.Preferences.Save(); };
        gwBudgets.Children.Add(gwDay); gwBudgets.Children.Add(gwWeek); gwBudgets.Children.Add(gwMonth);

        var gwDerive = new ToggleSwitch { Header = "空白周/月预算按日预算 × 周期天数推算", IsOn = _state.Preferences.CustomGatewayDeriveLimits };
        gwDerive.Toggled += (_, _) => { _state.Preferences.CustomGatewayDeriveLimits = gwDerive.IsOn; _state.SavePreferences(); };

        var gwCycle = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 10 };
        var gwWeekStart = new ComboBox { Header = "周起点", ItemsSource = new[] { "周日", "周一", "周二", "周三", "周四", "周五", "周六" }, SelectedIndex = Math.Clamp(_state.Preferences.CustomGatewayWeekStart - 1, 0, 6) };
        gwWeekStart.SelectionChanged += (_, _) => { _state.Preferences.CustomGatewayWeekStart = gwWeekStart.SelectedIndex + 1; _state.SavePreferences(); };
        var gwMonthStart = new TextBox { Header = "月起点 (1–28)", Text = _state.Preferences.CustomGatewayMonthStart.ToString(CultureInfo.InvariantCulture), Width = 110 };
        gwMonthStart.LostFocus += (_, _) => { if (int.TryParse(gwMonthStart.Text, out var ms)) { _state.Preferences.CustomGatewayMonthStart = Math.Clamp(ms, 1, 28); _state.SavePreferences(); } };
        var gwTz = new ComboBox { Header = "结算时区", ItemsSource = new[] { "UTC+8", "本机时区" }, SelectedIndex = string.Equals(_state.Preferences.CustomGatewayTimeZone, "local", StringComparison.OrdinalIgnoreCase) ? 1 : 0 };
        gwTz.SelectionChanged += (_, _) => { _state.Preferences.CustomGatewayTimeZone = gwTz.SelectedIndex == 1 ? "local" : "UTC+8"; _state.SavePreferences(); };
        gwCycle.Children.Add(gwWeekStart); gwCycle.Children.Add(gwMonthStart); gwCycle.Children.Add(gwTz);

        p.Children.Add(gwUrl); p.Children.Add(gwName); p.Children.Add(gwBudgets); p.Children.Add(gwDerive); p.Children.Add(gwCycle);

        p.Children.Add(new TextBlock { Text = "安全凭据（存入 Windows 凭据管理器 / DPAPI，禁止明文落盘）", FontWeight = FontWeights.SemiBold, Margin = new Thickness(0, 8, 0, 0) });
        p.Children.Add(SecretField("Codex OAuth Access Token（可选）", "codex.oauth.accessToken"));
        p.Children.Add(SecretField("Antigravity Access Token（可选）", "antigravity.oauth.accessToken"));
        p.Children.Add(SecretField("DeepSeek API Key（仅可选查余额）", "deepseek.apiKey"));
        p.Children.Add(SecretField("Command Code API Key", "commandCode.apiKey"));
        p.Children.Add(SecretField("Token Harbor API Key", "tokenHarbor.apiKey"));
        p.Children.Add(SecretField("自定义积分网关 API Key", "customCredits.apiKey"));
        return p;
    }

    private UIElement SecretField(string label, string key)
    {
        var row = new Grid { ColumnSpacing = 8 };
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        var box = new PasswordBox { Header = label, Password = _state.Credentials.Read(key) ?? "" };
        var save = new Button { Content = "保存", VerticalAlignment = VerticalAlignment.Bottom };
        save.Click += (_, _) => _state.Credentials.Write(key, box.Password);
        Grid.SetColumn(save, 1);
        row.Children.Add(box); row.Children.Add(save);
        return row;
    }

    private UIElement BuildPricingSection()
    {
        var p = new StackPanel { Spacing = 12 };
        p.Children.Add(TitleBlock("模型价格与自定义覆盖"));

        var modelBox = new TextBox { Header = "模型名称", Text = _pricingDraft ?? "", PlaceholderText = "如 codex-auto-review" };
        var inBox = new TextBox { Header = "输入 ($/MTok)", Text = "0", MinWidth = 120 };
        var outBox = new TextBox { Header = "输出 ($/MTok)", Text = "0", MinWidth = 120 };
        var crBox = new TextBox { Header = "缓存读 ($/MTok)", Text = "0", MinWidth = 120 };
        var saveBtn = new Button { Content = PulseLocalization.L("保存自定义价格") };
        var priceStatus = new TextBlock { FontSize = 11, Opacity = 0.72, VerticalAlignment = VerticalAlignment.Center };
        saveBtn.Click += async (_, _) =>
        {
            try
            {
                if (string.IsNullOrWhiteSpace(modelBox.Text)) { priceStatus.Text = PulseLocalization.L("请填写模型名称"); return; }
                double.TryParse(inBox.Text, NumberStyles.Float, CultureInfo.InvariantCulture, out var i);
                double.TryParse(outBox.Text, NumberStyles.Float, CultureInfo.InvariantCulture, out var o);
                double.TryParse(crBox.Text, NumberStyles.Float, CultureInfo.InvariantCulture, out var c);
                var rec = new CustomPricingRecord($"custom:{modelBox.Text.Trim().ToLowerInvariant()}", null, modelBox.Text.Trim(), Math.Max(0, i), Math.Max(0, o), Math.Max(0, c), 0, DateTime.UtcNow.ToString("yyyy-MM-dd"), "用户自定义", DateTimeOffset.UtcNow);
                await _state.Store.UpsertCustomPricingRuleAsync(rec);
                await _state.LoadCachedStateAsync();
                _pricingDraft = null;
                if (!_isClosed) Render();
            }
            catch (Exception ex) { priceStatus.Text = ex.Message; }
        };
        var row = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
        row.Children.Add(inBox); row.Children.Add(outBox); row.Children.Add(crBox);
        p.Children.Add(modelBox); p.Children.Add(row);
        p.Children.Add(new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, Children = { saveBtn, priceStatus } });

        var syncOr = new Button { Content = "从 OpenRouter 同步最新模型单价" };
        syncOr.Click += (_, _) => _ = _state.SyncOpenRouterPricingAsync();
        p.Children.Add(syncOr);

        p.Children.Add(new TextBlock { Text = $"内置规则 {_state.Pricing.BuiltInRules.Count} 条 · 自定义规则 {_state.CustomPricingRules.Count} 条 · OpenRouter {_state.Pricing.OpenRouterRules.Count} 条", FontSize = 12, Opacity = 0.72 });

        foreach (var cr in _state.CustomPricingRules)
        {
            var crRow = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 10 };
            crRow.Children.Add(new TextBlock { Text = $"{cr.ModelPattern} · 入 ${cr.InputPerMTok} / 出 ${cr.OutputPerMTok} / 缓 ${cr.CacheReadPerMTok}", FontSize = 12, VerticalAlignment = VerticalAlignment.Center });
            var del = new Button { Content = "删除", FontSize = 11 };
            var ruleId = cr.Id;
            del.Click += async (_, _) =>
            {
                try
                {
                    await _state.Store.DeleteCustomPricingRuleAsync(ruleId);
                    await _state.LoadCachedStateAsync();
                    if (!_isClosed) Render();
                }
                catch { }
            };
            crRow.Children.Add(del);
            p.Children.Add(crRow);
        }
        return p;
    }

    private UIElement BuildAlertsSection()
    {
        var p = new StackPanel { Spacing = 12 };
        p.Children.Add(TitleBlock("通知与提醒（默认全部关闭）"));
        var cfg = _state.Preferences.Alerts;
        void Save(AlertsConfig next) { _state.Preferences.Alerts = next; _state.SavePreferences(); }

        var master = new ToggleSwitch { Header = "启用低额度与重置提醒", IsOn = cfg.Enabled };
        master.Toggled += (_, _) => Save(_state.Preferences.Alerts with { Enabled = master.IsOn });
        var l20 = new CheckBox { Content = "剩余低于 20% 提醒", IsChecked = cfg.Low20Enabled };
        l20.Click += (_, _) => Save(_state.Preferences.Alerts with { Low20Enabled = l20.IsChecked == true });
        var l5 = new CheckBox { Content = "剩余低于 5% 告急提醒", IsChecked = cfg.Low5Enabled };
        l5.Click += (_, _) => Save(_state.Preferences.Alerts with { Low5Enabled = l5.IsChecked == true });
        var br = new CheckBox { Content = "预测消耗过快提醒（早于重置耗尽）", IsChecked = cfg.PredictiveBurnRateEnabled };
        br.Click += (_, _) => Save(_state.Preferences.Alerts with { PredictiveBurnRateEnabled = br.IsChecked == true });
        var rr = new CheckBox { Content = PulseLocalization.L("额度恢复时提醒"), IsChecked = cfg.ResetRecoveryEnabled };
        rr.Click += (_, _) => Save(_state.Preferences.Alerts with { ResetRecoveryEnabled = rr.IsChecked == true });
        var recLow = new CheckBox { Content = PulseLocalization.L("仅在额度曾经偏低后提醒恢复"), IsChecked = cfg.RecoveryOnlyAfterLow };
        recLow.Click += (_, _) => Save(_state.Preferences.Alerts with { RecoveryOnlyAfterLow = recLow.IsChecked == true });

        var leadBox = new ComboBox
        {
            Header = PulseLocalization.L("提醒时机"),
            ItemsSource = new[] { ExhaustionLead.Early.Title(), ExhaustionLead.Late.Title() },
            SelectedIndex = cfg.ExhaustionLead == ExhaustionLead.Late ? 1 : 0
        };
        leadBox.SelectionChanged += (_, _) =>
        {
            if (_isBinding) return;
            Save(_state.Preferences.Alerts with { ExhaustionLead = leadBox.SelectedIndex == 1 ? ExhaustionLead.Late : ExhaustionLead.Early });
        };

        var unusual = new CheckBox { Content = PulseLocalization.L("用量异常时提醒"), IsChecked = cfg.UnusualUsageEnabled };
        unusual.Click += (_, _) => Save(_state.Preferences.Alerts with { UnusualUsageEnabled = unusual.IsChecked == true });
        var unusualLevel = new ComboBox
        {
            Header = PulseLocalization.L("异常阈值"),
            ItemsSource = new[] { UnusualUsageLevel.High.Title(), UnusualUsageLevel.Highest.Title() },
            SelectedIndex = cfg.UnusualUsageLevel == UnusualUsageLevel.Highest ? 1 : 0
        };
        unusualLevel.SelectionChanged += (_, _) =>
        {
            if (_isBinding) return;
            Save(_state.Preferences.Alerts with { UnusualUsageLevel = unusualLevel.SelectedIndex == 1 ? UnusualUsageLevel.Highest : UnusualUsageLevel.High });
        };

        var testBtn = new Button { Content = PulseLocalization.L("发送测试通知") };
        var testStatus = new TextBlock { FontSize = 11, Opacity = 0.72, VerticalAlignment = VerticalAlignment.Center };
        testBtn.Click += (_, _) => { _state.SendTestAlert(); testStatus.Text = PulseLocalization.L("已发送测试通知"); };

        p.Children.Add(master); p.Children.Add(l20); p.Children.Add(l5); p.Children.Add(br); p.Children.Add(leadBox);
        p.Children.Add(rr); p.Children.Add(recLow); p.Children.Add(unusual); p.Children.Add(unusualLevel);
        p.Children.Add(new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, Children = { testBtn, testStatus } });

        p.Children.Add(new TextBlock { Text = PulseLocalization.L("最近提醒记录"), FontWeight = FontWeights.SemiBold, Margin = new Thickness(0, 8, 0, 0) });
        if (_state.RecentAlerts.Count == 0)
            p.Children.Add(new TextBlock { Text = PulseLocalization.L("暂无提醒记录"), FontSize = 12, Opacity = 0.65 });
        else
        {
            foreach (var a in _state.RecentAlerts.Take(10))
                p.Children.Add(new TextBlock { Text = $"{a.Date.ToLocalTime():MM-dd HH:mm} · {a.Provider.DisplayName()} · {a.Kind.Title()}", FontSize = 12, Opacity = 0.8 });
        }
        return p;
    }

    private UIElement BuildUpdatesSection()
    {
        var u = _state.Updater;
        var s = u.Status;
        var p = new StackPanel { Spacing = 12 };
        p.Children.Add(TitleBlock("软件更新（Velopack + ECDSA P-256 签名校验）"));
        p.Children.Add(new TextBlock { Text = $"当前版本：v{s.CurrentVersion}（独立于 macOS Sparkle 更新通道）", FontSize = 13 });
        p.Children.Add(new TextBlock { Text = $"签名公钥指纹：{s.PublicKeyFingerprint}", FontSize = 12, Opacity = 0.72 });
        if (!string.IsNullOrEmpty(s.ErrorMessage))
            p.Children.Add(new InfoBar { IsOpen = true, Severity = InfoBarSeverity.Warning, Message = s.ErrorMessage });

        var btnRow = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
        var chk = new Button { Content = s.IsChecking ? "检查中…" : "立即检查更新", IsEnabled = !s.IsChecking };
        chk.Click += async (_, _) => { try { await u.CheckForUpdatesAsync(manual: true); } catch { } if (!_isClosed) Render(); };
        btnRow.Children.Add(chk);

        if (!string.IsNullOrEmpty(s.AvailableVersion))
        {
            var dl = new Button { Content = s.IsDownloading ? $"下载中 {s.DownloadProgressPercent}%" : $"下载并验证 v{s.AvailableVersion}", IsEnabled = !s.IsDownloading };
            dl.Click += async (_, _) => { try { await u.DownloadUpdateAsync(); } catch { } if (!_isClosed) Render(); };
            var inst = new Button { Content = "安装并重启", IsEnabled = !s.IsDownloading && s.DownloadProgressPercent >= 100 };
            inst.Click += (_, _) => u.InstallAndRestart();
            var skip = new Button { Content = "跳过此版本" };
            skip.Click += (_, _) => { u.SkipCurrentAvailable(); _state.Preferences.UpdateSkippedVersion = u.SkippedVersion; _state.SavePreferences(); Render(); };
            btnRow.Children.Add(dl); btnRow.Children.Add(inst); btnRow.Children.Add(skip);
        }
        p.Children.Add(btnRow);

        var ch = new ComboBox { Header = "更新通道", ItemsSource = new[] { "Stable（稳定版）", "Beta（测试版）" }, SelectedIndex = _state.Preferences.UpdateChannel == "beta" ? 1 : 0 };
        ch.SelectionChanged += (_, _) =>
        {
            if (_isBinding) return;
            _state.Preferences.UpdateChannel = ch.SelectedIndex == 1 ? "beta" : "stable";
            u.Channel = _state.Preferences.UpdateChannelEnum;
            _state.SavePreferences();
        };
        p.Children.Add(ch);

        var launchChk = new ToggleSwitch { Header = "启动时检查更新", IsOn = _state.Preferences.UpdateCheckOnLaunch };
        launchChk.Toggled += (_, _) => { if (_isBinding) return; _state.Preferences.UpdateCheckOnLaunch = launchChk.IsOn; u.CheckOnLaunch = launchChk.IsOn; _state.SavePreferences(); };
        var autoChk = new ToggleSwitch { Header = "定期后台自动检查（默认每 24 小时）", IsOn = _state.Preferences.UpdateAutoCheck };
        autoChk.Toggled += (_, _) => { if (_isBinding) return; _state.Preferences.UpdateAutoCheck = autoChk.IsOn; u.AutoCheckEnabled = autoChk.IsOn; _state.SavePreferences(); };
        var autoDl = new ToggleSwitch { Header = "发现新版本后自动在后台下载并校验", IsOn = _state.Preferences.UpdateAutoDownload };
        autoDl.Toggled += (_, _) => { if (_isBinding) return; _state.Preferences.UpdateAutoDownload = autoDl.IsOn; u.AutoDownload = autoDl.IsOn; _state.SavePreferences(); };
        p.Children.Add(launchChk); p.Children.Add(autoChk); p.Children.Add(autoDl);

        if (!string.IsNullOrEmpty(_state.Preferences.UpdateSkippedVersion))
        {
            var resetSkip = new Button { Content = $"重置已跳过的版本（v{_state.Preferences.UpdateSkippedVersion}）" };
            resetSkip.Click += (_, _) => { u.ResetSkippedVersion(); _state.Preferences.UpdateSkippedVersion = null; _state.SavePreferences(); Render(); };
            p.Children.Add(resetSkip);
        }

        var feed = new TextBox { Header = "自定义 HTTPS 更新源（可选，留空使用 GitHub Releases）", Text = _state.Preferences.UpdateCustomFeedUrl };
        feed.LostFocus += (_, _) => { _state.Preferences.UpdateCustomFeedUrl = feed.Text.Trim(); u.CustomFeedUrl = feed.Text.Trim(); _state.Preferences.Save(); };
        p.Children.Add(feed);
        return p;
    }

    private UIElement BuildAboutSection()
    {
        var p = new StackPanel { Spacing = 10 };
        p.Children.Add(TitleBlock("关于 Pulse for Windows"));
        var buildNum = System.Reflection.Assembly.GetExecutingAssembly().GetName().Version?.Revision ?? 29;
        p.Children.Add(new TextBlock { Text = $"Pulse for Windows v{_state.Updater.CurrentVersion} (Build {buildNum})", FontSize = 14, FontWeight = FontWeights.SemiBold });
        p.Children.Add(new TextBlock { Text = "纯原生 C# 12 + .NET 8 + WinUI 3 + Fluent Design 应用。零 Electron、零 Chromium、零 Node.js 常驻服务。", FontSize = 12, Opacity = 0.78 });
        p.Children.Add(new TextBlock { Text = "开源致谢（MIT / BSD / Apache）：\n• AI Token Meter (prefect12/codex-token-meter) — MIT\n• AI Usage (burakgon/ai-usage-menubar) — MIT\n• TokenTracker v1.5.62 (xiufengsun/TokenTracker) — MIT（趋势统计与 Credit 预算规则参考）\n• Velopack — MIT\n• ZstdSharp.Port — MIT\n• Microsoft.Data.Sqlite / Windows App SDK — MIT", FontSize = 12, TextWrapping = TextWrapping.Wrap, Opacity = 0.8 });
        return p;
    }

    private static NavigationViewItem Item(string tag, string label, string glyph) => new() { Tag = tag, Content = label, Icon = new FontIcon { Glyph = glyph } };
    private static TextBlock TitleBlock(string text) => new() { Text = text, FontSize = 20, FontWeight = FontWeights.Bold };
}
