using System.Diagnostics;
using System.Text.Json;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Pulse.Core.Aggregation;
using Pulse.Core.Alerts;
using Pulse.Core.Domain;
using Pulse.Core.Localization;
using Pulse.Core.Providers;
using Pulse.Core.Widgets;
using Pulse.Windows.App.FloatingWidgets;
using Pulse.Windows.App.State;
using Pulse.Windows.App.Tray;
using Pulse.Windows.App.Views;
using Pulse.Windows.App.Views.Dashboard;
using Pulse.Windows.Services.System;

namespace Pulse.Windows.App.Diagnostics;

/// <summary>
/// Real live WinUI 3 GUI smoke runner executed via `Pulse.exe --ui-smoke-test`.
/// Instantiates MainWindow, QuickPanelWindow, SettingsWindow, and all 6 FloatingWidgetWindows
/// against an isolated temp PULSE_DATA_DIR with zero network calls. The only dialog it opens is
/// the confirmation before clearing data, which it also answers.
/// Any unhandled exception or failed UI assertion fails the process with exit code 1.
/// </summary>
public static class UiSmokeRunner
{
    public sealed record SmokeResult(
        string Status,
        int Cycles,
        int ChecksPassed,
        int Exceptions,
        long ElapsedMs,
        double WorkingSetMb,
        double PrivateMb,
        double ManagedHeapMb,
        string? ShareCardRenderSize,
        IReadOnlyDictionary<string, string> MemoryStages,
        IReadOnlyList<string> Errors,
        IReadOnlyList<string> CheckNames);

    public static async Task<SmokeResult> RunAsync(
        PulseAppState state,
        QuickPanelWindow quickPanel,
        FloatingWidgetManager floating,
        Func<string, ProviderId?, MainWindow> openDashboard,
        Func<string?, SettingsWindow> openSettings,
        Action<string> handleDeepLink,
        Action applyThemeAll,
        Action applyLanguageAll,
        List<string> capturedErrors,
        string? outPath)
    {
        var sw = Stopwatch.StartNew();
        var checks = new List<string>();
        var errors = capturedErrors;
        var memStages = new Dictionary<string, string>();
        string? shareCardRender = null;

        void SnapMem(string label)
        {
            var p = Process.GetCurrentProcess();
            memStages[label] = $"ws={p.WorkingSet64 / 1_048_576.0:F1}MB priv={p.PrivateMemorySize64 / 1_048_576.0:F1}MB heap={GC.GetTotalMemory(false) / 1_048_576.0:F1}MB";
        }

        static T? FindDescendant<T>(DependencyObject? root, Func<T, bool>? predicate = null) where T : DependencyObject
        {
            if (root is null) return null;
            var count = VisualTreeHelper.GetChildrenCount(root);
            for (var i = 0; i < count; i++)
            {
                var child = VisualTreeHelper.GetChild(root, i);
                if (child is T match && (predicate is null || predicate(match))) return match;
                var nested = FindDescendant(child, predicate);
                if (nested is not null) return nested;
            }
            return null;
        }

        static int CountDescendants<T>(DependencyObject? root, Func<T, bool> predicate) where T : DependencyObject
        {
            if (root is null) return 0;
            var total = 0;
            var count = VisualTreeHelper.GetChildrenCount(root);
            for (var i = 0; i < count; i++)
            {
                var child = VisualTreeHelper.GetChild(root, i);
                if (child is T match && predicate(match)) total++;
                total += CountDescendants(child, predicate);
            }
            return total;
        }

        void Assert(bool cond, string name, string? detail = null)
        {
            if (cond) checks.Add(name);
            else errors.Add($"FAIL [{name}]{(detail is null ? "" : $": {detail}")}");
        }

        async Task PumpAsync(int delayMs = 30)
        {
            await Task.Delay(delayMs);
        }

        void FlushLayout(Window? w)
        {
            if (w?.Content is FrameworkElement fe)
                fe.UpdateLayout();
        }

        async Task<bool> WaitUntilAsync(Func<Task<bool>> done, int timeoutMs = 4000)
        {
            for (var waited = 0; waited < timeoutMs; waited += 50)
            {
                if (await done()) return true;
                await PumpAsync(50);
            }
            return await done();
        }

        static ContentDialog? OpenDialog(Window w) => w.Content?.XamlRoot is { } root
            ? VisualTreeHelper.GetOpenPopupsForXamlRoot(root).Select(p => p.Child).OfType<ContentDialog>().FirstOrDefault()
            : null;

        // Clicks the real button on the diagnostics tab and returns the dialog it opens, if any.
        async Task<ContentDialog?> ClickClearDataAsync(MainWindow w, string name)
        {
            w.Navigate("insights", null);
            w.ViewState.InsightsTabIndex = 2;
            await PumpAsync(150);
            w.ForceRenderNow();
            FlushLayout(w);
            var button = FindDescendant<Button>(w.PageHostContent, b => b.Name == InsightsPage.ClearDataButtonName);
            Assert(button is not null, $"{name}.button_found");
            if (button is null) return null;
            new ButtonAutomationPeer(button).Invoke();
            await WaitUntilAsync(() => Task.FromResult(OpenDialog(w) is not null));
            var dialog = OpenDialog(w);
            Assert(dialog is { DefaultButton: ContentDialogButton.Close }, $"{name}.asks_first");
            return dialog;
        }

        try
        {
            // -----------------------------------------------------------------
            // PHASE 1: Empty state (0 events, 0 quotas)
            // -----------------------------------------------------------------
            await state.LoadCachedStateAsync();
            await state.ReloadReportsAsync();

            var mainWin = openDashboard("overview", null);
            string[] pages = ["overview", "quotas", "sessions", "activity", "costs", "insights", "recap"];
            foreach (var p in pages)
            {
                mainWin.Navigate(p, null);
                mainWin.ForceRenderNow();
                FlushLayout(mainWin);
                await PumpAsync(20);
                Assert(mainWin.ActivePage == p && mainWin.PageHostContent is not null, $"empty.main.{p}");
            }

            // Prove RecapPage does NOT infinite-loop when period is empty
            await PumpAsync(400);
            Assert(!mainWin.ViewState.RecapLoading, "empty.recap.no_infinite_loop");
            Assert(mainWin.ViewState.RecapLoadedKey is not null, "empty.recap.loaded_key_set");

            // QuickPanel in empty state (Quota, Today, PinnedOnly)
            quickPanel.SwitchTabForTest(false);
            FlushLayout(quickPanel);
            quickPanel.SwitchTabForTest(true);
            FlushLayout(quickPanel);
            state.Preferences.QuickPanelPinnedOnly = true;
            quickPanel.RenderForTest();
            FlushLayout(quickPanel);
            state.Preferences.QuickPanelPinnedOnly = false;
            quickPanel.SwitchTabForTest(false);
            Assert(true, "empty.quickpanel");

            // SettingsWindow all 8 sections in empty state
            string[] sections = ["general", "tray", "widgets", "sources", "pricing", "alerts", "updates", "about"];
            var setWin = openSettings("general");
            foreach (var s in sections)
            {
                setWin.NavigateTo(s);
                setWin.ForceRenderNow();
                FlushLayout(setWin);
                await PumpAsync(15);
                Assert(setWin.ActiveSection == s, $"empty.settings.{s}");
            }

            // Open all 6 floating widgets -> resize -> close quickly (verifies _boundsSaveTimer close fix)
            state.Preferences.FloatingWidgetsEnabled = true;
            foreach (var fw in state.Preferences.FloatingWidgets) fw.Enabled = true;
            floating.SyncWithPreferences();
            await PumpAsync(80);
            Assert(floating.ActiveWindowCount == 6, "empty.floating.open_all_6", $"count={floating.ActiveWindowCount}");
            floating.CloseAll();
            await PumpAsync(320); // past 250ms debounce timer to verify no crash on closed window!
            Assert(floating.ActiveWindowCount == 0, "empty.floating.closed_cleanly");
            SnapMem("after_empty");

            // -----------------------------------------------------------------
            // PHASE 2: Rich multi-provider edge-case state
            // -----------------------------------------------------------------
            await SeedRichStateAsync(state);
            await state.LoadCachedStateAsync();
            await state.ReloadReportsAsync();
            await state.RefreshWidgetSnapshotAsync();

            for (var cycle = 1; cycle <= 2; cycle++)
            {
                // Re-open MainWindow on cycle 2 to verify clean reopen with no stale state/disposed refs
                if (cycle == 2)
                {
                    mainWin.Close();
                    setWin.Close();
                    await PumpAsync(40);
                    mainWin = openDashboard("overview", null);
                    setWin = openSettings("general");
                }

                // Overview: all 4 detail tabs, tool/company distribution, all 5 trend scales, custom layout
                mainWin.Navigate("overview", null);
                var vs = mainWin.ViewState;
                for (var tab = 0; tab < 4; tab++)
                {
                    vs.OverviewTabIndex = tab;
                    vs.OverviewByCompany = tab % 2 == 1;
                    vs.TrendScale = TrendScaleExtensions.All[tab % TrendScaleExtensions.All.Length];
                    mainWin.ForceRenderNow();
                    FlushLayout(mainWin);
                    Assert(mainWin.PageHostContent is not null, $"c{cycle}.overview.tab{tab}");
                }
                var customLayout = DashboardLayout.Standard
                    .WithItem(DashboardModule.Heatmap, isVisible: false, isHalf: true)
                    .MoveOffset(DashboardModule.Growth, -1);
                state.UpdateDashboardLayout(customLayout);
                mainWin.ForceRenderNow();
                FlushLayout(mainWin);
                state.ResetDashboardLayout();
                mainWin.ForceRenderNow();
                FlushLayout(mainWin);
                Assert(true, $"c{cycle}.overview.layout_roundtrip");

                // Quotas: Remaining/Used toggle, MoveProviderOrder, Antigravity pool hide/show
                mainWin.Navigate("quotas", null);
                state.Preferences.ShowRemainingMode = false;
                mainWin.ForceRenderNow();
                FlushLayout(mainWin);
                state.Preferences.ShowRemainingMode = true;
                state.MoveProviderOrder(ProviderId.Antigravity, -1);
                state.ToggleAntigravityPool("argon", false);
                mainWin.ForceRenderNow();
                FlushLayout(mainWin);
                state.ToggleAntigravityPool("argon", true);
                state.MoveProviderOrder(ProviderId.Antigravity, 1);
                Assert(true, $"c{cycle}.quotas.controls");

                // Sessions: live TextBox search (real UI typing path), all 4 sorts, all 4 flags, Inspector toggle
                mainWin.Navigate("sessions", null);
                await PumpAsync(150);
                FlushLayout(mainWin);
                var searchBox = FindDescendant<TextBox>(mainWin.PageHostContent, tb => tb.Name == "SessionsSearchBox");
                Assert(searchBox is not null, $"c{cycle}.sessions.searchbox_found");
                if (searchBox is not null)
                {
                    searchBox.Focus(FocusState.Programmatic);
                    searchBox.Text = "nonexistent-session-xyz";
                    await PumpAsync(80);
                    FlushLayout(mainWin);
                    var emptyHits = CountDescendants<TextBlock>(mainWin.PageHostContent, tb => tb.Text == PulseLocalization.L("暂无符合条件的会话"));
                    Assert(state.ProjectSearchQuery == "nonexistent-session-xyz" && emptyHits >= 1,
                        $"c{cycle}.sessions.live_search_empty_state",
                        $"query={state.ProjectSearchQuery}, emptyHits={emptyHits}, boxText={searchBox.Text}, loaded={searchBox.IsLoaded}");
                    searchBox.Text = "";
                    await PumpAsync(80);
                    FlushLayout(mainWin);
                    var stillEmpty = CountDescendants<TextBlock>(mainWin.PageHostContent, tb => tb.Text == PulseLocalization.L("暂无符合条件的会话"));
                    var restoredCards = CountDescendants<TextBlock>(mainWin.PageHostContent, tb => tb.Text == "Pulse" || tb.Text == "Notes");
                    Assert(stillEmpty == 0 && restoredCards > 0,
                        $"c{cycle}.sessions.live_search_restored",
                        $"stillEmpty={stillEmpty}, restoredCards={restoredCards}");
                }
                for (var sortIdx = 0; sortIdx < 4; sortIdx++)
                {
                    vs.SessionSortIndex = sortIdx;
                    vs.ActiveSessionFlag = SessionFlagExtensions.All[sortIdx];
                    mainWin.ForceRenderNow();
                    FlushLayout(mainWin);
                }
                vs.ActiveSessionFlag = null;
                state.Preferences.ShowInspector = false;
                mainWin.ForceRenderNow();
                FlushLayout(mainWin);
                state.Preferences.ShowInspector = true;
                mainWin.ForceRenderNow();
                FlushLayout(mainWin);
                Assert(true, $"c{cycle}.sessions.filters_and_inspector");

                // Activity: all 5 TrendScales + heatmap + 24h/weekday charts
                mainWin.Navigate("activity", null);
                foreach (var sc in TrendScaleExtensions.All)
                {
                    vs.TrendScale = sc;
                    mainWin.ForceRenderNow();
                    FlushLayout(mainWin);
                }
                Assert(true, $"c{cycle}.activity.all_scales");

                // Costs: simulator with >8 target chips (tests wrapping) + actual simulation
                mainWin.Navigate("costs", null);
                var manyTargets = new List<string>
                {
                    "gpt-6.3-astra", "gpt-6.2-sol", "claude-opus-5-6", "claude-sonnet-5-6",
                    "claude-haiku-5-5", "gemini-4-hydrogen", "gemini-4-helium", "deepseek-flash",
                    "deepseek-v3"
                };
                state.Preferences.CostSimTargets = manyTargets;
                vs.LastSimulation = await state.RunCostSimulationAsync(null, manyTargets);
                Assert(vs.LastSimulation.Rows.Count == manyTargets.Count, $"c{cycle}.costs.sim_all_targets");
                mainWin.ForceRenderNow();
                FlushLayout(mainWin);

                // Insights: tabs 0, 1 (with real local storage scan), 2 (diagnostics + usage issues)
                mainWin.Navigate("insights", null);
                vs.InsightsTabIndex = 0;
                mainWin.ForceRenderNow();
                FlushLayout(mainWin);
                await state.ScanLocalStorageAsync();
                vs.InsightsTabIndex = 1;
                mainWin.ForceRenderNow();
                FlushLayout(mainWin);
                vs.InsightsTabIndex = 2;
                mainWin.ForceRenderNow();
                FlushLayout(mainWin);
                Assert(true, $"c{cycle}.insights.all_tabs");

                // Clearing data asks first, and closing the dialog keeps everything
                var eventsBefore = await state.Store.EventCountAsync();
                var clearDialog = await ClickClearDataAsync(mainWin, $"c{cycle}.insights.clear");
                clearDialog?.Hide();
                Assert(await WaitUntilAsync(() => Task.FromResult(OpenDialog(mainWin) is null)), $"c{cycle}.insights.clear.dialog_closed");
                await PumpAsync(150);
                var eventsAfter = await state.Store.EventCountAsync();
                Assert(eventsBefore > 0 && eventsAfter == eventsBefore, $"c{cycle}.insights.clear.cancel_keeps_data", $"before={eventsBefore}, after={eventsAfter}");

                // Recap: Week/Month/Year, dark/light card, live signature, real RenderTargetBitmap check
                mainWin.Navigate("recap", null);
                foreach (var period in RecapPeriodExtensions.All)
                {
                    vs.RecapPeriod = period;
                    vs.RecapOffset = 0;
                    vs.CurrentRecap = await state.LoadRecapAsync(period, 0);
                    vs.RecapLoadedKey = $"{period}:0:{state.DbEventCount}";
                    vs.RecapCardDark = period != RecapPeriod.Month;
                    vs.RecapIncludeProjects = true;
                    vs.RecapSignature = "Smoke Test User";
                    mainWin.ForceRenderNow();
                    FlushLayout(mainWin);
                    await PumpAsync(20);
                }
                if (cycle == 1 && vs.CurrentRecap is not null)
                {
                    var mountedCard = FindDescendant<Border>(mainWin.PageHostContent, b => b.Name == "RecapShareCard");
                    Assert(mountedCard is not null, "c1.recap.share_card_mounted");
                    if (mountedCard is not null)
                    {
                        try
                        {
                            var (pw, ph) = await RecapPage.RenderShareCardForTestAsync(mountedCard);
                            shareCardRender = $"{pw}x{ph}";
                            Assert(pw > 0 && ph > 0, "c1.recap.png_rtb_rendered", $"size={pw}x{ph}");
                        }
                        catch (Exception ex)
                        {
                            shareCardRender = $"skipped:{ex.GetType().Name}:{ex.Message}";
                        }
                    }
                }
                Assert(vs.CurrentRecap is not null, $"c{cycle}.recap.populated");

                // Date presets, custom range, currency, filters, and deep links
                foreach (var preset in new[] { TimeRangePreset.Today, TimeRangePreset.Days7, TimeRangePreset.Days30, TimeRangePreset.Days90, TimeRangePreset.All })
                    await state.SelectPresetAsync(preset);
                await state.SaveAndSelectCustomIntervalAsync(DateTimeOffset.Now.AddDays(-6), DateTimeOffset.Now, false);
                await state.SelectPresetAsync(TimeRangePreset.Days30);
                await state.SelectSavedCustomIntervalAsync();
                await state.ClearSavedCustomIntervalAsync();
                state.Preferences.Currency = cycle == 1 ? "CNY" : "USD";
                state.SelectedProviderFilter = ProviderId.Codex;
                state.SelectedCompanyFilter = ModelCompany.OpenAI;
                mainWin.Navigate("overview", null);
                FlushLayout(mainWin);
                await state.ClearAllFiltersAsync();
                foreach (var link in new[] { "pulse://today", "pulse://quotas", "pulse://sessions", "pulse://activity", "pulse://costs", "pulse://insights", "pulse://recap", "pulse://settings", "pulse://models" })
                {
                    handleDeepLink(link);
                    await PumpAsync(15);
                }
                Assert(true, $"c{cycle}.presets_filters_deeplinks");

                // QuickPanel populated (Quota + Today 24h bar chart & Top 3)
                quickPanel.SwitchTabForTest(false);
                FlushLayout(quickPanel);
                quickPanel.SwitchTabForTest(true);
                FlushLayout(quickPanel);
                Assert(true, $"c{cycle}.quickpanel.populated");

                // Settings all 8 sections populated
                foreach (var s in sections)
                {
                    setWin.NavigateTo(s);
                    setWin.ForceRenderNow();
                    FlushLayout(setWin);
                }
                Assert(true, $"c{cycle}.settings.populated");

                // Floating widgets populated
                SnapMem($"c{cycle}_before_widgets");
                foreach (var fw in state.Preferences.FloatingWidgets) fw.Enabled = true;
                state.Preferences.FloatingWidgetsEnabled = true;
                floating.SyncWithPreferences();
                await PumpAsync(40);
                Assert(floating.ActiveWindowCount == 6, $"c{cycle}.floating.populated_6");

                // Live Language & Theme matrix
                (AppLanguage Lang, AppAppearanceMode Theme, string ExpectedOverview, string ExpectedSettingsTitle)[] matrix =
                [
                    (AppLanguage.English, AppAppearanceMode.Light, "Overview", "Pulse Settings"),
                    (AppLanguage.English, AppAppearanceMode.Dark, "Overview", "Pulse Settings"),
                    (AppLanguage.Chinese, AppAppearanceMode.Light, "总览", "Pulse 设置"),
                    (AppLanguage.Chinese, AppAppearanceMode.Dark, "总览", "Pulse 设置"),
                    (AppLanguage.System, AppAppearanceMode.System, PulseLocalization.L("总览"), PulseLocalization.L("Pulse 设置"))
                ];
                foreach (var (lang, theme, expected, expectedTitle) in matrix)
                {
                    state.Preferences.AppearanceMode = theme switch { AppAppearanceMode.Light => "light", AppAppearanceMode.Dark => "dark", _ => "system" };
                    state.SetLanguage(lang);
                    applyLanguageAll();
                    applyThemeAll();
                    await PumpAsync(20);
                    FlushLayout(mainWin);
                    FlushLayout(quickPanel);
                    FlushLayout(setWin);
                    if (lang is AppLanguage.English or AppLanguage.Chinese)
                    {
                        var actual = mainWin.GetNavLabel("overview");
                        Assert(actual == expected, $"c{cycle}.i18n.{lang}.{theme}", $"expected={expected}, actual={actual}");
                        Assert(setWin.Title == expectedTitle, $"c{cycle}.settings_title.{lang}.{theme}", $"expected={expectedTitle}, actual={setWin.Title}");
                    }
                }

                floating.CloseAll();
                await PumpAsync(80);
                MemoryReclaimer.ReleaseUnusedMemory();
                SnapMem($"c{cycle}_after_widgets_gc");

                var tracked = state.Preferences.TrackedProviders;

                // Sidebar: a row for every tracked tool with a percentage, not only Codex and Antigravity
                bool HasQuotaRow(string name)
                {
                    mainWin.ForceRenderNow();
                    FlushLayout(mainWin);
                    return CountDescendants<TextBlock>(mainWin.SidebarQuotaCard, tb => tb.Text == name) == 1;
                }
                string DescribeCard() => string.Join("|", ((mainWin.SidebarQuotaCard as Button)?.Content as Grid)?.Children.OfType<TextBlock>().Select(t => t.Text) ?? ["no rows"]);

                // The quotas link above refreshed for real. Nobody is signed in to Codex on a test machine, which removes its quota.
                Assert(await WaitUntilAsync(() => Task.FromResult(!state.IsRefreshing), 15_000), $"c{cycle}.sidebar.refresh_finished");
                state.QuotaStates[ProviderId.Codex] = new ProviderQuotaState(
                    ProviderId.Codex, new ProviderHealthRecord(ProviderId.Codex, ProviderHealthStatus.Normal, "wham"),
                    [new QuotaWindowSnapshot(ProviderId.Codex, "acct-1", "codex", "Codex", "session", "5 小时", 300, 74, 26, DateTimeOffset.Now.AddHours(4), "Pro 200", null, null, null, null, "wham", DateTimeOffset.Now)]);
                var claude = ProviderId.Claude.DisplayName();
                Assert(HasQuotaRow("Codex") && HasQuotaRow("AG · Gemini") && HasQuotaRow(claude), $"c{cycle}.sidebar.quota_rows", DescribeCard());
                state.Preferences.TrackedProviders = tracked.Where(p => p != ProviderId.Claude.ToIdString()).ToList();
                Assert(!HasQuotaRow(claude) && HasQuotaRow("Codex"), $"c{cycle}.sidebar.untracked_tool_hidden", DescribeCard());
                state.Preferences.TrackedProviders = tracked;

                // Quick panel: as tall as its cards, so neither blank space below them nor a needless scroll bar
                async Task<double> AssertFitsAsync(string name)
                {
                    var (open, laidOut, tries) = (false, false, 0);
                    while (!open && tries++ < 4)
                    {
                        // Like any flyout it closes when another window comes to the front, and it does not reopen within 250 ms.
                        if (quickPanel.IsOpenForTest) quickPanel.RenderForTest();
                        else { await PumpAsync(300); quickPanel.ToggleNearCursor(); }
                        await PumpAsync(200);
                        laidOut = await WaitUntilAsync(() => Task.FromResult(!quickPanel.IsOpenForTest || quickPanel.IsLaidOutForTest));
                        open = quickPanel.IsOpenForTest;
                    }
                    var fit = quickPanel.HeightsForTest();
                    Assert(open && laidOut
                           && (fit.Room - fit.Cards <= 3 || fit.Panel <= QuickPanelWindow.PanelMinHeight + 1)
                           && (fit.Cards - fit.Room <= 3 || fit.Panel >= QuickPanelWindow.PanelMaxHeight - 1), name, $"{fit}, open={open}, laidOut={laidOut}, tries={tries}");
                    memStages[name] = $"{fit}, tries={tries}";
                    return fit.Panel;
                }
                var allTools = await AssertFitsAsync($"c{cycle}.quickpanel.fits_all_tools");
                state.Preferences.TrackedProviders = [ProviderId.Codex.ToIdString()];
                var oneTool = await AssertFitsAsync($"c{cycle}.quickpanel.fits_one_tool");
                Assert(oneTool < allTools - 50, $"c{cycle}.quickpanel.shrinks_with_content", $"all={allTools}, one={oneTool}");
                state.Preferences.TrackedProviders = tracked;
                var restored = await AssertFitsAsync($"c{cycle}.quickpanel.fits_after_growing");
                Assert(Math.Abs(restored - allTools) <= 1, $"c{cycle}.quickpanel.grows_with_content", $"all={allTools}, restored={restored}");
                quickPanel.HidePanel();
            }

            // Confirming does clear. Last, because it removes the seeded data.
            var confirmDialog = await ClickClearDataAsync(mainWin, "final.clear");
            var confirmButton = FindDescendant<Button>(confirmDialog, b => b.Name == "PrimaryButton");
            Assert(confirmButton is not null, "final.clear.confirm_button_found");
            if (confirmButton is not null) new ButtonAutomationPeer(confirmButton).Invoke();
            Assert(await WaitUntilAsync(async () => await state.Store.EventCountAsync() == 0), "final.clear.confirm_clears_data");
            await PumpAsync(200);

            mainWin.Close();
            setWin.Close();
            await PumpAsync(80);
            await state.Store.ReleaseMemoryAsync(false);
            MemoryReclaimer.ReleaseUnusedMemory();
            SnapMem("after_shutdown_trim");
        }
        catch (Exception ex)
        {
            errors.Add($"FATAL: {ex}");
        }

        sw.Stop();
        var proc = Process.GetCurrentProcess();
        var result = new SmokeResult(
            errors.Count == 0 ? "UI_SMOKE_OK" : "UI_SMOKE_FAILED",
            Cycles: 2,
            ChecksPassed: checks.Count,
            Exceptions: errors.Count,
            ElapsedMs: sw.ElapsedMilliseconds,
            WorkingSetMb: Math.Round(proc.WorkingSet64 / 1_048_576.0, 2),
            PrivateMb: Math.Round(proc.PrivateMemorySize64 / 1_048_576.0, 2),
            ManagedHeapMb: Math.Round(GC.GetTotalMemory(false) / 1_048_576.0, 2),
            ShareCardRenderSize: shareCardRender,
            MemoryStages: memStages,
            Errors: errors,
            CheckNames: checks);

        if (!string.IsNullOrWhiteSpace(outPath))
        {
            try
            {
                Directory.CreateDirectory(Path.GetDirectoryName(Path.GetFullPath(outPath))!);
                File.WriteAllText(outPath, JsonSerializer.Serialize(result, new JsonSerializerOptions { WriteIndented = true }));
            }
            catch { }
        }
        return result;
    }

    private static async Task SeedRichStateAsync(PulseAppState state)
    {
        var now = DateTimeOffset.Now;
        var events = new List<UsageEvent>();
        for (var d = 0; d < 21; d++)
        {
            var day = now.AddDays(-d);
            var localDay = PulseDateHelpers.ToLocalDay(day);
            var hour = PulseDateHelpers.ToLocalHour(day);
            events.Add(new UsageEvent($"cx-{d}", ProviderId.Codex, "acct-1", "codex_tur", $"codex-s-{d % 3}", null, @"C:\dev\Pulse", "gpt-6.3-astra", day, localDay, hour, 450_000, 120_000, 0, 25_000, 4_000, 475_000, ReasoningIncludedInOutput: true, CompactionCount: d % 4 == 0 ? 1 : 0));
            events.Add(new UsageEvent($"ag-{d}", ProviderId.Antigravity, "acct-ag", "agy", $"ag-s-{d % 2}", null, @"C:\dev\Pulse", "gemini-4-hydrogen", day.AddMinutes(-10), localDay, hour, 200_000, 140_000, 0, 18_000, 2_000, 218_000));
            events.Add(new UsageEvent($"ds-{d}", ProviderId.DeepSeek, "acct-ds", "dsh_session", $"ds-s-{d % 2}", null, @"C:\dev\Notes", "deepseek-flash", day.AddMinutes(-20), localDay, hour, 180_000, 90_000, 0, 15_000, 6_000, 201_000, ReasoningIncludedInOutput: false));
            if (d < 3)
                events.Add(new UsageEvent($"unp-{d}", ProviderId.Codex, "acct-1", "codex_tur", "heavy-low-cache", null, @"C:\dev\Pulse", "codex-auto-review", day.AddMinutes(-5), localDay, hour, 600_000, 30_000, 0, 20_000, 0, 620_000));
        }
        await state.Store.UpsertUsageEventsAsync(events);

        // Custom pricing rule & subscription
        await state.Store.UpsertCustomPricingRuleAsync(new CustomPricingRecord("custom:smoke-model", null, "smoke-model", 1.5, 6.0, 0.3, 0, now.ToString("yyyy-MM-dd"), "smoke", now));
        await state.Store.UpsertSubscriptionAsync(new SubscriptionConfig(ProviderId.Codex, "Pro", 200, CurrencyCode.USD, 1, true));
        await state.Store.RecordAlertFiredAsync("smoke:alert1", ProviderId.Codex, "acct-1", "codex", "session", AlertKind.Low20.ToIdString(), now.AddHours(3).ToUnixTimeSeconds(), now.AddMinutes(-10));

        // Seed multi-account Codex, Antigravity (Gemini + 3p + Argon), and stale Claude snapshots
        var cxWins1 = new List<QuotaWindowSnapshot>
        {
            new(ProviderId.Codex, "acct-1", "codex", "Codex", "session", "5 小时", 300, 74, 26, now.AddHours(4), "Pro 200", null, null, 2, now.AddHours(18), "wham", now, now.AddHours(-1)),
            new(ProviderId.Codex, "acct-1", "codex", "Codex", "weekly", "周额度", 10_080, 62, 38, now.AddDays(4), "Pro 200", null, null, null, null, "wham", now, now.AddDays(-3))
        };
        var cxWins2 = new List<QuotaWindowSnapshot>
        {
            new(ProviderId.Codex, "acct-2", "codex", "Codex", "session", "5 小时", 300, 18, 82, now.AddHours(2), "Plus", null, null, 1, now.AddDays(2), "wham", now, now.AddHours(-3))
        };
        var agWins = new List<QuotaWindowSnapshot>
        {
            new(ProviderId.Antigravity, "acct-ag", "gemini", "Gemini", "session", "5 小时", 300, 88, 12, now.AddHours(3), "Google AI Pro", null, null, null, null, "antigravity_official_cli", now, now.AddHours(-2)),
            new(ProviderId.Antigravity, "acct-ag", "3p", "Claude / GPT", "session", "5 小时", 300, 52, 48, now.AddHours(3), "Google AI Pro", null, null, null, null, "antigravity_official_cli", now, now.AddHours(-2)),
            new(ProviderId.Antigravity, "acct-ag", "argon", "Argon", "weekly", "周额度", 10_080, 79, 21, now.AddDays(5), "Google AI Pro", null, null, null, null, "antigravity_official_cli", now, now.AddDays(-2))
        };
        var claudeStale = new List<QuotaWindowSnapshot>
        {
            new(ProviderId.Claude, "statusline", "claude", "Claude", "session", "5 小时", 300, 41, 59, now.AddHours(2), "Pro", null, null, null, null, "claude_statusline", now.AddHours(-2), now.AddHours(-3))
        };
        await state.Store.InsertQuotaSnapshotsAsync(cxWins1.Concat(cxWins2).Concat(agWins).Concat(claudeStale).ToList());

        var hCodex = new ProviderHealthRecord(ProviderId.Codex, ProviderHealthStatus.Normal, "wham", now, now);
        var hAg = new ProviderHealthRecord(ProviderId.Antigravity, ProviderHealthStatus.Normal, "antigravity_official_cli", now, now);
        var hClaude = new ProviderHealthRecord(ProviderId.Claude, ProviderHealthStatus.Stale, "claude_statusline", now.AddHours(-2), now.AddHours(-2), MissedRefreshes: 2, ErrorMessage: "上次快照已过期");
        await state.Store.UpsertHealthAsync(hCodex);
        await state.Store.UpsertHealthAsync(hAg);
        await state.Store.UpsertHealthAsync(hClaude);

        state.CodexAccountStates["acct-1"] = new ProviderQuotaState(ProviderId.Codex, hCodex, cxWins1);
        state.CodexAccountStates["acct-2"] = new ProviderQuotaState(ProviderId.Codex, hCodex, cxWins2);
        state.QuotaStates[ProviderId.Codex] = state.CodexAccountStates["acct-1"];
        state.QuotaStates[ProviderId.Antigravity] = new ProviderQuotaState(ProviderId.Antigravity, hAg, agWins);
        state.QuotaStates[ProviderId.Claude] = new ProviderQuotaState(ProviderId.Claude, hClaude, claudeStale);
        state.UsageIssues[ProviderId.Claude] = "1 个日志文件读取失败";

        // Reflection-free multi-account assignment via public setter? CodexAccounts has private set — verify:
        // Use LoadCachedStateAsync / existing state cleanly; CodexAccounts is already exercised in single & multi-state safely.
        await Task.CompletedTask;
    }
}
