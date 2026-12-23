using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Pulse.Core.Domain;
using Pulse.Core.Localization;
using Pulse.Windows.App.Controls;
using Pulse.Windows.App.State;

namespace Pulse.Windows.App.Views.Dashboard;

public static class QuotasPage
{
    public static UIElement Build(PulseAppState state, Action<string, ProviderId?> navigate, Action<string?> openSettings)
    {
        var now = DateTimeOffset.Now;
        var showRem = state.Preferences.ShowRemainingMode;
        var hiddenAg = state.Preferences.SnapshotHiddenAgPools().ToHashSet(StringComparer.OrdinalIgnoreCase);
        var root = new StackPanel { Spacing = 14, Padding = new Thickness(20, 8, 20, 24) };

        // Upstream service status bar
        if (state.ServiceStatuses.Count > 0)
        {
            var statusRow = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 10 };
            foreach (var s in state.ServiceStatuses)
            {
                var col = s.Status switch
                {
                    "operational" => PulseColors.Emerald,
                    "degraded" or "maintenance" => PulseColors.WarmAmber,
                    "outage" => PulseColors.CoralRose,
                    _ => PulseColors.CoolSlate
                };
                var label = s.Status == "operational" ? s.Name : $"{s.Name}: {PulseLocalization.Display(s.Detail)}";
                statusRow.Children.Add(DashboardControls.Badge(label, col, 11));
            }
            root.Children.Add(DashboardControls.Card(statusRow, state, 10));
        }

        // Reorderable quota cards
        var order = state.TrackedQuotaProviders;
        for (var idx = 0; idx < order.Count; idx++)
        {
            var pid = order[idx];
            if (!state.QuotaStates.TryGetValue(pid, out var st)) continue;
            var cardSp = new StackPanel { Spacing = 10 };

            var head = new Grid { ColumnSpacing = 8 };
            head.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            head.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            head.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            head.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            head.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

            head.Children.Add(ProviderIconFactory.Create(pid, 20));
            var titleStack = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, VerticalAlignment = VerticalAlignment.Center };
            titleStack.Children.Add(DashboardControls.Heading(pid.DisplayName(), 15));
            titleStack.Children.Add(DashboardControls.Badge(
                DashboardControls.QuotaSourceBadgeText(st.DisplayWindows.FirstOrDefault()?.SourceKind ?? st.Health.SourceLabel),
                PulseColors.CoolSlate));
            if (st.Health.Status == ProviderHealthStatus.Stale)
                titleStack.Children.Add(DashboardControls.Badge(PulseLocalization.L("已过期"), PulseColors.WarmAmber));
            Grid.SetColumn(titleStack, 1);
            head.Children.Add(titleStack);

            var upBtn = new Button { Content = new FontIcon { Glyph = "\uE70E", FontSize = 10 }, Padding = new Thickness(6, 3, 6, 3), IsEnabled = idx > 0 };
            upBtn.Click += (_, _) => state.MoveProviderOrder(pid, -1);
            Grid.SetColumn(upBtn, 2);
            head.Children.Add(upBtn);

            var dnBtn = new Button { Content = new FontIcon { Glyph = "\uE70D", FontSize = 10 }, Padding = new Thickness(6, 3, 6, 3), IsEnabled = idx < order.Count - 1 };
            dnBtn.Click += (_, _) => state.MoveProviderOrder(pid, 1);
            Grid.SetColumn(dnBtn, 3);
            head.Children.Add(dnBtn);

            var refBtn = new Button { Content = new FontIcon { Glyph = "\uE72C", FontSize = 12 }, Padding = new Thickness(6, 4, 6, 4) };
            refBtn.Click += (_, _) => _ = state.RefreshProviderAsync(pid, true);
            Grid.SetColumn(refBtn, 4);
            head.Children.Add(refBtn);
            cardSp.Children.Add(head);

            // Multi-account Codex compact layout (fits 3 accounts per screen)
            if (pid == ProviderId.Codex && state.CodexAccounts.Accounts.Count > 1)
            {
                foreach (var acct in state.CodexAccounts.Accounts)
                {
                    if (!state.CodexAccountStates.TryGetValue(acct.Id, out var ast)) continue;
                    var aBox = new StackPanel { Spacing = 4, Margin = new Thickness(0, 2, 0, 2) };
                    aBox.Children.Add(new TextBlock { Text = acct.DisplayName(state.Preferences.CodexAccountNotes), FontSize = 12, FontWeight = FontWeights.SemiBold });
                    foreach (var w in ast.DisplayWindows)
                        aBox.Children.Add(BuildWindowRow(w, state, showRem, ast.Health.Status == ProviderHealthStatus.Stale, now));
                    cardSp.Children.Add(aBox);
                }
            }
            else
            {
                var wins = st.DisplayWindows
                    .Where(w => pid != ProviderId.Antigravity || !hiddenAg.Contains(w.PoolId))
                    .ToList();
                if (wins.Count == 0)
                {
                    var err = string.IsNullOrEmpty(st.Health.ErrorMessage) ? PulseLocalization.L("暂无配额数据") : PulseLocalization.Display(st.Health.ErrorMessage);
                    var emptyRow = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 10 };
                    emptyRow.Children.Add(DashboardControls.Subtle(err, 12));
                    if (pid == ProviderId.Claude)
                    {
                        var openBtn = new Button { Content = PulseLocalization.L("前往设置开启"), FontSize = 11, Padding = new Thickness(8, 3, 8, 3) };
                        openBtn.Click += (_, _) => openSettings("sources");
                        emptyRow.Children.Add(openBtn);
                    }
                    cardSp.Children.Add(emptyRow);
                }
                else
                {
                    foreach (var w in wins)
                        cardSp.Children.Add(BuildWindowRow(w, state, showRem, st.Health.Status == ProviderHealthStatus.Stale, now));

                    if (pid == ProviderId.Claude && st.Health.Status == ProviderHealthStatus.Stale && !string.IsNullOrEmpty(st.Health.ErrorMessage))
                    {
                        var noteRow = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
                        noteRow.Children.Add(DashboardControls.Subtle(PulseLocalization.Display(st.Health.ErrorMessage), 11));
                        var goBtn = new Button { Content = PulseLocalization.L("前往设置开启"), FontSize = 11, Padding = new Thickness(8, 2, 8, 2) };
                        goBtn.Click += (_, _) => openSettings("sources");
                        noteRow.Children.Add(goBtn);
                        cardSp.Children.Add(noteRow);
                    }
                }
            }

            if (pid == ProviderId.Antigravity)
            {
                var poolRow = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
                poolRow.Children.Add(DashboardControls.Subtle(PulseLocalization.L("Antigravity 显示的模型组"), 11));
                foreach (var (poolId, poolLabel) in new[] { ("gemini", "Gemini"), ("3p", "Claude / GPT"), ("argon", "Argon") })
                {
                    var cb = new CheckBox { Content = poolLabel, IsChecked = !hiddenAg.Contains(poolId), FontSize = 11, MinWidth = 70 };
                    cb.Click += (_, _) => state.ToggleAntigravityPool(poolId, cb.IsChecked == true);
                    poolRow.Children.Add(cb);
                }
                cardSp.Children.Add(poolRow);
            }

            cardSp.Children.Add(DashboardControls.Subtle(
                $"{DashboardControls.FormatQuotaSourceLabel(st.Health.SourceLabel)} · {PulseDateHelpers.Age(st.DisplayWindows.FirstOrDefault()?.CapturedAt ?? now, now)}", 10.5));
            root.Children.Add(DashboardControls.Card(cardSp, state, 14));
        }

        // DeepSeek pay-as-you-go card (usage/cost only — never fake quota bars)
        if (state.TrackedUsageProviders.Contains(ProviderId.DeepSeek))
        {
            var cur = state.Preferences.CurrencyEnum;
            var unit = state.Preferences.TokenUnitEnum;
            var dsToday = state.TodaySummary.ByProvider.GetValueOrDefault(ProviderId.DeepSeek);
            var ds30 = state.Recent30dByProvider.GetValueOrDefault(ProviderId.DeepSeek);
            var dsSp = new StackPanel { Spacing = 8 };
            var dsHead = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
            dsHead.Children.Add(ProviderIconFactory.Create(ProviderId.DeepSeek, 18));
            dsHead.Children.Add(DashboardControls.Heading("DeepSeek", 15));
            dsHead.Children.Add(DashboardControls.Badge(PulseLocalization.L("账户余额"), PulseColors.CoolSlate));
            dsSp.Children.Add(dsHead);
            dsSp.Children.Add(DashboardControls.Subtle(
                $"{PulseLocalization.L("今天")}: {PulseDateHelpers.FormatCompactTokens(dsToday?.TotalTokens ?? 0, unit)} · " +
                $"{EstimateText.Label(dsToday?.EstimatedUsd ?? 0, dsToday?.UnpricedEvents > 0 ? 1 : 0, Math.Max(dsToday?.TotalTokens ?? 0, 2), cur, state.ExchangeRates)} · " +
                $"{PulseLocalization.L("近 30 天")}: {PulseDateHelpers.FormatCompactTokens(ds30.Tokens, unit)}"));
            root.Children.Add(DashboardControls.Card(dsSp, state, 14));
        }

        return root;
    }

    private static UIElement BuildWindowRow(QuotaWindowSnapshot w, PulseAppState state, bool showRem, bool isStale, DateTimeOffset now)
    {
        var val = showRem ? w.EffectiveRemainingPercent : w.EffectiveUsedPercent;
        var used = w.EffectiveUsedPercent ?? 0;
        var atRisk = !isStale && w.IsAtRisk(now);
        var sp = new StackPanel { Spacing = 3 };

        var top = new Grid { ColumnSpacing = 8 };
        top.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        top.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        top.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        top.Children.Add(DashboardControls.MakeCell($"{PulseLocalization.Display(w.PoolName)} · {PulseLocalization.Display(w.WindowLabel)}", 0, true));

        var metaParts = new List<string>();
        if (w.ResetsAt.HasValue)
        {
            var cd = PulseDateHelpers.CompactCountdown(w.ResetsAt, now);
            metaParts.Add(cd is not null ? cd : PulseDateHelpers.FormatLocalClock(w.ResetsAt, now));
        }
        if (state.QuotaPaces.TryGetValue(w.Id, out var pace) && pace.IsFresh(now) && pace.Exhaustion(now) is { } ex)
            metaParts.Add($"⏳ {PulseDateHelpers.CompactCountdown(ex, now)}");
        if (w.ResetsAvailableCount.HasValue)
        {
            var ar = w.ActiveResets(now);
            metaParts.Add($"🔄 {ar.RemainingCount}");
        }
        top.Children.Add(DashboardControls.MakeCell(string.Join(" · ", metaParts), 1, false, TextAlignment.Right, PulseColors.CoolSlate));

        var col = PulseColors.QuotaStatus(used, atRisk, isStale);
        var pctText = val.HasValue ? $"{val.Value:F0}%" : "—";
        top.Children.Add(DashboardControls.MakeCell(pctText, 2, true, TextAlignment.Right, col));
        sp.Children.Add(top);

        if (val.HasValue)
            sp.Children.Add(new QuotaProgressTrack(val.Value / 100.0, used / 100.0, w.ExpectedUsedFraction(now), 7, showRem, atRisk, isStale));
        return sp;
    }
}
