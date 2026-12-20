using Microsoft.UI.Xaml;
using Microsoft.Windows.AppNotifications;
using Microsoft.Windows.AppNotifications.Builder;
using Pulse.Core.Domain;
using Pulse.Windows.App.FloatingWidgets;
using Pulse.Windows.App.State;
using Pulse.Windows.App.Tray;
using Pulse.Windows.App.Views;
using Pulse.Windows.Services.System;

namespace Pulse.Windows.App;

public partial class App : Application
{
    private readonly string[] _args;
    private readonly SingleInstanceManager _singleInstance;
    private PulseAppState? _state;
    private NativeTrayIcon? _tray;
    private QuickPanelWindow? _quickPanel;
    private MainWindow? _mainWindow;
    private SettingsWindow? _settingsWindow;
    private FloatingWidgetManager? _floatingWidgets;
    private bool _isShuttingDown;

    public App(string[] args, SingleInstanceManager singleInstance)
    {
        _args = args;
        _singleInstance = singleInstance;
        InitializeComponent();
    }

    protected override void OnLaunched(LaunchActivatedEventArgs args)
    {
        var dispatcher = Microsoft.UI.Dispatching.DispatcherQueue.GetForCurrentThread();
        _state = new PulseAppState(dispatcher);
        _floatingWidgets = new FloatingWidgetManager(_state, HandleDeepLink, dispatcher);

        // Eagerly construct QuickPanelWindow (hidden) as our persistent WinUI 3 anchor window
        // so closing MainWindow or SettingsWindow NEVER terminates the background tray app.
        _quickPanel = new QuickPanelWindow(_state, ShowDashboard, () => ShowSettings(null), () => _isShuttingDown);

        _tray = new NativeTrayIcon(
            onLeftClick: () => dispatcher.TryEnqueue(ToggleQuickPanel),
            onAltLeftClick: () => dispatcher.TryEnqueue(() => _ = _state.RefreshAllAsync(true)),
            onMenuAction: action => dispatcher.TryEnqueue(() => HandleTrayAction(action)),
            menuState: () => (_state.Preferences.ShowRemainingMode, _state.Preferences.FloatingWidgetsEnabled, _state.Updater.Status.AvailableVersion));

        _state.StateChanged += () => dispatcher.TryEnqueue(UpdateTrayTooltipAndTheme);
        _state.AlertsTriggered += alerts =>
        {
            foreach (var a in alerts) SendNativeToast(a.Title, a.Body);
        };

        try
        {
            AppNotificationManager.Default.NotificationInvoked += (_, _) =>
                dispatcher.TryEnqueue(() => ShowDashboard("quotas", null));
            AppNotificationManager.Default.Register();
        }
        catch { }

        _singleInstance.StartServer(msg => dispatcher.TryEnqueue(() =>
        {
            if (msg.StartsWith("pulse://", StringComparison.OrdinalIgnoreCase)) HandleDeepLink(msg);
            else ShowDashboard("overview", null);
        }));

        _state.Start();

        // Floating widgets stay strictly OFF unless user explicitly enabled them in Settings.
        if (_state.Preferences.FloatingWidgetsEnabled)
            _floatingWidgets.SyncWithPreferences();

        // Handle deep link if launched via pulse:// URL, otherwise open Dashboard on manual launch
        var dl = _args.FirstOrDefault(a => a.StartsWith("pulse://", StringComparison.OrdinalIgnoreCase));
        var isStartupLaunch = _args.Any(a => string.Equals(a, "--startup", StringComparison.OrdinalIgnoreCase));
        if (!string.IsNullOrEmpty(dl))
            HandleDeepLink(dl);
        else if (!isStartupLaunch)
            ShowDashboard("overview", null);
    }

    private void UpdateTrayTooltipAndTheme()
    {
        if (_state is null || _tray is null) return;
        var todayTok = PulseDateHelpers.FormatCompactTokens(_state.TodaySummary.TotalTokens, _state.Preferences.TokenUnitEnum);
        var parts = new List<string> { $"Pulse · 今日 {todayTok}" };
        foreach (var pid in new[] { ProviderId.Codex, ProviderId.Antigravity })
        {
            if (!_state.QuotaStates.TryGetValue(pid, out var st)) continue;
            var w5 = st.DisplayWindows.FirstOrDefault(w => w.WindowId == "session");
            if (w5?.EffectiveRemainingPercent is double rem)
                parts.Add($"{pid.Abbreviation()} {(_state.Preferences.ShowRemainingMode ? $"余{rem:F0}%" : $"用{100 - rem:F0}%")}");
        }
        _tray.UpdateTooltip(string.Join(" | ", parts));
    }

    public void ApplyThemeAllWindows()
    {
        _quickPanel?.ApplyTheme();
        _mainWindow?.ApplyTheme();
        _settingsWindow?.ApplyTheme();
        _floatingWidgets?.ApplyTheme();
    }

    private void ToggleQuickPanel()
    {
        if (_quickPanel is null)
            _quickPanel = new QuickPanelWindow(_state!, ShowDashboard, () => ShowSettings(null), () => _isShuttingDown);
        _quickPanel.ToggleNearCursor();
    }

    private void ShowDashboard(string pageKey, ProviderId? providerFilter)
    {
        if (_mainWindow is null)
        {
            _mainWindow = new MainWindow(_state!, ShowSettings);
            _mainWindow.Closed += (_, _) => _mainWindow = null;
        }
        _mainWindow.Navigate(pageKey, providerFilter);
        _mainWindow.Activate();
    }

    private void ShowSettings(string? section)
    {
        if (_settingsWindow is not null)
        {
            _settingsWindow.NavigateTo(section);
            _settingsWindow.Activate();
            return;
        }
        _settingsWindow = new SettingsWindow(_state!, _floatingWidgets!, section, ApplyThemeAllWindows);
        _settingsWindow.Closed += (_, _) => _settingsWindow = null;
        _settingsWindow.Activate();
    }

    private void HandleTrayAction(string action)
    {
        if (_state is null) return;
        switch (action)
        {
            case "overview": ShowDashboard("overview", null); break;
            case "quotas": ShowDashboard("quotas", null); break;
            case "sessions": ShowDashboard("sessions", null); break;
            case "toggle_mode":
                _state.Preferences.ShowRemainingMode = !_state.Preferences.ShowRemainingMode;
                _state.SavePreferences();
                break;
            case "refresh": _ = _state.RefreshAllAsync(true); break;
            case "toggle_floating":
                _state.Preferences.FloatingWidgetsEnabled = !_state.Preferences.FloatingWidgetsEnabled;
                _state.SavePreferences();
                _floatingWidgets?.SyncWithPreferences();
                break;
            case "updates": ShowSettings("updates"); break;
            case "settings": ShowSettings(null); break;
            case "quit": Shutdown(); break;
        }
    }

    private void HandleDeepLink(string rawUrl)
    {
        if (!Uri.TryCreate(rawUrl, UriKind.Absolute, out var uri)) return;
        var route = uri.Host.ToLowerInvariant();
        switch (route)
        {
            case "today":
                if (_state is not null) { _state.SelectedRangePreset = TimeRangePreset.Today; _state.SelectedProviderFilter = null; }
                ShowDashboard("overview", null);
                break;
            case "quotas":
            case "limits":
                ShowDashboard("quotas", null);
                if (_state is not null && !_state.IsRefreshing) _ = _state.RefreshAllAsync(true);
                break;
            case "models-today":
                if (_state is not null) { _state.SelectedRangePreset = TimeRangePreset.Today; _state.SelectedProviderFilter = null; }
                ShowDashboard("overview", null);
                break;
            case "models-month":
                if (_state is not null) { _state.SelectedRangePreset = TimeRangePreset.Days30; _state.SelectedProviderFilter = null; }
                ShowDashboard("overview", null);
                break;
            case "models":
                if (_state is not null) { _state.SelectedRangePreset = TimeRangePreset.Days7; _state.SelectedProviderFilter = null; }
                ShowDashboard("overview", null);
                break;
            case "activity":
            case "heatmap":
                ShowDashboard("activity", null);
                break;
            case "sessions":
            case "projects":
                ShowDashboard("sessions", null);
                break;
            case "costs":
            case "subscriptions":
                ShowDashboard("costs", null);
                break;
            case "insights":
            case "diagnostics":
                ShowDashboard("insights", null);
                break;
            case "settings":
                ShowSettings(null);
                break;
            default:
                ShowDashboard("overview", null);
                break;
        }
    }

    private static void SendNativeToast(string title, string body)
    {
        try
        {
            var toast = new AppNotificationBuilder()
                .AddText(title)
                .AddText(body)
                .BuildNotification();
            AppNotificationManager.Default.Show(toast);
        }
        catch { }
    }

    private void Shutdown()
    {
        _isShuttingDown = true;
        try { AppNotificationManager.Default.Unregister(); } catch { }
        _floatingWidgets?.Dispose();
        _quickPanel?.Close();
        _mainWindow?.Close();
        _settingsWindow?.Close();
        _tray?.Dispose();
        _state?.Dispose();
        Exit();
    }
}
