using System.Text.Json;
using Pulse.Core.Abstractions;
using Pulse.Core.Domain;
using Pulse.Core.Widgets;
using Pulse.Windows.Services.Paths;
using Pulse.Windows.Services.Updates;

namespace Pulse.Windows.App.State;

public sealed class FloatingWidgetConfig
{
    public string KindId { get; set; } = "PulseSummary";
    public bool Enabled { get; set; }
    public string Size { get; set; } = "small"; // small | medium | large
    public double? X { get; set; }
    public double? Y { get; set; }
    public double Width { get; set; } = 220;
    public double Height { get; set; } = 160;
    public bool Locked { get; set; }
    public double Opacity { get; set; } = 0.94;
}

public sealed class PulsePreferences
{
    private static readonly object SaveLock = new();

    // Parity with macOS v3.2.1 PulsePreferences
    public string? Language { get; set; }
    public string DisplayStyle { get; set; } = "dualCompact"; // dualCompact | singlePrimary | iconOnly | withTodayStats
    public bool ShowRemainingMode { get; set; } = true;
    public string TokenUnitStyle { get; set; } = "english";
    public string AppearanceMode { get; set; } = "system"; // system | light | dark
    public double RefreshIntervalSeconds { get; set; } = 60.0;
    public bool WakeRefreshEnabled { get; set; } = true;
    public string Currency { get; set; } = "USD";
    public bool CompactTray { get; set; }
    public string TrayDensity { get; set; } = "standard"; // standard | compact | minimal
    public string TrayIconStyle { get; set; } = "logo"; // logo | letters | none
    public string TrayTodayStats { get; set; } = "tokensAndCost"; // tokensAndCost | tokens | cost
    public string TraySymbol { get; set; } = "bars"; // bars | wave | gauge | ring
    public List<string> TrayCodexAccounts { get; set; } = [];
    public Dictionary<string, bool> TrayAccountLabels { get; set; } = new(StringComparer.OrdinalIgnoreCase);
    public List<string>? DashboardOverviewLayout { get; set; }
    public bool SidebarHidden { get; set; }
    public bool ShowInspector { get; set; } = true;
    public bool QuickPanelTodayMode { get; set; }
    public bool QuickPanelPinnedOnly { get; set; }
    public string SelectedRangePreset { get; set; } = "days30";
    public DateTimeOffset? SavedCustomRangeStartUtc { get; set; }
    public DateTimeOffset? SavedCustomRangeEndUtc { get; set; }
    public bool SavedCustomRangeExclusiveEnd { get; set; }

    public List<string> TrackedProviders { get; set; } = ["codex", "antigravity", "deepseek", "claude", "gemini", "opencode"];
    public List<string> TrayVisibleProviders { get; set; } = ["codex", "antigravity"];
    public List<string> ProviderOrder { get; set; } = ProviderIdExtensions.All.Select(p => p.ToIdString()).ToList();
    public Dictionary<string, List<string>> TrayMetrics { get; set; } = new()
    {
        ["codex"] = ["session"],
        ["antigravity"] = ["session", "weekly"],
        ["deepseek"] = ["todayTokens"],
        ["claude"] = ["session"]
    };

    public List<string> HiddenAntigravityPools { get; set; } = [];
    public string AntigravityPinnedPoolId { get; set; } = "gemini";
    public string AntigravityWatchFile { get; set; } = "";
    public bool CodexOnlineOptIn { get; set; } = true;
    public bool AutoAuthEnabled { get; set; } = true;
    public bool ClaudeOnlineOptIn { get; set; }
    public bool ClaudeReadUsageCache { get; set; }
    public bool ClaudeDetectDesktop { get; set; }
    public List<string> ClaudeExtraLogRoots { get; set; } = [];
    public List<string>? CostSimTargets { get; set; }
    public bool SharingEnabled { get; set; }
    public string? CodexPinnedAccountId { get; set; }
    public Dictionary<string, string> CodexAccountNotes { get; set; } = new(StringComparer.OrdinalIgnoreCase);

    public string CustomGatewayUrl { get; set; } = "";
    public string CustomGatewayName { get; set; } = "自定义积分网关";
    public string CustomGatewayDailyLimit { get; set; } = "";
    public string CustomGatewayWeeklyLimit { get; set; } = "";
    public string CustomGatewayMonthlyLimit { get; set; } = "";
    public bool CustomGatewayDeriveLimits { get; set; }
    public int CustomGatewayWeekStart { get; set; } = 2; // 1=Sun, 2=Mon .. 7=Sat
    public int CustomGatewayMonthStart { get; set; } = 1; // 1..28
    public string CustomGatewayTimeZone { get; set; } = "UTC+8"; // UTC+8 | local

    public AlertsConfig Alerts { get; set; } = AlertsConfig.DefaultOff;

    // Update settings (Velopack, independent from macOS Sparkle)
    public bool UpdateCheckOnLaunch { get; set; } = true;
    public bool UpdateAutoCheck { get; set; } = true;
    public int UpdateIntervalHours { get; set; } = 24;
    public bool UpdateAutoDownload { get; set; }
    public string UpdateChannel { get; set; } = ""; // empty = follow bundled version.json channel (beta/stable)
    public string UpdateCustomFeedUrl { get; set; } = "";
    public string? UpdateSkippedVersion { get; set; }

    // Windows-specific settings
    public WslScanMode WslMode { get; set; } = WslScanMode.AutoUnion;
    public CustomDataPaths CustomPaths { get; set; } = new();

    /// <summary>Floating desktop widgets are strictly OFF by default (zero extra window/process).</summary>
    public bool FloatingWidgetsEnabled { get; set; } = false;
    public List<FloatingWidgetConfig> FloatingWidgets { get; set; } =
    [
        new() { KindId = PulseWidgetKind.Summary.ToIdString(), Size = "small", Width = 190, Height = 165 },
        new() { KindId = PulseWidgetKind.Quotas.ToIdString(), Size = "medium", Width = 340, Height = 190 },
        new() { KindId = PulseWidgetKind.AntigravityQuotas.ToIdString(), Size = "medium", Width = 340, Height = 190 },
        new() { KindId = PulseWidgetKind.DailyModels.ToIdString(), Size = "small", Width = 210, Height = 175 },
        new() { KindId = PulseWidgetKind.TopModels.ToIdString(), Size = "medium", Width = 320, Height = 195 },
        new() { KindId = PulseWidgetKind.Heatmap.ToIdString(), Size = "medium", Width = 380, Height = 195 }
    ];

    public static PulsePreferences Load()
    {
        var path = PulseDataPaths.SettingsPath();
        var hasEarlierData = File.Exists(path) || File.Exists(PulseDataPaths.DefaultDatabasePath());
        PulsePreferences p;
        if (!File.Exists(path))
        {
            p = new PulsePreferences();
        }
        else
        {
            try
            {
                p = JsonSerializer.Deserialize<PulsePreferences>(File.ReadAllBytes(path)) ?? new PulsePreferences();
            }
            catch
            {
                p = new PulsePreferences();
            }
        }
        p.Normalize(hasEarlierData);
        return p;
    }

    public void Save()
    {
        lock (SaveLock)
        {
            var path = PulseDataPaths.SettingsPath();
            Directory.CreateDirectory(Path.GetDirectoryName(path)!);
            var tmp = path + ".tmp";
            File.WriteAllBytes(tmp, JsonSerializer.SerializeToUtf8Bytes(this, new JsonSerializerOptions { WriteIndented = true }));
            File.Move(tmp, path, true);
        }
    }

    public List<string> SnapshotTrackedProviders() { lock (SaveLock) return TrackedProviders.ToList(); }
    public List<string> SnapshotTrayVisibleProviders() { lock (SaveLock) return TrayVisibleProviders.ToList(); }
    public List<string> SnapshotProviderOrder() { lock (SaveLock) return ProviderOrder.ToList(); }
    public List<string> SnapshotClaudeExtraRoots() { lock (SaveLock) return ClaudeExtraLogRoots.ToList(); }
    public List<string> SnapshotHiddenAgPools() { lock (SaveLock) return HiddenAntigravityPools.ToList(); }

    private void Normalize(bool hasEarlierData)
    {
        if (string.IsNullOrWhiteSpace(Language))
            Language = hasEarlierData ? "zh-Hans" : "system";
        TrayCodexAccounts ??= [];
        HiddenAntigravityPools ??= [];
        ClaudeExtraLogRoots ??= [];
        CustomPaths ??= new CustomDataPaths();
        Alerts ??= AlertsConfig.DefaultOff;
        // Auto-migrate legacy DeepSeek balance pin to todayTokens (matching macOS v2.6.1)
        if (TrayMetrics.TryGetValue("deepseek", out var ds))
        {
            ds.RemoveAll(m => m == "balance");
            if (ds.Count == 0) ds.Add("todayTokens");
        }
        TrayAccountLabels ??= new(StringComparer.OrdinalIgnoreCase);
        if (CompactTray && string.Equals(TrayDensity, "standard", StringComparison.OrdinalIgnoreCase))
            TrayDensity = "compact";
        foreach (var id in ProviderIdExtensions.All.Select(p => p.ToIdString()))
        {
            if (!ProviderOrder.Contains(id)) ProviderOrder.Add(id);
        }
    }

    public Pulse.Core.Localization.AppLanguage LanguageEnum =>
        Pulse.Core.Localization.AppLanguageExtensions.Saved(Language, hasEarlierData: false);

    public TrayIconStyle TrayIconStyleEnum => (TrayIconStyle ?? "").Trim().ToLowerInvariant() switch
    {
        "letters" => Pulse.Core.Domain.TrayIconStyle.Letters,
        "none" => Pulse.Core.Domain.TrayIconStyle.None,
        _ => Pulse.Core.Domain.TrayIconStyle.Logo
    };

    public TrayTodayStatsMode TrayTodayStatsEnum => (TrayTodayStats ?? "").Trim().ToLowerInvariant() switch
    {
        "tokens" => TrayTodayStatsMode.Tokens,
        "cost" => TrayTodayStatsMode.Cost,
        _ => TrayTodayStatsMode.TokensAndCost
    };

    public TraySymbolStyle TraySymbolEnum => (TraySymbol ?? "").Trim().ToLowerInvariant() switch
    {
        "wave" => TraySymbolStyle.Wave,
        "gauge" => TraySymbolStyle.Gauge,
        "ring" => TraySymbolStyle.Ring,
        _ => TraySymbolStyle.Bars
    };

    public DashboardLayout OverviewLayout => DashboardLayout.Parse(DashboardOverviewLayout);

    public CurrencyCode CurrencyEnum => CurrencyCodeExtensions.Parse(Currency);
    public TokenUnitStyle TokenUnitEnum => TokenUnitStyleExtensions.Parse(TokenUnitStyle);
    public TrayDisplayDensity TrayDensityEnum => TrayDisplayDensityExtensions.Parse(TrayDensity);
    public bool ShowCodexAccountLabel(TrayDisplayDensity? density = null)
    {
        var d = density ?? TrayDensityEnum;
        return TrayAccountLabels.TryGetValue(d.ToIdString(), out var show) ? show : d.DefaultShowCodexAccountLabel();
    }
    public void SetShowCodexAccountLabel(TrayDisplayDensity density, bool show)
    {
        TrayAccountLabels ??= new(StringComparer.OrdinalIgnoreCase);
        TrayAccountLabels[density.ToIdString()] = show;
    }
    public UpdateChannel UpdateChannelEnum => string.Equals(UpdateChannel, "beta", StringComparison.OrdinalIgnoreCase) ? Services.Updates.UpdateChannel.Beta : Services.Updates.UpdateChannel.Stable;
    public AppAppearanceMode AppearanceEnum => AppearanceMode switch
    {
        "light" => AppAppearanceMode.Light,
        "dark" => AppAppearanceMode.Dark,
        _ => AppAppearanceMode.System
    };
}
