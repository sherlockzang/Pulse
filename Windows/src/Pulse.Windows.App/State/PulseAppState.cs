using System.Collections.Concurrent;
using System.Text.Json;
using Microsoft.UI.Dispatching;
using Pulse.Core.Abstractions;
using Pulse.Core.Aggregation;
using Pulse.Core.Alerts;
using Pulse.Core.Domain;
using Pulse.Core.Localization;
using Pulse.Core.Pricing;
using Pulse.Core.Providers;
using Pulse.Core.Scheduling;
using Pulse.Core.Sharing;
using Pulse.Core.Storage;
using Pulse.Core.Widgets;
using Pulse.Windows.Services.Paths;
using Pulse.Windows.Services.Security;
using Pulse.Windows.Services.System;
using Pulse.Windows.Services.Updates;

namespace Pulse.Windows.App.State;

public sealed class PulseAppState : IDisposable
{
    public PulsePreferences Preferences { get; }
    public PulseSqliteStore Store { get; }
    public WindowsCredentialStore Credentials { get; } = new();
    public WindowsPathDiscovery Paths { get; }
    public PulseHttpClient Http { get; } = new();
    public JobObjectCommandRunner Runner { get; } = new();
    public ServiceStatusClient StatusClient { get; }
    public RefreshCoordinator Coordinator { get; } = new();
    public QuotaAlertEngine AlertEngine { get; } = new();
    public PulseUpdateService Updater { get; }

    public ConcurrentDictionary<ProviderId, ProviderQuotaState> QuotaStates { get; } = new();
    public CodexAccountDirectory CodexAccounts { get; private set; } = CodexAccountDirectory.Empty;
    public ConcurrentDictionary<string, ProviderQuotaState> CodexAccountStates { get; } = new(StringComparer.OrdinalIgnoreCase);
    public string? SelectedCodexAccountId => CodexAccounts.SelectedId(Preferences.CodexPinnedAccountId, null);
    public ConcurrentDictionary<string, QuotaPace> QuotaPaces { get; } = new(StringComparer.OrdinalIgnoreCase);
    public TodayMenuSummary TodaySummary { get; private set; } = TodayMenuSummary.Empty;
    public Dictionary<ProviderId, (long Tokens, int Sessions)> Recent30dByProvider { get; private set; } = new();
    public HashSet<ProviderId> ProvidersWithUsageEvents { get; private set; } = [];
    public LifetimeOverviewStats LifetimeStats { get; private set; } = LifetimeOverviewStats.Empty;
    public IReadOnlyList<string> ModelRanking { get; private set; } = [];
    public AnalyticsReport ActiveReport { get; private set; } = AnalyticsReport.Empty;
    public AnalyticsReport UnfilteredRangeReport { get; private set; } = AnalyticsReport.Empty;
    public SessionScan ActiveSessionScan { get; private set; } = SessionScan.Empty;
    public (DateTimeOffset Start, DateTimeOffset End, string Label, ModelUse Use)? PreviousPeriod { get; private set; }
    public GrowthAnalysis? Growth { get; private set; }
    public IReadOnlyList<UsageAdvice> Advice { get; private set; } = [];
    public IReadOnlyList<string> SuggestedSimTargets { get; private set; } = [];
    public IReadOnlyList<SentAlert> RecentAlerts { get; private set; } = [];
    public ConcurrentDictionary<ProviderId, string> UsageIssues { get; } = new();
    public DatabaseRecoveryMode DbRecoveryMode => Store.RecoveryMode;
    public IReadOnlyList<DailyHeatmapCell> HeatmapCells { get; private set; } = [];
    public IReadOnlyList<ProviderServiceStatus> ServiceStatuses { get; private set; } = [];
    public Dictionary<CurrencyCode, double> ExchangeRates { get; private set; } = LiveExchangeRateStore.LoadCachedRates();
    public DiskStorageSnapshot? DiskSnapshot { get; private set; }
    public IReadOnlyList<ProjectGroup> ProjectGroups { get; private set; } = [];
    public IReadOnlyList<CustomPricingRecord> CustomPricingRules { get; private set; } = [];
    public IReadOnlyList<SubscriptionConfig> Subscriptions { get; private set; } = [];
    public PricingEngine Pricing { get; private set; } = PricingEngine.LoadDefault();
    public PulseWidgetSnapshot LatestWidgetSnapshot { get; private set; } = PulseWidgetSnapshot.Empty;

    public bool IsRefreshing { get; private set; }
    public bool IsOnline { get; private set; } = true;
    public bool IsDashboardVisible { get; private set; }
    public DateTimeOffset? LastUpdatedAt { get; private set; }
    public int DbEventCount { get; private set; }
    public int DbCursorCount { get; private set; }

    // Filter state shared across Dashboard pages
    public TimeRangePreset SelectedRangePreset { get; set; } = TimeRangePreset.Days30;
    public DateTimeOffset CustomStartDate { get; set; } = DateTimeOffset.Now.AddDays(-29);
    public DateTimeOffset CustomEndDate { get; set; } = DateTimeOffset.Now;
    public bool CustomRangeExclusiveEnd { get; set; }
    public (DateTimeOffset Start, DateTimeOffset End, bool ExclusiveEnd)? SavedCustomInterval { get; private set; }
    public bool FullCalendarHeatmapMode { get; set; }
    public ProviderId? SelectedProviderFilter { get; set; }
    public ModelCompany? SelectedCompanyFilter { get; set; }
    public string? SelectedModelFilter { get; set; }
    public string? SelectedBucketId { get; set; }
    public string? SelectedProjectId { get; set; }
    public string ProjectSearchQuery { get; set; } = "";

    public event Action? StateChanged;
    public event Action? LanguageChanged;
    public event Action<PulseWidgetSnapshot>? WidgetSnapshotUpdated;
    public event Action<IReadOnlyList<AlertNotificationPayload>>? AlertsTriggered;

    private readonly Dictionary<ProviderId, IProviderAdapter> _adapters = new();
    private readonly DispatcherQueue _dispatcher;
    private DirectoryFileWatcher? _watcher;
    private SystemLifecycleMonitor? _lifecycle;
    private PeriodicTimer? _cadenceTimer;
    private CancellationTokenSource? _cts;
    private int _refreshGate;
    private DateTimeOffset _lastMaintenanceUtc = DateTimeOffset.MinValue;

    public PulseAppState(DispatcherQueue dispatcher)
    {
        _dispatcher = dispatcher;
        Preferences = PulsePreferences.Load();
        PulseLocalization.Select(Preferences.LanguageEnum);
        if (Preferences.SavedCustomRangeStartUtc is { } sUtc && Preferences.SavedCustomRangeEndUtc is { } eUtc
            && sUtc <= eUtc && sUtc <= DateTimeOffset.UtcNow.AddDays(1))
        {
            SavedCustomInterval = (sUtc, eUtc, Preferences.SavedCustomRangeExclusiveEnd);
            CustomStartDate = sUtc;
            CustomEndDate = eUtc;
            CustomRangeExclusiveEnd = Preferences.SavedCustomRangeExclusiveEnd;
        }
        if (Enum.TryParse<TimeRangePreset>(Preferences.SelectedRangePreset, ignoreCase: true, out var savedPreset)
            && (savedPreset != TimeRangePreset.Custom || SavedCustomInterval.HasValue))
        {
            SelectedRangePreset = savedPreset;
        }
        else
        {
            SelectedRangePreset = TimeRangePreset.Days30;
        }
        Store = new PulseSqliteStore();
        Paths = new WindowsPathDiscovery(() => Preferences.WslMode, () => Preferences.CustomPaths);
        StatusClient = new ServiceStatusClient(Http);

        // Register Windows NTFS ACL hardening hook for UsageSharingExporter (keeps Pulse.Core cross-platform)
        UsageSharingExporter.RestrictFileHandler = WindowsFileSecurity.RestrictToCurrentUser;

        var (ver, repo, pubKey, bundledChannel) = ReadBundledVersionMeta();
        if (string.IsNullOrWhiteSpace(Preferences.UpdateChannel))
        {
            Preferences.UpdateChannel = string.Equals(bundledChannel, "beta", StringComparison.OrdinalIgnoreCase) || ver.Contains('-')
                ? "beta"
                : "stable";
            Preferences.Save();
        }
        Updater = new PulseUpdateService(ver, repo, pubKey, Preferences.UpdateCustomFeedUrl)
        {
            Channel = Preferences.UpdateChannelEnum,
            CheckOnLaunch = Preferences.UpdateCheckOnLaunch,
            AutoCheckEnabled = Preferences.UpdateAutoCheck,
            CheckIntervalHours = Preferences.UpdateIntervalHours,
            AutoDownload = Preferences.UpdateAutoDownload,
            SkippedVersion = Preferences.UpdateSkippedVersion
        };

        _adapters[ProviderId.Codex] = new CodexProviderAdapter(
            Store, Paths, Http, Credentials,
            () => Preferences.CodexOnlineOptIn,
            () => Preferences.AutoAuthEnabled);
        _adapters[ProviderId.Antigravity] = new AntigravityProviderAdapter(
            Store, Paths, Runner, Http, Credentials,
            () => Preferences.AutoAuthEnabled,
            () => Preferences.AntigravityWatchFile);
        _adapters[ProviderId.DeepSeek] = new DeepSeekProviderAdapter(Store, Paths);
        _adapters[ProviderId.Claude] = new ClaudeProviderAdapter(
            Store, Paths, Http,
            () => Preferences.ClaudeOnlineOptIn,
            () => new ClaudeSourceOptions(Preferences.ClaudeDetectDesktop, Preferences.ClaudeReadUsageCache, Preferences.SnapshotClaudeExtraRoots()));
        _adapters[ProviderId.Gemini] = new GeminiCliProviderAdapter(Store, Paths);
        _adapters[ProviderId.OpenCode] = new OpenCodeProviderAdapter(Store, Paths);
        _adapters[ProviderId.CommandCode] = new CommandCodeProviderAdapter(Store, Paths, Http, Credentials);
        _adapters[ProviderId.TokenHarbor] = new TokenHarborProviderAdapter(Http, Credentials);
        _adapters[ProviderId.CustomCredits] = new CustomCreditsProviderAdapter(Http, Credentials, () =>
            new CustomCreditsGatewayConfig(
                Preferences.CustomGatewayUrl,
                Preferences.CustomGatewayName,
                double.TryParse(Preferences.CustomGatewayDailyLimit, out var lim) ? lim : null,
                double.TryParse(Preferences.CustomGatewayWeeklyLimit, out var wlim) ? wlim : null,
                double.TryParse(Preferences.CustomGatewayMonthlyLimit, out var mlim) ? mlim : null,
                Preferences.CustomGatewayDeriveLimits,
                Math.Clamp(Preferences.CustomGatewayWeekStart, 1, 7),
                Math.Clamp(Preferences.CustomGatewayMonthStart, 1, 28),
                Preferences.CustomGatewayTimeZone));
        _adapters[ProviderId.Muse] = new MuseProviderAdapter(Runner);
        _adapters[ProviderId.Cursor] = new PlaceholderProviderAdapter(ProviderId.Cursor, ProviderHealthStatus.Disconnected, "Cursor（低优先级占位）", "后续版本按需接入 Cursor Connect RPC");
        _adapters[ProviderId.Copilot] = new PlaceholderProviderAdapter(ProviderId.Copilot, ProviderHealthStatus.Disconnected, "GitHub Copilot（低优先级占位）", "后续版本按需接入 Copilot 配额");
        _adapters[ProviderId.Doubao] = new PlaceholderProviderAdapter(ProviderId.Doubao, ProviderHealthStatus.Unsupported, "不支持私有 Cookie", "出于隐私与稳定性考虑，Pulse 不读取桌面端私有 Cookie");

        foreach (var p in ProviderIdExtensions.All)
        {
            QuotaStates[p] = new ProviderQuotaState(p, new ProviderHealthRecord(p, p == ProviderId.Doubao ? ProviderHealthStatus.Unsupported : ProviderHealthStatus.Disconnected, p.DisplayName()), []);
        }
    }

    private static (string Version, string Repo, string PubKey, string Channel) ReadBundledVersionMeta()
    {
        try
        {
            var path = Path.Combine(AppContext.BaseDirectory, "Assets", "version.json");
            if (File.Exists(path))
            {
                using var doc = JsonDocument.Parse(File.ReadAllBytes(path));
                var r = doc.RootElement;
                return (
                    r.TryGetProperty("marketingVersion", out var v) ? v.GetString() ?? "3.2.7-beta.1" : "3.2.7-beta.1",
                    r.TryGetProperty("githubRepo", out var g) ? g.GetString() ?? "sherlockzang/Pulse" : "sherlockzang/Pulse",
                    r.TryGetProperty("updateManifestPublicKeyPem", out var k) ? k.GetString() ?? "" : "",
                    r.TryGetProperty("channel", out var c) ? c.GetString() ?? "stable" : "stable");
            }
        }
        catch { }
        return ("3.2.7-beta.1", "sherlockzang/Pulse", "", "stable");
    }

    public void Start()
    {
        _cts = new CancellationTokenSource();
        var ct = _cts.Token;

        _ = Task.Run(async () =>
        {
            try
            {
                // Discover watch directories off the UI thread so WSL enumeration never stalls startup.
                var watchDirs = new List<string>();
                watchDirs.AddRange(Paths.GetCodexSessionRoots());
                watchDirs.AddRange(Paths.GetAntigravityBrainRoots());
                watchDirs.AddRange(Paths.GetDeepSeekSessionRoots());
                watchDirs.AddRange(Paths.GetClaudeProjectRoots());
                watchDirs.AddRange(Preferences.SnapshotClaudeExtraRoots());
                watchDirs.Add(ClaudeStatusLine.DirectoryPath());
                watchDirs.AddRange(Paths.GetGeminiCliRoots());
                if (!ct.IsCancellationRequested)
                    _watcher = new DirectoryFileWatcher(watchDirs, 2.5, () => _ = RefreshAllAsync(force: false));

                await LoadCachedStateAsync(ct).ConfigureAwait(false);
                await RefreshAllAsync(force: true, ct).ConfigureAwait(false);
                await RefreshServiceStatusesAsync(force: false, ct).ConfigureAwait(false);
                if (!PricingEngine.IsOpenRouterCacheFresh())
                    await SyncOpenRouterPricingAsync(ct).ConfigureAwait(false);
                if (!LiveExchangeRateStore.IsCacheFresh())
                    await SyncExchangeRatesAsync(ct).ConfigureAwait(false);
                if (Preferences.UpdateCheckOnLaunch)
                    await Updater.CheckForUpdatesAsync(manual: false, ct).ConfigureAwait(false);
            }
            catch (OperationCanceledException) { }
            catch { /* Keep background service alive on transient startup errors */ }
        }, ct);

        _lifecycle = new SystemLifecycleMonitor(
            onWake: () =>
            {
                if (!Preferences.WakeRefreshEnabled) return;
                Coordinator.ResetBackoff();
                _ = RefreshAllAsync(force: true);
            },
            onNetworkChanged: online =>
            {
                IsOnline = online;
                if (online)
                {
                    Coordinator.ResetBackoff();
                    _ = Task.Run(async () =>
                    {
                        if (!PricingEngine.IsOpenRouterCacheFresh())
                            await SyncOpenRouterPricingAsync().ConfigureAwait(false);
                        if (!LiveExchangeRateStore.IsCacheFresh())
                            await SyncExchangeRatesAsync().ConfigureAwait(false);
                        await RefreshAllAsync(force: true).ConfigureAwait(false);
                    });
                }
            });
        _lifecycle.Start();

        StartCadenceLoop(ct);
    }

    private void StartCadenceLoop(CancellationToken ct)
    {
        _cadenceTimer?.Dispose();
        var interval = TimeSpan.FromSeconds(Math.Max(15, Preferences.RefreshIntervalSeconds));
        _cadenceTimer = new PeriodicTimer(interval);
        _ = Task.Run(async () =>
        {
            var lastUpdateCheck = DateTimeOffset.UtcNow;
            try
            {
                while (await _cadenceTimer.WaitForNextTickAsync(ct).ConfigureAwait(false))
                {
                    try
                    {
                        await RefreshAllAsync(force: false, ct).ConfigureAwait(false);
                        if ((DateTimeOffset.UtcNow - _lastMaintenanceUtc).TotalHours >= 24)
                        {
                            _lastMaintenanceUtc = DateTimeOffset.UtcNow;
                            if (!PricingEngine.IsOpenRouterCacheFresh())
                                await SyncOpenRouterPricingAsync(ct).ConfigureAwait(false);
                            if (!LiveExchangeRateStore.IsCacheFresh())
                                await SyncExchangeRatesAsync(ct).ConfigureAwait(false);
                            try { await Store.CompactQuotaHistoryAsync(DateTimeOffset.UtcNow.AddHours(-48), ct).ConfigureAwait(false); } catch { }
                        }
                        if (Preferences.UpdateAutoCheck && (DateTimeOffset.UtcNow - lastUpdateCheck).TotalHours >= Math.Max(12, Preferences.UpdateIntervalHours))
                        {
                            lastUpdateCheck = DateTimeOffset.UtcNow;
                            await Updater.CheckForUpdatesAsync(manual: false, ct).ConfigureAwait(false);
                        }
                    }
                    catch (OperationCanceledException) { throw; }
                    catch { /* Never let a single failed tick kill the cadence loop */ }
                }
            }
            catch (OperationCanceledException) { }
        }, ct);
    }

    public void RestartCadence()
    {
        if (_cts is not null) StartCadenceLoop(_cts.Token);
    }

    public async Task LoadCachedStateAsync(CancellationToken ct = default)
    {
        CustomPricingRules = await Store.FetchCustomPricingRulesAsync(ct).ConfigureAwait(false);
        var pe = PricingEngine.LoadDefault();
        pe.CustomRules = CustomPricingRules;
        Pricing = pe;

        ProjectGroups = await Store.FetchProjectGroupsAsync(ct).ConfigureAwait(false);
        Subscriptions = await Store.FetchSubscriptionsAsync(ct).ConfigureAwait(false);
        var health = await Store.FetchAllHealthAsync(ct).ConfigureAwait(false);
        var snaps = await Store.FetchLatestQuotaSnapshotsAsync(ct: ct).ConfigureAwait(false);
        var grouped = snaps.GroupBy(w => w.Provider).ToDictionary(g => g.Key, g => (IReadOnlyList<QuotaWindowSnapshot>)g.ToList());
        foreach (var p in ProviderIdExtensions.All)
        {
            var h = health.TryGetValue(p, out var hr) ? hr : new ProviderHealthRecord(p, p == ProviderId.Doubao ? ProviderHealthStatus.Unsupported : ProviderHealthStatus.Disconnected, p.DisplayName());
            QuotaStates[p] = new ProviderQuotaState(p, h, grouped.TryGetValue(p, out var ws) ? ws : []);
        }
        DbEventCount = await Store.EventCountAsync(ct).ConfigureAwait(false);
        DbCursorCount = await Store.CursorCountAsync(ct).ConfigureAwait(false);
        await ReloadReportsAsync(ct).ConfigureAwait(false);
        await RefreshWidgetSnapshotAsync(ct).ConfigureAwait(false);
        NotifyChanged();
    }

    public async Task RefreshAllAsync(bool force = true, CancellationToken ct = default)
    {
        if (Interlocked.CompareExchange(ref _refreshGate, 1, 0) != 0) return;
        IsRefreshing = true;
        NotifyChanged();
        try
        {
            var now = DateTimeOffset.UtcNow;
            var trackedList = Preferences.SnapshotTrackedProviders();
            var targets = trackedList
                .Select(ProviderIdExtensions.Parse).Where(p => p.HasValue).Select(p => p!.Value).ToHashSet();
            targets.UnionWith(Coordinator.WindowsNeedingResetConfirmation(QuotaStates.Values.SelectMany(s => s.Windows), now));

            var ordered = Preferences.SnapshotProviderOrder()
                .Select(ProviderIdExtensions.Parse).Where(p => p.HasValue && targets.Contains(p.Value))
                .Select(p => p!.Value).ToList();

            var tasks = ordered.Select(async p =>
            {
                if (!_adapters.TryGetValue(p, out var adapter)) return ((ProviderId, ProviderFetchResult)?)null;
                if (!Coordinator.TryBeginRefresh(p, now, force)) return null;
                var res = await adapter.FetchQuotaAsync(now, ct).ConfigureAwait(false);
                return (p, res);
            });
            var results = await Task.WhenAll(tasks).ConfigureAwait(false);

            foreach (var item in results)
            {
                if (item.HasValue)
                    await ApplyFetchResultAsync(item.Value.Item1, item.Value.Item2, now, ct).ConfigureAwait(false);
            }

            LastUpdatedAt = DateTimeOffset.Now;
            DbEventCount = await Store.EventCountAsync(ct).ConfigureAwait(false);
            DbCursorCount = await Store.CursorCountAsync(ct).ConfigureAwait(false);
            RecentAlerts = await Store.FetchRecentAlertsAsync(20, ct).ConfigureAwait(false);
            if (Preferences.Alerts.Enabled && Preferences.Alerts.UnusualUsageEnabled)
            {
                var unusual = await AlertEngine.EvaluateUnusualUsageAsync(
                    ProvidersWithUsageEvents, Preferences.Alerts, Store, Preferences.TokenUnitEnum, DateTimeOffset.Now, ct: ct).ConfigureAwait(false);
                if (unusual.Count > 0)
                {
                    AlertsTriggered?.Invoke(unusual);
                    RecentAlerts = await Store.FetchRecentAlertsAsync(20, ct).ConfigureAwait(false);
                }
            }
            await ReloadReportsAsync(ct).ConfigureAwait(false);
            await RefreshWidgetSnapshotAsync(ct).ConfigureAwait(false);
            WriteSharedUsageJsonIfEnabled();
            await Store.ReleaseMemoryAsync(false, ct).ConfigureAwait(false);
        }
        finally
        {
            IsRefreshing = false;
            Interlocked.Exchange(ref _refreshGate, 0);
            NotifyChanged();
        }
    }

    public async Task RefreshProviderAsync(ProviderId provider, bool force = true, CancellationToken ct = default)
    {
        if (!_adapters.TryGetValue(provider, out var adapter)) return;
        var now = DateTimeOffset.UtcNow;
        if (!Coordinator.TryBeginRefresh(provider, now, force)) return;
        var res = await adapter.FetchQuotaAsync(now, ct).ConfigureAwait(false);
        await ApplyFetchResultAsync(provider, res, now, ct).ConfigureAwait(false);
        LastUpdatedAt = DateTimeOffset.Now;
        DbEventCount = await Store.EventCountAsync(ct).ConfigureAwait(false);
        DbCursorCount = await Store.CursorCountAsync(ct).ConfigureAwait(false);
        await ReloadReportsAsync(ct).ConfigureAwait(false);
        await RefreshWidgetSnapshotAsync(ct).ConfigureAwait(false);
        WriteSharedUsageJsonIfEnabled();
        NotifyChanged();
    }

    private async Task ApplyFetchResultAsync(ProviderId p, ProviderFetchResult res, DateTimeOffset now, CancellationToken ct)
    {
        if (!string.IsNullOrEmpty(res.UsageIssue)) UsageIssues[p] = res.UsageIssue;
        else UsageIssues.TryRemove(p, out _);

        var health = Coordinator.CompleteRefresh(p, res, Preferences.RefreshIntervalSeconds, now);
        await Store.UpsertHealthAsync(health, ct).ConfigureAwait(false);
        if (res.Windows.Count > 0)
            await Store.InsertQuotaSnapshotsAsync(res.Windows, ct).ConfigureAwait(false);

        var windows = res.Windows.Count > 0 ? res.Windows : QuotaStates[p].Windows;
        if (p == ProviderId.Codex && res.CodexAccounts is { } report)
        {
            CodexAccounts = report.Directory;
            CodexAccountStates.Clear();
            foreach (var (acctId, acctState) in report.States)
                CodexAccountStates[acctId] = acctState;

            var selId = SelectedCodexAccountId;
            if (!string.IsNullOrEmpty(selId) && report.States.TryGetValue(selId, out var selState))
                QuotaStates[ProviderId.Codex] = selState;
            else
                QuotaStates[ProviderId.Codex] = new ProviderQuotaState(p, health, report.Directory.Accounts.Count == 0 ? [] : windows);
        }
        else
        {
            QuotaStates[p] = new ProviderQuotaState(p, health, windows);
        }

        var exhaustionMap = new Dictionary<string, DateTimeOffset>(StringComparer.Ordinal);
        foreach (var w in windows)
        {
            if (w.Provider == ProviderId.CustomCredits) { QuotaPaces.TryRemove(w.Id, out _); continue; }
            var pace = await Store.ComputeQuotaPaceAsync(w, ct).ConfigureAwait(false);
            if (pace is not null)
            {
                QuotaPaces[w.Id] = pace;
                if (pace.Exhaustion(now) is { } ex) exhaustionMap[w.Id] = ex;
            }
            else QuotaPaces.TryRemove(w.Id, out _);
        }

        var isStale = health.Status is ProviderHealthStatus.Stale or ProviderHealthStatus.Disconnected or ProviderHealthStatus.PermissionDenied;
        if (res.Windows.Count > 0 && !isStale && IsOnline)
        {
            var alerts = await AlertEngine.EvaluateAsync(res.Windows, Preferences.Alerts, IsOnline, isStale, Store, now, exhaustionMap, ct).ConfigureAwait(false);
            if (alerts.Count > 0) AlertsTriggered?.Invoke(alerts);
        }
    }

    public void SelectCodexAccountPin(string? accountId)
    {
        Preferences.CodexPinnedAccountId = string.IsNullOrEmpty(accountId) ? null : accountId;
        SavePreferences();
        var selId = SelectedCodexAccountId;
        if (!string.IsNullOrEmpty(selId) && CodexAccountStates.TryGetValue(selId, out var selState))
            QuotaStates[ProviderId.Codex] = selState;
        _ = RefreshWidgetSnapshotAsync();
        NotifyChanged();
    }

    public async Task SelectPresetAsync(TimeRangePreset preset)
    {
        SelectedRangePreset = preset;
        Preferences.SelectedRangePreset = preset.ToString();
        SelectedBucketId = null;
        SelectedProjectId = null;
        Preferences.Save();
        await ReloadReportsAsync().ConfigureAwait(false);
    }

    public async Task SaveAndSelectCustomIntervalAsync(DateTimeOffset start, DateTimeOffset end, bool exclusiveEnd)
    {
        if (end < start) (start, end) = (end, start);
        SavedCustomInterval = (start, end, exclusiveEnd);
        Preferences.SavedCustomRangeStartUtc = start.ToUniversalTime();
        Preferences.SavedCustomRangeEndUtc = end.ToUniversalTime();
        Preferences.SavedCustomRangeExclusiveEnd = exclusiveEnd;
        Preferences.SelectedRangePreset = TimeRangePreset.Custom.ToString();
        CustomStartDate = start;
        CustomEndDate = end;
        CustomRangeExclusiveEnd = exclusiveEnd;
        SelectedRangePreset = TimeRangePreset.Custom;
        SelectedBucketId = null;
        Preferences.Save();
        await ReloadReportsAsync().ConfigureAwait(false);
    }

    public async Task SelectSavedCustomIntervalAsync()
    {
        if (SavedCustomInterval is not { } saved) return;
        CustomStartDate = saved.Start;
        CustomEndDate = saved.End;
        CustomRangeExclusiveEnd = saved.ExclusiveEnd;
        SelectedRangePreset = TimeRangePreset.Custom;
        Preferences.SelectedRangePreset = TimeRangePreset.Custom.ToString();
        SelectedBucketId = null;
        Preferences.Save();
        await ReloadReportsAsync().ConfigureAwait(false);
    }

    public async Task ClearSavedCustomIntervalAsync()
    {
        SavedCustomInterval = null;
        Preferences.SavedCustomRangeStartUtc = null;
        Preferences.SavedCustomRangeEndUtc = null;
        Preferences.SavedCustomRangeExclusiveEnd = false;
        if (SelectedRangePreset == TimeRangePreset.Custom)
        {
            SelectedRangePreset = TimeRangePreset.Days30;
            Preferences.SelectedRangePreset = TimeRangePreset.Days30.ToString();
            SelectedBucketId = null;
        }
        Preferences.Save();
        await ReloadReportsAsync().ConfigureAwait(false);
    }

    public async Task SelectTemporaryIntervalAsync(DateTimeOffset start, DateTimeOffset end, bool exclusiveEnd)
    {
        if (end < start) (start, end) = (end, start);
        SelectedRangePreset = TimeRangePreset.Custom;
        CustomStartDate = start;
        CustomEndDate = end;
        CustomRangeExclusiveEnd = exclusiveEnd;
        SelectedBucketId = null;
        await ReloadReportsAsync().ConfigureAwait(false);
    }

    public async Task ClearAllFiltersAsync()
    {
        SelectedRangePreset = TimeRangePreset.Days30;
        Preferences.SelectedRangePreset = TimeRangePreset.Days30.ToString();
        CustomRangeExclusiveEnd = false;
        SelectedProviderFilter = null;
        SelectedCompanyFilter = null;
        SelectedModelFilter = null;
        SelectedBucketId = null;
        SelectedProjectId = null;
        ProjectSearchQuery = "";
        Preferences.Save();
        await ReloadReportsAsync().ConfigureAwait(false);
    }

    public void SetDashboardVisible(bool visible)
    {
        IsDashboardVisible = visible;
        if (visible)
        {
            _ = Task.Run(async () =>
            {
                await ReloadReportsAsync().ConfigureAwait(false);
                await RefreshHeatmapAsync().ConfigureAwait(false);
                await RefreshServiceStatusesAsync(force: false).ConfigureAwait(false);
                NotifyChanged();
            });
        }
        else
        {
            // Release heavy chart/report memory immediately when Dashboard closes/suspends
            ActiveReport = AnalyticsReport.Empty;
            UnfilteredRangeReport = AnalyticsReport.Empty;
            HeatmapCells = [];
            DiskSnapshot = null;
            _ = Task.Run(async () =>
            {
                await Store.ReleaseMemoryAsync(false).ConfigureAwait(false);
                MemoryReclaimer.ReleaseUnusedMemory();
            });
        }
    }

    public async Task ReloadReportsAsync(CancellationToken ct = default)
    {
        var engine = new AnalyticsEngine(Pricing);
        var today = PulseDateHelpers.DateRange(TimeRangePreset.Today);
        TodaySummary = await engine.BuildTodaySummaryAsync(Store, today.Start, today.End, ct).ConfigureAwait(false);
        Recent30dByProvider = await Store.FetchProviderRecentTotalsAsync(PulseDateHelpers.DateRange(TimeRangePreset.Days30).Start, ct).ConfigureAwait(false);
        ProvidersWithUsageEvents = await Store.FetchProvidersWithUsageEventsAsync(ct).ConfigureAwait(false);

        if (!IsDashboardVisible) return;

        LifetimeStats = await Store.FetchLifetimeOverviewStatsAsync(ct: ct).ConfigureAwait(false);
        if (LifetimeStats.ResolvedModelRanking.Count > 0)
            ModelRanking = LifetimeStats.ResolvedModelRanking;
        RecentAlerts = await Store.FetchRecentAlertsAsync(20, ct).ConfigureAwait(false);
        if (HeatmapCells.Count == 0)
            HeatmapCells = await Store.FetchDailyTotalsAsync(DateTimeOffset.Now.AddDays(-370), ct: ct).ConfigureAwait(false);

        var range = PulseDateHelpers.DateRange(SelectedRangePreset, customStart: CustomStartDate, customEnd: CustomEndDate, exclusiveEnd: CustomRangeExclusiveEnd);
        var sel = new UsageSelection(SelectedProviderFilter, SelectedBucketId, SelectedProjectId, ProjectSearchQuery, null, SelectedCompanyFilter, SelectedModelFilter);
        var report = await engine.BuildReportAsync(Store, range.Start, range.End, range.IsHourly, ProjectGroups, Subscriptions, sel, ExchangeRates, ct).ConfigureAwait(false);
        ActiveReport = report;
        ActiveSessionScan = new SessionScan(report.Sessions);
        UnfilteredRangeReport = sel.IsFiltered
            ? await engine.BuildReportAsync(Store, range.Start, range.End, range.IsHourly, ProjectGroups, Subscriptions, null, ExchangeRates, ct).ConfigureAwait(false)
            : report;
        SuggestedSimTargets = Pricing.SuggestedTargets(report.Models, DateTimeOffset.Now);

        // Previous period comparison, exact 3-factor GrowthAnalysis, and UsageAdvice
        var prevSpan = SelectedRangePreset != TimeRangePreset.All
            ? PulseDateHelpers.PreviousPeriod(range.Start, range.End)
            : null;
        if (prevSpan is { } ps && !string.IsNullOrEmpty(LifetimeStats.FirstUsedDay)
            && DateTime.TryParseExact(LifetimeStats.FirstUsedDay, "yyyy-MM-dd", System.Globalization.CultureInfo.InvariantCulture, System.Globalization.DateTimeStyles.None, out var firstDt)
            && PulseDateHelpers.LocalMidnight(firstDt, TimeZoneInfo.Local) <= ps.Start)
        {
            var beforeProf = await engine.BuildProfileAsync(Store, ps.Start, ps.End, sel, ProjectGroups, ct).ConfigureAwait(false);
            var afterProf = await engine.BuildProfileAsync(Store, range.Start, range.End, sel, ProjectGroups, ct).ConfigureAwait(false);
            var label = SelectedRangePreset switch
            {
                TimeRangePreset.Today => "较昨日同一时刻",
                TimeRangePreset.Hours24 => "较前 24 小时",
                TimeRangePreset.Days7 => "较前 7 天",
                TimeRangePreset.Days30 => "较前 30 天",
                TimeRangePreset.Days90 => "较前 90 天",
                _ => "较前一段同样时长"
            };
            PreviousPeriod = (ps.Start, ps.End, label, beforeProf.Use);
            Growth = new GrowthAnalysis(beforeProf, afterProf);
            var alt = await engine.CheaperAlternativeAsync(Store, range.Start, range.End, sel, ProjectGroups, report, ct: ct).ConfigureAwait(false);
            Advice = UsageAdvice.Find(report, ActiveSessionScan, afterProf, alt, Preferences.CurrencyEnum, ExchangeRates, Preferences.TokenUnitEnum);
        }
        else
        {
            PreviousPeriod = null;
            Growth = null;
            var alt = await engine.CheaperAlternativeAsync(Store, range.Start, range.End, sel, ProjectGroups, report, ct: ct).ConfigureAwait(false);
            Advice = UsageAdvice.Find(report, ActiveSessionScan, null, alt, Preferences.CurrencyEnum, ExchangeRates, Preferences.TokenUnitEnum);
        }
        NotifyChanged();
    }

    public async Task RefreshHeatmapAsync(ProviderId? provider = null, CancellationToken ct = default)
    {
        HeatmapCells = await Store.FetchDailyTotalsAsync(DateTimeOffset.Now.AddDays(-370), provider, ct).ConfigureAwait(false);
        NotifyChanged();
    }

    public async Task RefreshServiceStatusesAsync(bool force = true, CancellationToken ct = default)
    {
        ServiceStatuses = await StatusClient.FetchStatusesAsync(force, ct).ConfigureAwait(false);
        NotifyChanged();
    }

    public async Task ScanLocalStorageAsync(CancellationToken ct = default)
    {
        DiskSnapshot = await Task.Run(() => LocalDiskStorageScanner.Scan(Paths), ct).ConfigureAwait(false);
        NotifyChanged();
    }

    public async Task SyncOpenRouterPricingAsync(CancellationToken ct = default)
    {
        try
        {
            var resp = await Http.SendAsync(new PulseHttpRequest("GET", new Uri("https://openrouter.ai/api/v1/models"), null, null, 15), ct).ConfigureAwait(false);
            if (resp.StatusCode is >= 200 and < 300)
            {
                var rules = PricingEngine.ParseOpenRouterModelsJson(resp.Body);
                if (rules.Count > 0)
                {
                    PricingEngine.SaveOpenRouterRules(rules);
                    var pe = PricingEngine.LoadDefault();
                    pe.CustomRules = CustomPricingRules;
                    Pricing = pe;
                    await ReloadReportsAsync(ct).ConfigureAwait(false);
                    await RefreshWidgetSnapshotAsync(ct).ConfigureAwait(false);
                }
            }
        }
        catch { }
    }

    public async Task SyncExchangeRatesAsync(CancellationToken ct = default)
    {
        try
        {
            var resp = await Http.SendAsync(new PulseHttpRequest("GET", new Uri("https://open.er-api.com/v6/latest/USD"), null, null, 10), ct).ConfigureAwait(false);
            if (resp.StatusCode is >= 200 and < 300)
            {
                var parsed = LiveExchangeRateStore.ParseAndSave(resp.Body);
                if (parsed is not null)
                {
                    ExchangeRates = parsed;
                    await ReloadReportsAsync(ct).ConfigureAwait(false);
                    await RefreshWidgetSnapshotAsync(ct).ConfigureAwait(false);
                }
            }
        }
        catch { }
    }

    public async Task RefreshWidgetSnapshotAsync(CancellationToken ct = default)
    {
        var now = DateTimeOffset.Now;
        var engine = new AnalyticsEngine(Pricing);
        WidgetMetricsBundle? m = null;
        try { m = await engine.BuildWidgetMetricsAsync(Store, now, ct).ConfigureAwait(false); } catch { }

        var trackedSet = Preferences.SnapshotTrackedProviders().ToHashSet(StringComparer.OrdinalIgnoreCase);
        var slots = new SeriesSlots(m?.ResolvedModelRanking ?? ModelRanking, 8);
        var quotas = new List<PulseWidgetQuotaEntry>();
        foreach (var raw in Preferences.SnapshotProviderOrder())
        {
            if (!trackedSet.Contains(raw)) continue;
            var pid = ProviderIdExtensions.Parse(raw);
            if (!pid.HasValue || !pid.Value.ShowsQuota()) continue;
            var st = QuotaStates[pid.Value];
            var isStale = st.Health.Status == ProviderHealthStatus.Stale;
            foreach (var w in st.DisplayWindows)
            {
                var rem = w.EffectiveRemainingPercent;
                var used = w.EffectiveUsedPercent;
                if (!rem.HasValue || !used.HasValue) continue;
                var ar = w.ResetsAvailableCount.HasValue ? w.ActiveResets(now) : null;
                quotas.Add(new PulseWidgetQuotaEntry(
                    w.Id, pid.Value.ToIdString(), pid.Value.DisplayName(), pid.Value.Abbreviation(),
                    w.PoolName, w.WindowLabel, rem.Value, used.Value, w.ResetsAt, isStale,
                    !isStale && w.IsAtRisk(now),
                    ar?.RemainingCount, ar?.NextExpiration, w.CapturedAt));
            }
        }

        var cur = Preferences.CurrencyEnum;
        var rate = ExchangeRates.GetValueOrDefault(cur, cur.DefaultRateFromUsd());
        var snap = new PulseWidgetSnapshot(
            PulseWidgetSnapshot.SchemaVersion, now, cur.Symbol(), rate, Preferences.TokenUnitStyle,
            Preferences.ShowRemainingMode,
            m?.TodayTokens ?? TodaySummary.TotalTokens,
            m?.YesterdayTokens ?? 0, m?.TodayDeltaPercent,
            m?.TodayCostUsd ?? TodaySummary.EstimatedApiEquivalentUsd,
            m?.TodayCacheSavingsUsd ?? TodaySummary.CacheSavingsUsd,
            m?.TodayHasUnpricedUsage ?? TodaySummary.HasUnpricedUsage,
            m?.Last7dTokens ?? 0, m?.Last7dCostUsd ?? 0,
            m?.Last30dTokens ?? 0, m?.Last30dCostUsd ?? 0,
            m?.AllTimeTokens ?? 0,
            m?.DailyTrend.Select(d => new PulseWidgetDailyPoint(d.Day, d.Tokens)).ToList() ?? [],
            m?.TodayProviders.Select(p => new PulseWidgetProviderEntry(p.Provider.ToIdString(), p.Provider.DisplayName(), p.Tokens, p.SharePercent)).ToList() ?? [],
            m?.TodayModels.Select(x => new PulseWidgetModelEntry($"{x.Provider.ToIdString()}:{x.ModelId}", x.ModelId, x.Provider.ToIdString(), x.Tokens, x.SharePercent, slots.SlotFor(x.ModelId))).ToList() ?? [],
            m?.TopModelsPeriodLabel ?? "近 7 天",
            m?.TopModels.Select(x => new PulseWidgetModelEntry($"{x.Provider.ToIdString()}:{x.ModelId}", x.ModelId, x.Provider.ToIdString(), x.Tokens, x.SharePercent, slots.SlotFor(x.ModelId))).ToList() ?? [],
            quotas,
            m is not null ? new PulseWidgetHeatmap(m.HeatmapWeeks, m.ActiveDays, m.StreakDays) : PulseWidgetHeatmap.Empty,
            m?.Last7dHasUnpricedUsage,
            m?.Last30dHasUnpricedUsage,
            PulseLocalization.Language.ToIdString());

        LatestWidgetSnapshot = snap;
        PulseWidgetSnapshotStore.Write(snap);
        WidgetSnapshotUpdated?.Invoke(snap);
    }

    public void WriteSharedUsageJsonIfEnabled()
    {
        if (!Preferences.SharingEnabled) return;
        var tracked = Preferences.SnapshotTrackedProviders().ToHashSet(StringComparer.OrdinalIgnoreCase);
        var provs = Preferences.SnapshotProviderOrder()
            .Where(tracked.Contains)
            .Select(ProviderIdExtensions.Parse).Where(p => p.HasValue).Select(p => p!.Value)
            .Select(pid =>
            {
                var st = QuotaStates[pid];
                var wins = st.DisplayWindows.Select(w => new SharedWindowDto(
                    w.PoolId, w.PoolName, w.WindowId, w.WindowLabel,
                    w.EffectiveRemainingPercent, w.EffectiveUsedPercent, w.ResetsAt,
                    w.ProjectedExhaustion(), w.CreditsRemaining, w.CreditsUsd,
                    w.ResetsAvailableCount.HasValue ? w.ActiveResets(DateTimeOffset.Now).RemainingCount : null)).ToList();
                return new SharedProviderDto(pid.ToIdString(), pid.DisplayName(), st.Health.Status.ToIdString(),
                    st.Windows.FirstOrDefault(w => w.PlanName is not null)?.PlanName, st.Health.SourceLabel, wins, st.Health.ErrorMessage);
            }).ToList();
        UsageSharingExporter.Write(new UsageShareDocument(1, DateTimeOffset.Now, TodaySummary.TotalTokens, TodaySummary.EstimatedApiEquivalentUsd, TodaySummary.CacheSavingsUsd, provs));
    }

    public bool HasValidData(ProviderId pid)
    {
        if (ProvidersWithUsageEvents.Contains(pid)) return true;
        if (TodaySummary.ByProvider.TryGetValue(pid, out var t) && t.TotalTokens > 0) return true;
        if (Recent30dByProvider.TryGetValue(pid, out var r) && r.Tokens > 0) return true;
        return QuotaStates.TryGetValue(pid, out var st) && st.DisplayWindows.Count > 0;
    }

    public void SetLanguage(AppLanguage lang)
    {
        Preferences.Language = lang.ToIdString();
        PulseLocalization.Select(lang);
        Preferences.Save();
        _ = RefreshWidgetSnapshotAsync();
        if (_dispatcher.HasThreadAccess) { LanguageChanged?.Invoke(); StateChanged?.Invoke(); }
        else _dispatcher.TryEnqueue(() => { LanguageChanged?.Invoke(); StateChanged?.Invoke(); });
    }

    public async Task<UsageRecap?> LoadRecapAsync(RecapPeriod period, int offset = 0, CancellationToken ct = default)
    {
        var now = DateTimeOffset.Now;
        var (start, end) = period.IntervalContaining(now);
        if (offset != 0) (start, end) = period.Move(start, offset);
        var life = LifetimeStats.FirstUsedDay is not null ? LifetimeStats : await Store.FetchLifetimeOverviewStatsAsync(ct: ct).ConfigureAwait(false);
        if (string.IsNullOrEmpty(life.FirstUsedDay)) return null;
        var engine = new AnalyticsEngine(Pricing);
        return await engine.BuildRecapAsync(Store, period, start, end, life.FirstUsedDay, ProjectGroups, now, ct).ConfigureAwait(false);
    }

    public async Task<CostSimulation> RunCostSimulationAsync(string? singleModel, IReadOnlyList<string> targetModels, CancellationToken ct = default)
    {
        var range = PulseDateHelpers.DateRange(SelectedRangePreset, customStart: CustomStartDate, customEnd: CustomEndDate, exclusiveEnd: CustomRangeExclusiveEnd);
        var sel = new UsageSelection(SelectedProviderFilter, SelectedBucketId, SelectedProjectId, ProjectSearchQuery, null, SelectedCompanyFilter, SelectedModelFilter);
        var replacing = string.IsNullOrEmpty(singleModel) ? null : new HashSet<string>(StringComparer.Ordinal) { singleModel };
        var engine = new AnalyticsEngine(Pricing);
        return await engine.SimulateAsync(Store, range.Start, range.End, sel, ProjectGroups, replacing, targetModels, ct: ct).ConfigureAwait(false);
    }

    public void SendTestAlert()
    {
        AlertsTriggered?.Invoke([
            new AlertNotificationPayload(
                "test:" + DateTimeOffset.UtcNow.ToUnixTimeSeconds(),
                ProviderId.Codex, "", "", "", "test",
                PulseLocalization.L("Pulse 测试通知"),
                PulseLocalization.L("能看到这条消息，说明提醒可以正常显示。"))
        ]);
    }

    public void MoveProviderOrder(ProviderId pid, int delta)
    {
        var id = pid.ToIdString();
        var order = Preferences.SnapshotProviderOrder();
        var idx = order.IndexOf(id);
        if (idx < 0) return;
        var target = Math.Clamp(idx + delta, 0, order.Count - 1);
        if (target == idx) return;
        order.RemoveAt(idx);
        order.Insert(target, id);
        Preferences.ProviderOrder = order;
        SavePreferences();
    }

    public void ToggleAntigravityPool(string poolId, bool visible)
    {
        var hidden = Preferences.SnapshotHiddenAgPools();
        if (visible) hidden.RemoveAll(x => string.Equals(x, poolId, StringComparison.OrdinalIgnoreCase));
        else if (!hidden.Contains(poolId, StringComparer.OrdinalIgnoreCase)) hidden.Add(poolId);
        Preferences.HiddenAntigravityPools = hidden;
        SavePreferences();
    }

    public void UpdateDashboardLayout(DashboardLayout layout)
    {
        Preferences.DashboardOverviewLayout = layout.Saved();
        SavePreferences();
    }

    public void ResetDashboardLayout()
    {
        Preferences.DashboardOverviewLayout = null;
        SavePreferences();
    }

    public IReadOnlyList<ProviderId> TrackedQuotaProviders =>
        Preferences.SnapshotProviderOrder().Select(ProviderIdExtensions.Parse).Where(p => p.HasValue).Select(p => p!.Value)
            .Where(p => p.ShowsQuota() && Preferences.SnapshotTrackedProviders().Contains(p.ToIdString())).ToList();

    public IReadOnlyList<ProviderId> TrackedUsageProviders =>
        Preferences.SnapshotProviderOrder().Select(ProviderIdExtensions.Parse).Where(p => p.HasValue).Select(p => p!.Value)
            .Where(p => p != ProviderId.Doubao && Preferences.SnapshotTrackedProviders().Contains(p.ToIdString())).ToList();

    public IReadOnlyList<ProviderId> ProvidersWithData =>
        Preferences.SnapshotProviderOrder().Select(ProviderIdExtensions.Parse).Where(p => p.HasValue).Select(p => p!.Value)
            .Where(p => p != ProviderId.Doubao && HasValidData(p)).ToList();

    public void NotifyChanged()
    {
        if (_dispatcher.HasThreadAccess) StateChanged?.Invoke();
        else _dispatcher.TryEnqueue(() => StateChanged?.Invoke());
    }

    public void SavePreferences()
    {
        Preferences.Save();
        _ = RefreshWidgetSnapshotAsync();
        NotifyChanged();
    }

    public void Dispose()
    {
        _cts?.Cancel();
        _cadenceTimer?.Dispose();
        _watcher?.Dispose();
        _lifecycle?.Dispose();
        if (Preferences.SharingEnabled) UsageSharingExporter.Remove();
        Store.Dispose();
    }
}
