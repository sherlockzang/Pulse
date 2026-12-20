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
        _floatingWidgets = new FloatingWidgetManager(_state, HandleDeepLink);

        _tray = new NativeTrayIcon(
            onLeftClick: () => dispatcher.TryEnqueue(ToggleQuickPanel),
            onAltLeftClick: () => dispatcher.TryEnqueue(() => _ = _state.RefreshAllAsync(true)),
            onMenuAction: action => dispatcher.TryEnqueue(() => HandleTrayAction(action)),
            menuState: () => (_state.Preferences.ShowRemainingMode, _state.Preferences.FloatingWidgetsEnabled, _state.Updater.Status.AvailableVersion));

        _state.AlertsTriggered += alerts =>
        {
            foreach (var a in alerts) SendNativeToast(a.Title, a.Body);
        };

        try { AppNotificationManager.Default.Register(); } catch { }

        _singleInstance.StartServer(msg => dispatcher.TryEnqueue(() =>
        {
            if (msg.StartsWith("pulse://", StringComparison.OrdinalIgnoreCase)) HandleDeepLink(msg);
            else ShowDashboard("overview", null);
        }));

        _state.Start();
        // Floating widgets stay strictly OFF unless user explicitly enabled them in Settings.
        if (_state.Preferences.FloatingWidgetsEnabled)
            _floatingWidgets.SyncWithPreferences();

        // Handle deep link if launched via pulse:// URL
        var dl = _args.FirstOrDefault(a => a.StartsWith("pulse://", StringComparison.OrdinalIgnoreCase));
        if (!string.IsNullOrEmpty(dl)) HandleDeepLink(dl);
    }

    private void ToggleQuickPanel()
    {
        _quickPanel ??= new QuickPanelWindow(_state!, ShowDashboard, () => ShowSettings(null));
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
            _settingsWindow.Activate();
            return;
        }
        _settingsWindow = new SettingsWindow(_state!, _floatingWidgets!, section);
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
        _floatingWidgets?.Dispose();
        _quickPanel?.Close();
        _mainWindow?.Close();
        _settingsWindow?.Close();
        _tray?.Dispose();
        _state?.Dispose();
        Exit();
    }
}
