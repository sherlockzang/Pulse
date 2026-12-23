using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Pulse.Core.Aggregation;
using Pulse.Core.Domain;
using Pulse.Core.Localization;
using Pulse.Windows.App.Controls;
using Pulse.Windows.App.State;
using Windows.ApplicationModel.DataTransfer;
using Windows.UI;

namespace Pulse.Windows.App.Views.Dashboard;

public static class DashboardControls
{
    public static bool IsDark(PulseAppState state) => state.Preferences.AppearanceEnum switch
    {
        AppAppearanceMode.Light => false,
        AppAppearanceMode.Dark => true,
        _ => Application.Current.RequestedTheme == ApplicationTheme.Dark
    };

    public static Border Card(UIElement child, PulseAppState state, double padding = 16)
    {
        var dark = IsDark(state);
        return new Border
        {
            CornerRadius = new CornerRadius(10),
            Padding = new Thickness(padding),
            Background = PulseColors.SurfaceCardBrush(dark),
            BorderBrush = PulseColors.SurfaceStrokeBrush(dark),
            BorderThickness = new Thickness(1),
            Child = child
        };
    }

    public static TextBlock Heading(string text, double size = 14) => new()
    {
        Text = text,
        FontSize = size,
        FontWeight = FontWeights.SemiBold
    };

    public static TextBlock Subtle(string text, double size = 11) => new()
    {
        Text = text,
        FontSize = size,
        Opacity = 0.65,
        TextWrapping = TextWrapping.Wrap
    };

    public static Border Badge(string text, Color tint, double fontSize = 10) => new()
    {
        CornerRadius = new CornerRadius(5),
        Padding = new Thickness(6, 2, 6, 2),
        Background = PulseColors.Brush(Color.FromArgb(34, tint.R, tint.G, tint.B)),
        BorderBrush = PulseColors.Brush(Color.FromArgb(90, tint.R, tint.G, tint.B)),
        BorderThickness = new Thickness(1),
        VerticalAlignment = VerticalAlignment.Center,
        Child = new TextBlock { Text = text, FontSize = fontSize, FontWeight = FontWeights.SemiBold, Foreground = PulseColors.Brush(tint) }
    };

    public static void AddStatCell(Grid grid, int col, string label, string value, Color? valueColor = null)
    {
        var sp = new StackPanel { Spacing = 2 };
        sp.Children.Add(new TextBlock { Text = label, FontSize = 11, Opacity = 0.6 });
        var tb = new TextBlock { Text = value, FontSize = 15, FontWeight = FontWeights.SemiBold };
        if (valueColor.HasValue) tb.Foreground = PulseColors.Brush(valueColor.Value);
        sp.Children.Add(tb);
        Grid.SetColumn(sp, col);
        grid.Children.Add(sp);
    }

    public static Border FilterChip(string label, Action onRemove, bool isDark)
    {
        var btn = new Button
        {
            Content = new StackPanel
            {
                Orientation = Orientation.Horizontal,
                Spacing = 4,
                Children =
                {
                    new TextBlock { Text = label, FontSize = 11 },
                    new FontIcon { Glyph = "\uE711", FontSize = 9, Opacity = 0.7 }
                }
            },
            Padding = new Thickness(8, 3, 6, 3),
            CornerRadius = new CornerRadius(12),
            Background = PulseColors.ControlFillBrush(isDark),
            BorderThickness = new Thickness(1),
            BorderBrush = PulseColors.SurfaceStrokeBrush(isDark)
        };
        btn.Click += (_, _) => onRemove();
        return new Border { Child = btn };
    }

    public static SeriesSlots Slots(PulseAppState state) =>
        new(state.ModelRanking.Count > 0 ? state.ModelRanking : state.LifetimeStats.ResolvedModelRanking, PulseColors.SeriesCount);

    public static string QuotaSourceBadgeText(string sourceKind)
    {
        var lower = (sourceKind ?? "").ToLowerInvariant();
        if (lower.Contains("custom_credits") || lower.Contains("manual") || lower.Contains("budget"))
            return PulseLocalization.L("手动预算");
        if (lower.Contains("balance") || lower.Contains("credits"))
            return PulseLocalization.L("账户余额");
        return PulseLocalization.L("官方额度");
    }

    public static string FormatQuotaSourceLabel(string raw)
    {
        var lower = (raw ?? "").ToLowerInvariant();
        if (lower == "antigravity_official_cli") return PulseLocalization.L("官方 agy");
        if (lower == "antigravity_cloudcode") return "Google Cloud Code";
        if (lower == "claude_desktop_history") return PulseLocalization.L("Claude Desktop 本地记录");
        if (lower == "claude_usage_cache") return PulseLocalization.L("Claude Code 本地缓存");
        if (lower == "claude_statusline") return PulseLocalization.L("官方 StatusLine");
        if (lower.Contains("wham") || lower.Contains("online") || lower.Contains("api") || lower.Contains("oauth"))
            return PulseLocalization.L("在线实时接口");
        if (lower.Contains("rollout") || lower.Contains("local"))
            return PulseLocalization.L("本地会话日志");
        return PulseLocalization.Display(raw ?? "");
    }

    public static void CopyText(string text)
    {
        try
        {
            var dp = new DataPackage();
            dp.SetText(text);
            Clipboard.SetContent(dp);
        }
        catch { }
    }

    public static TextBlock MakeCell(string text, int col, bool bold = false, TextAlignment align = TextAlignment.Left, Color? color = null)
    {
        var tb = new TextBlock
        {
            Text = text,
            FontSize = 12,
            TextTrimming = TextTrimming.CharacterEllipsis,
            VerticalAlignment = VerticalAlignment.Center,
            HorizontalTextAlignment = align,
            FontWeight = bold ? FontWeights.SemiBold : FontWeights.Normal
        };
        if (color.HasValue) tb.Foreground = PulseColors.Brush(color.Value);
        Grid.SetColumn(tb, col);
        return tb;
    }

    public static UIElement BuildGrowthCard(PulseAppState state)
    {
        var g = state.Growth;
        var unit = state.Preferences.TokenUnitEnum;
        var cur = state.Preferences.CurrencyEnum;
        var sp = new StackPanel { Spacing = 10 };
        sp.Children.Add(Heading(PulseLocalization.L("用量变化原因")));

        if (g is null || g.Effects.Count == 0)
        {
            sp.Children.Add(Subtle(PulseLocalization.L("需要完整的上一段同样时长记录才能分解变化原因。")));
            return Card(sp, state);
        }

        var pct = g.Ratio.HasValue ? $"{(g.Change >= 0 ? "+" : "")}{g.Ratio.Value * 100:F1}%" : "—";
        var deltaCol = g.Change > 0 ? PulseColors.WarmAmber : PulseColors.Emerald;
        var headRow = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 10 };
        headRow.Children.Add(new TextBlock
        {
            Text = $"{(g.Change >= 0 ? "+" : "")}{PulseDateHelpers.FormatCompactTokens(g.Change, unit)} ({pct})",
            FontSize = 20,
            FontWeight = FontWeights.Bold,
            Foreground = PulseColors.Brush(deltaCol)
        });
        if (state.PreviousPeriod is { } pp)
            headRow.Children.Add(Badge(PulseLocalization.Display(pp.Label), PulseColors.CoolSlate));
        sp.Children.Add(headRow);

        foreach (var eff in g.Effects)
        {
            var r = new Grid { ColumnSpacing = 8 };
            r.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            r.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            r.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(90) });
            r.Children.Add(MakeCell(GrowthAnalysis.FactorTitle(eff.Factor), 0));
            r.Children.Add(MakeCell($"{eff.Before:F1} → {eff.After:F1}", 1, false, TextAlignment.Right, PulseColors.CoolSlate));
            r.Children.Add(MakeCell(
                $"{(eff.Tokens >= 0 ? "+" : "")}{PulseDateHelpers.FormatCompactTokens(eff.Tokens, unit)}",
                2, true, TextAlignment.Right, eff.Tokens >= 0 ? PulseColors.WarmAmber : PulseColors.Emerald));
            sp.Children.Add(r);
        }

        if (g.CostBreakdown() is { } cb)
        {
            var mark = cb.LeavesOut ? " (≥)" : "";
            sp.Children.Add(Subtle(
                $"{PulseLocalization.L("费用变化")}{mark}: {(cb.Change >= 0 ? "+" : "")}{PulseDateHelpers.FormatCurrency(cb.Change, cur, state.ExchangeRates)} = " +
                $"{PulseLocalization.L("用量")} {(cb.Volume >= 0 ? "+" : "")}{PulseDateHelpers.FormatCurrency(cb.Volume, cur, state.ExchangeRates)} + " +
                $"{PulseLocalization.L("均价")} {(cb.Rate >= 0 ? "+" : "")}{PulseDateHelpers.FormatCurrency(cb.Rate, cur, state.ExchangeRates)}"));
        }

        if (g.Models.Count > 0)
        {
            sp.Children.Add(Subtle(PulseLocalization.L("变化最大的模型"), 11));
            foreach (var ms in g.Models.Take(3))
            {
                var row = new Grid { ColumnSpacing = 8 };
                row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                row.Children.Add(MakeCell(ms.Name, 0));
                row.Children.Add(MakeCell($"{(ms.Change >= 0 ? "+" : "")}{PulseDateHelpers.FormatCompactTokens(ms.Change, unit)}", 1, true, TextAlignment.Right,
                    ms.Change >= 0 ? PulseColors.WarmAmber : PulseColors.Emerald));
                sp.Children.Add(row);
            }
        }
        return Card(sp, state);
    }

    public static UIElement BuildFindingsCard(PulseAppState state, Action<string, ProviderId?> navigate, Action<string?> openSettings)
    {
        var sp = new StackPanel { Spacing = 8 };
        sp.Children.Add(Heading(PulseLocalization.L("值得留意与建议")));
        if (state.Advice.Count == 0)
        {
            sp.Children.Add(Subtle(PulseLocalization.L("当前范围没有需要特别留意的异常项。")));
            return Card(sp, state);
        }
        var dark = IsDark(state);
        foreach (var item in state.Advice)
        {
            var tint = item.Kind switch
            {
                UsageAdviceKind.ExpensiveModel or UsageAdviceKind.LongContext => PulseColors.WarmAmber,
                UsageAdviceKind.Unpriced => PulseColors.CoralRose,
                _ => PulseColors.Sapphire
            };
            var row = new Grid { ColumnSpacing = 10 };
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

            var textStack = new StackPanel { Spacing = 2 };
            textStack.Children.Add(new TextBlock { Text = item.Title, FontSize = 12.5, FontWeight = FontWeights.SemiBold });
            textStack.Children.Add(Subtle(item.Body, 11));
            row.Children.Add(textStack);

            if (!string.IsNullOrEmpty(item.TargetPage))
            {
                var btn = new Button { Content = PulseLocalization.L("查看"), FontSize = 11, Padding = new Thickness(10, 4, 10, 4), VerticalAlignment = VerticalAlignment.Center };
                btn.Click += (_, _) =>
                {
                    if (item.TargetPage == "settings") openSettings(item.TargetId);
                    else navigate(item.TargetPage, null);
                };
                Grid.SetColumn(btn, 1);
                row.Children.Add(btn);
            }
            sp.Children.Add(new Border
            {
                CornerRadius = new CornerRadius(8),
                Padding = new Thickness(10, 8, 10, 8),
                Background = PulseColors.Brush(Color.FromArgb(dark ? (byte)22 : (byte)16, tint.R, tint.G, tint.B)),
                BorderBrush = PulseColors.Brush(Color.FromArgb(70, tint.R, tint.G, tint.B)),
                BorderThickness = new Thickness(1),
                Child = row
            });
        }
        return Card(sp, state);
    }
}
