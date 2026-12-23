using Microsoft.UI.Windowing;
using Microsoft.UI.Xaml;
using Microsoft.Windows.AppNotifications;
using Microsoft.Windows.AppNotifications.Builder;
using Pulse.Core.Abstractions;
using Pulse.Core.Domain;
using Pulse.Core.Localization;
using Pulse.Windows.App.FloatingWidgets;
using Pulse.Windows.App.State;
using Pulse.Windows.App.Tray;
using Pulse.Windows.App.Views;
using Pulse.Windows.Services.System;

namespace Pulse.Windows.App;

public partial class App : Application
{
    private readonly string[] _args;
    private readonly SingleInstanceManager? _singleInstance;
    private readonly bool _isUiSmokeMode;
    private readonly List<string> _smokeErrors = [];
    private PulseAppState? _state;
    private NativeTrayIcon? _tray;
    private QuickPanelWindow? _quickPanel;
    private MainWindow? _mainWindow;
    private SettingsWindow? _settingsWindow;
    private FloatingWidgetManager? _floatingWidgets;
    private bool _isShuttingDown;

    public App(string[] args, SingleInstanceManager? singleInstance)
    {
        _args = args;
        _singleInstance = singleInstance;
        _isUiSmokeMode = args.Any(a => string.Equals(a, "--ui-smoke-test", StringComparison.OrdinalIgnoreCase));
        UnhandledException += (_, e) =>
        {
            if (_isUiSmokeMode)
                _smokeErrors.Add($"WinUI UnhandledException: {e.Exception}");
            else
                WriteCrashLog("WinUI UnhandledException", e.Exception);
            e.Handled = true;
        };
        TaskScheduler.UnobservedTaskException += (_, e) =>
        {
            if (_isUiSmokeMode)
                _smokeErrors.Add($"UnobservedTaskException: {e.Exception}");
            else
                WriteCrashLog("UnobservedTaskException", e.Exception);
            e.SetObserved();
        };
        InitializeComponent();
    }

    private static void WriteCrashLog(string source, Exception? ex)
    {
        if (ex is null) return;
        try
        {
            var dir = PulseDataPaths.DefaultDataDirectory();
            Directory.CreateDirectory(dir);
            var logPath = Path.Combine(dir, "crash.log");
            var line = $"[{DateTimeOffset.Now:yyyy-MM-dd HH:mm:ss zzz}] {source}: {ex}\n\n";
            File.AppendAllText(logPath, line);
        }
        catch { }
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
            menuState: BuildTrayMenuState);

        _state.StateChanged += () => dispatcher.TryEnqueue(UpdateTrayTooltipAndTheme);
        _state.LanguageChanged += () => dispatcher.TryEnqueue(() =>
        {
            _mainWindow?.ApplyLanguage();
            _settingsWindow?.ApplyLanguage();
            _quickPanel?.ApplyLanguage();
            _floatingWidgets?.ApplyLanguage();
            UpdateTrayTooltipAndTheme();
        });
        _state.AlertsTriggered += alerts => dispatcher.TryEnqueue(() =>
        {
            if (_isUiSmokeMode) return;
            foreach (var a in alerts) SendNativeToast(a.Title, a.Body);
        });

        if (_isUiSmokeMode)
        {
            var outArg = _args.FirstOrDefault(a => a.StartsWith("--ui-smoke-out=", StringComparison.OrdinalIgnoreCase));
            var outPath = outArg is not null ? outArg["--ui-smoke-out=".Length..] : null;
            _ = RunSmokeAndExitAsync(outPath);
            return;
        }

        try
        {
            AppNotificationManager.Default.NotificationInvoked += (_, _) =>
                dispatcher.TryEnqueue(() => ShowDashboard("quotas", null));
            AppNotificationManager.Default.Register();
        }
        catch { }

        _singleInstance?.StartServer(msg => dispatcher.TryEnqueue(() =>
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

    private NativeTrayIcon.TrayMenuState BuildTrayMenuState()
    {
        if (_state is null)
            return new NativeTrayIcon.TrayMenuState(true, false, null, [], true);
        List<(string Id, string Label, bool IsPinned)> accounts = _state.Preferences.TrackedProviders.Contains("codex")
            ? _state.CodexAccounts.Accounts.Select(a =>
            {
                var isPinned = string.Equals(_state.Preferences.CodexPinnedAccountId, a.Id, StringComparison.OrdinalIgnoreCase);
                var label = a.DisplayName(_state.Preferences.CodexAccountNotes);
                if (string.Equals(a.Id, _state.SelectedCodexAccountId, StringComparison.OrdinalIgnoreCase))
                    label += " · 当前";
                return (a.Id, label, isPinned);
            }).ToList()
            : [];
        return new NativeTrayIcon.TrayMenuState(
            _state.Preferences.ShowRemainingMode,
            _state.Preferences.FloatingWidgetsEnabled,
            _state.Updater.Status.AvailableVersion,
            accounts,
            string.IsNullOrEmpty(_state.Preferences.CodexPinnedAccountId));
    }

    private void UpdateTrayTooltipAndTheme()
    {
        if (_state is null || _tray is null) return;
        var now = DateTimeOffset.Now;
        var todayTok = PulseDateHelpers.FormatCompactTokens(_state.TodaySummary.TotalTokens, _state.Preferences.TokenUnitEnum);
        var entries = new List<TrayTooltipEntry>();
        foreach (var raw in _state.Preferences.SnapshotProviderOrder())
        {
            if (!_state.Preferences.SnapshotTrayVisibleProviders().Contains(raw)) continue;
            var pid = ProviderIdExtensions.Parse(raw);
            if (!pid.HasValue || !_state.QuotaStates.TryGetValue(pid.Value, out var st)) continue;
            if (pid.Value == ProviderId.Codex && _state.Preferences.TrayCodexAccounts is { Count: > 0 } multiIds)
            {
                foreach (var aid in multiIds)
                {
                    if (!_state.CodexAccountStates.TryGetValue(aid, out var ast)) continue;
                    var aw5 = ast.DisplayWindows.FirstOrDefault(w => w.WindowId == "session") ?? ast.DisplayWindows.FirstOrDefault();
                    if (aw5 is null) continue;
                    var acctObj = _state.CodexAccounts.Accounts.FirstOrDefault(a => string.Equals(a.Id, aid, StringComparison.OrdinalIgnoreCase));
                    var aStale = ast.Health.Status == ProviderHealthStatus.Stale;
                    DateTimeOffset? aEx = !aStale && _state.QuotaPaces.TryGetValue(aw5.Id, out var ap) && ap.IsFresh(now) ? ap.Exhaustion(now) : (!aStale ? aw5.ProjectedExhaustion() : null);
                    entries.Add(new TrayTooltipEntry(pid.Value.Abbreviation(), acctObj?.DisplayName(_state.Preferences.CodexAccountNotes), aw5.EffectiveRemainingPercent, aw5.ResetsAt, aEx, !aStale && aw5.IsAtRisk(now), aStale));
                }
                continue;
            }
            var w5 = st.DisplayWindows.FirstOrDefault(w => w.WindowId == "session") ?? st.DisplayWindows.FirstOrDefault();
            if (w5 is null) continue;
            string? acctLabel = null;
            if (pid.Value == ProviderId.Codex && _state.SelectedCodexAccountId is { } selId)
            {
                var acct = _state.CodexAccounts.Accounts.FirstOrDefault(a => string.Equals(a.Id, selId, StringComparison.OrdinalIgnoreCase));
                acctLabel = acct?.DisplayName(_state.Preferences.CodexAccountNotes);
            }
            var isStale = st.Health.Status == ProviderHealthStatus.Stale;
            DateTimeOffset? exAt = !isStale && _state.QuotaPaces.TryGetValue(w5.Id, out var pace) && pace.IsFresh(now)
                ? pace.Exhaustion(now)
                : (!isStale ? w5.ProjectedExhaustion() : null);
            entries.Add(new TrayTooltipEntry(
                pid.Value.Abbreviation(),
                acctLabel,
                w5.EffectiveRemainingPercent,
                w5.ResetsAt,
                exAt,
                !isStale && w5.IsAtRisk(now),
                isStale));
        }
        var tip = TrayTooltipFormatter.FormatMultiline(
            todayTok,
            entries,
            _state.Preferences.TrayDensityEnum,
            _state.Preferences.ShowRemainingMode,
            _state.Preferences.ShowCodexAccountLabel(),
            now);
        _tray.UpdateTooltip(tip);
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
        if (_mainWindow.AppWindow.Presenter is OverlappedPresenter op && op.State == OverlappedPresenterState.Minimized)
            op.Restore();
        _mainWindow.Activate();
    }

    private void ShowSettings(string? section)
    {
        if (_settingsWindow is not null)
        {
            _settingsWindow.NavigateTo(section);
            if (_settingsWindow.AppWindow.Presenter is OverlappedPresenter op && op.State == OverlappedPresenterState.Minimized)
                op.Restore();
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
            default:
                if (action.StartsWith("codex_pin:", StringComparison.Ordinal))
                    _state.SelectCodexAccountPin(action["codex_pin:".Length..]);
                break;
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
            case "recap":
                ShowDashboard("recap", null);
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

    private async Task RunSmokeAndExitAsync(string? outPath)
    {
        var res = await Diagnostics.UiSmokeRunner.RunAsync(
            _state!,
            _quickPanel!,
            _floatingWidgets!,
            (page, prov) => { ShowDashboard(page, prov); return _mainWindow!; },
            section => { ShowSettings(section); return _settingsWindow!; },
            HandleDeepLink,
            ApplyThemeAllWindows,
            () =>
            {
                _mainWindow?.ApplyLanguage();
                _settingsWindow?.ApplyLanguage();
                _quickPanel?.ApplyLanguage();
                _floatingWidgets?.ApplyLanguage();
            },
            _smokeErrors,
            outPath);
        Environment.ExitCode = res.Exceptions == 0 ? 0 : 1;
        Shutdown();
        // Ensure background SQLite/dispatcher threads do not linger past CI timeout.
        Environment.Exit(Environment.ExitCode);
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
