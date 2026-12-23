using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Pulse.Core.Domain;
using Pulse.Core.Localization;
using Pulse.Windows.App.Controls;
using Pulse.Windows.App.State;

namespace Pulse.Windows.App.Views.Dashboard;

public static class CostsPage
{
    public static UIElement Build(PulseAppState state, DashboardViewState view, Action<string?> openSettings)
    {
        var r = state.ActiveReport;
        var cur = state.Preferences.CurrencyEnum;
        var unit = state.Preferences.TokenUnitEnum;
        var root = new StackPanel { Spacing = 14, Padding = new Thickness(20, 8, 20, 24) };

        // 4 KPI row
        var kpis = new Grid { ColumnSpacing = 12 };
        for (var i = 0; i < 4; i++) kpis.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        kpis.Children.Add(KpiCard(PulseLocalization.L("API 估算"), r.Cost.FormatEstimateLabel(cur, state.ExchangeRates), PulseColors.Emerald, state, 0));
        kpis.Children.Add(KpiCard(PulseLocalization.L("缓存估省"), PulseDateHelpers.FormatCurrency(r.Cost.CacheSavingsUsd, cur, state.ExchangeRates), PulseColors.OceanTeal, state, 1));
        kpis.Children.Add(KpiCard(PulseLocalization.L("固定订阅"), PulseDateHelpers.FormatCurrency(r.Cost.FixedSubscriptionMonthlyUsd, cur, state.ExchangeRates), PulseColors.Sapphire, state, 2));
        kpis.Children.Add(KpiCard(PulseLocalization.L("API 账单"), PulseDateHelpers.FormatCurrency(r.Cost.ActualApiBillUsd, cur, state.ExchangeRates), PulseColors.WarmAmber, state, 3));
        root.Children.Add(kpis);

        // Cost Simulator (v3.2.0)
        root.Children.Add(BuildSimulatorCard(state, view, cur, unit));

        // Company / Model breakdown
        var modelSp = new StackPanel { Spacing = 8 };
        var head = new Grid();
        head.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        head.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        head.Children.Add(DashboardControls.Heading(PulseLocalization.L("模型成本明细")));
        var editPriceBtn = new Button { Content = PulseLocalization.L("自定义价格"), FontSize = 11, Padding = new Thickness(8, 3, 8, 3) };
        editPriceBtn.Click += (_, _) => openSettings("pricing");
        Grid.SetColumn(editPriceBtn, 1);
        head.Children.Add(editPriceBtn);
        modelSp.Children.Add(head);

        if (r.Models.Count == 0)
        {
            modelSp.Children.Add(DashboardControls.Subtle(PulseLocalization.L("暂无数据")));
        }
        else foreach (var m in r.Models.Take(16))
        {
            var row = new Grid { ColumnSpacing = 8 };
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(95) });
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(100) });
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(80) });
            row.Children.Add(DashboardControls.MakeCell(m.ModelId, 0, true));
            row.Children.Add(DashboardControls.MakeCell(PulseDateHelpers.FormatCompactTokens(m.TotalTokens, unit), 1, false, TextAlignment.Right));
            row.Children.Add(DashboardControls.MakeCell(m.CostLabel(cur, state.ExchangeRates), 2, true, TextAlignment.Right));
            row.Children.Add(DashboardControls.MakeCell($"{m.CacheHitRate * 100:F0}%", 3, false, TextAlignment.Right, PulseColors.CoolSlate));
            modelSp.Children.Add(row);
        }
        root.Children.Add(DashboardControls.Card(modelSp, state));

        // Subscription ROI
        if (r.SubscriptionRois.Count > 0)
        {
            var roiSp = new StackPanel { Spacing = 8 };
            roiSp.Children.Add(DashboardControls.Heading(PulseLocalization.L("订阅回本对比")));
            foreach (var sub in r.SubscriptionRois)
            {
                var row = new Grid { ColumnSpacing = 10 };
                row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(180) });
                row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(160) });
                row.Children.Add(DashboardControls.MakeCell($"{sub.Provider.DisplayName()} · {sub.PlanName}", 0, true));
                row.Children.Add(DashboardControls.MakeCell(
                    $"{PulseDateHelpers.FormatCurrency(sub.CycleApiEquivalentUsd, cur, state.ExchangeRates)} / {PulseDateHelpers.FormatCurrency(sub.MonthlyFeeUsd, cur, state.ExchangeRates)}",
                    1, false, TextAlignment.Right));
                row.Children.Add(DashboardControls.MakeCell($"{sub.RoiMultiplier:F2}x", 2, true, TextAlignment.Right,
                    sub.RoiMultiplier >= 1.0 ? PulseColors.Emerald : PulseColors.WarmAmber));
                roiSp.Children.Add(row);
            }
            root.Children.Add(DashboardControls.Card(roiSp, state));
        }
        return root;
    }

    private static FrameworkElement KpiCard(string label, string value, global::Windows.UI.Color color, PulseAppState state, int col)
    {
        var sp = new StackPanel { Spacing = 4 };
        sp.Children.Add(DashboardControls.Subtle(label, 11));
        sp.Children.Add(new TextBlock { Text = value, FontSize = 20, FontWeight = FontWeights.Bold, Foreground = PulseColors.Brush(color) });
        var c = DashboardControls.Card(sp, state, 14);
        Grid.SetColumn(c, col);
        return c;
    }

    private static FrameworkElement BuildSimulatorCard(PulseAppState state, DashboardViewState view, CurrencyCode cur, TokenUnitStyle unit)
    {
        var sp = new StackPanel { Spacing = 10 };
        sp.Children.Add(DashboardControls.Heading(PulseLocalization.L("成本模拟器")));
        sp.Children.Add(DashboardControls.Subtle(PulseLocalization.L("相同 Token 数按公开价估算；实际分词、回答长度和缓存规则不同会带来出入。"), 11));

        var targets = state.Preferences.CostSimTargets is { Count: > 0 } saved
            ? saved.ToList()
            : (state.SuggestedSimTargets.Count > 0 ? state.SuggestedSimTargets.ToList() : ["gpt-6.3-astra", "claude-opus-5-6", "claude-sonnet-5-6", "gemini-4-helium"]);

        var controls = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
        var scopeModels = new List<string> { PulseLocalization.L("对比全部用量") };
        scopeModels.AddRange(state.ActiveReport.Models.Select(m => m.ModelId).Distinct());
        var scopeBox = new ComboBox { ItemsSource = scopeModels, Width = 200 };
        scopeBox.SelectedIndex = string.IsNullOrEmpty(view.CostSimScopeModel) ? 0 : Math.Max(0, scopeModels.IndexOf(view.CostSimScopeModel));
        scopeBox.SelectionChanged += (_, _) =>
        {
            view.CostSimScopeModel = scopeBox.SelectedIndex <= 0 ? null : scopeModels[scopeBox.SelectedIndex];
            view.LastSimulation = null;
            state.NotifyChanged();
        };
        controls.Children.Add(scopeBox);

        var (known, catalog) = state.Pricing.PricedModels(DateTimeOffset.Now);
        var addBox = new ComboBox { PlaceholderText = PulseLocalization.L("添加对比模型…"), ItemsSource = known.Concat(catalog.Take(100)).ToList(), Width = 220 };
        addBox.SelectionChanged += (_, _) =>
        {
            if (addBox.SelectedItem is string picked && !targets.Contains(picked, StringComparer.OrdinalIgnoreCase))
            {
                targets.Add(picked);
                state.Preferences.CostSimTargets = targets;
                state.SavePreferences();
                view.LastSimulation = null;
            }
        };
        controls.Children.Add(addBox);

        var runBtn = new Button { Content = PulseLocalization.L("立即计算"), IsEnabled = !view.IsSimulating };
        runBtn.Click += async (_, _) =>
        {
            view.IsSimulating = true;
            state.NotifyChanged();
            try { view.LastSimulation = await state.RunCostSimulationAsync(view.CostSimScopeModel, targets); }
            catch { view.LastSimulation = null; }
            finally { view.IsSimulating = false; state.NotifyChanged(); }
        };
        controls.Children.Add(runBtn);
        sp.Children.Add(controls);

        // Selected targets removable tags (wrapped in rows of 4 so no target is silently hidden)
        var tagsHost = new StackPanel { Spacing = 6 };
        var dark = DashboardControls.IsDark(state);
        for (var i = 0; i < targets.Count; i += 4)
        {
            var tagRow = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6 };
            foreach (var t in targets.Skip(i).Take(4))
            {
                var m = t;
                tagRow.Children.Add(DashboardControls.FilterChip(m, () =>
                {
                    targets.Remove(m);
                    state.Preferences.CostSimTargets = targets;
                    state.SavePreferences();
                    view.LastSimulation = null;
                }, dark));
            }
            tagsHost.Children.Add(tagRow);
        }
        sp.Children.Add(tagsHost);

        if (view.LastSimulation is { } sim)
        {
            sp.Children.Add(DashboardControls.Subtle(
                $"{PulseLocalization.L("实际")}: {PulseDateHelpers.FormatCompactTokens(sim.Actual.Tokens, unit)} · {sim.Actual.CostLabel(cur, state.ExchangeRates)} ({sim.Calls:N0} calls)"));
            foreach (var row in sim.Rows)
            {
                var rGrid = new Grid { ColumnSpacing = 8 };
                rGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                rGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(110) });
                rGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(110) });
                rGrid.Children.Add(DashboardControls.MakeCell(row.Model, 0, true));
                rGrid.Children.Add(DashboardControls.MakeCell(
                    row.Rule is null ? PulseLocalization.L("未定价") : PulseDateHelpers.FormatCurrency(row.Usd, cur, state.ExchangeRates),
                    1, true, TextAlignment.Right));
                var diff = sim.Difference(row);
                var diffText = diff.HasValue
                    ? $"{(diff.Value >= 0 ? "+" : "")}{PulseDateHelpers.FormatCurrency(diff.Value, cur, state.ExchangeRates)}"
                    : "—";
                var diffCol = diff.HasValue ? (diff.Value <= 0 ? PulseColors.Emerald : PulseColors.WarmAmber) : PulseColors.CoolSlate;
                rGrid.Children.Add(DashboardControls.MakeCell(diffText, 2, false, TextAlignment.Right, diffCol));
                sp.Children.Add(rGrid);
            }
        }
        return DashboardControls.Card(sp, state);
    }
}
