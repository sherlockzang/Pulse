using System.Runtime.InteropServices.WindowsRuntime;
using Microsoft.UI;
using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Media.Imaging;
using Pulse.Core.Aggregation;
using Pulse.Core.Domain;
using Pulse.Core.Localization;
using Pulse.Windows.App.Controls;
using Pulse.Windows.App.State;
using Windows.Graphics.Imaging;
using Windows.Storage.Pickers;
using Windows.UI;
using WinRT.Interop;

namespace Pulse.Windows.App.Views.Dashboard;

public static class RecapPage
{
    public static UIElement Build(PulseAppState state, DashboardViewState view, Func<IntPtr> getWindowHandle)
    {
        var cur = state.Preferences.CurrencyEnum;
        var unit = state.Preferences.TokenUnitEnum;
        var dark = DashboardControls.IsDark(state);
        var root = new StackPanel { Spacing = 14, Padding = new Thickness(20, 8, 20, 24) };

        // Header controls: Week / Month / Year + < / > stepping
        var header = new Grid { ColumnSpacing = 10 };
        header.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        header.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

        var seg = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 4 };
        foreach (var p in RecapPeriodExtensions.All)
        {
            var btn = new Button
            {
                Content = p.Title(),
                FontSize = 12,
                Padding = new Thickness(12, 5, 12, 5),
                Background = view.RecapPeriod == p ? PulseColors.Brush(Color.FromArgb(46, 51, 140, 237)) : PulseColors.ControlFillBrush(dark)
            };
            btn.Click += async (_, _) =>
            {
                view.RecapPeriod = p;
                view.RecapOffset = 0;
                view.RecapLoadedKey = null;
                await LoadAsync(state, view, $"{p}:0:{state.DbEventCount}");
            };
            seg.Children.Add(btn);
        }
        header.Children.Add(seg);

        var step = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6 };
        var prevBtn = new Button { Content = new FontIcon { Glyph = "\uE76B", FontSize = 11 }, Padding = new Thickness(8, 5, 8, 5) };
        prevBtn.Click += async (_, _) =>
        {
            view.RecapOffset--;
            view.RecapLoadedKey = null;
            await LoadAsync(state, view, $"{view.RecapPeriod}:{view.RecapOffset}:{state.DbEventCount}");
        };
        var nextBtn = new Button { Content = new FontIcon { Glyph = "\uE76C", FontSize = 11 }, Padding = new Thickness(8, 5, 8, 5), IsEnabled = view.RecapOffset < 0 };
        nextBtn.Click += async (_, _) =>
        {
            if (view.RecapOffset >= 0) return;
            view.RecapOffset++;
            view.RecapLoadedKey = null;
            await LoadAsync(state, view, $"{view.RecapPeriod}:{view.RecapOffset}:{state.DbEventCount}");
        };
        step.Children.Add(prevBtn);
        step.Children.Add(nextBtn);
        Grid.SetColumn(step, 1);
        header.Children.Add(step);
        root.Children.Add(header);

        var desiredKey = $"{view.RecapPeriod}:{view.RecapOffset}:{state.DbEventCount}";
        if (view.RecapLoadedKey != desiredKey && !view.RecapLoading)
            _ = LoadAsync(state, view, desiredKey);

        if (view.RecapLoading)
        {
            root.Children.Add(new ProgressRing { IsActive = true, Width = 28, Height = 28, HorizontalAlignment = HorizontalAlignment.Center, Margin = new Thickness(0, 40, 0, 0) });
            return root;
        }

        var recap = view.CurrentRecap;
        if (recap is null)
        {
            root.Children.Add(DashboardControls.Card(DashboardControls.Subtle(PulseLocalization.L("暂无该时段的使用记录"), 13), state));
            return root;
        }

        // Coverage note
        var rangeText = $"{recap.CoveredStart:yyyy-MM-dd} — {recap.CoveredEnd.AddSeconds(-1):yyyy-MM-dd}";
        var covNote = recap.StartsLate
            ? $"{PulseLocalization.L("记录覆盖")}: {rangeText} ({recap.ActiveDays} active days)"
            : $"{recap.Period.Title()} · {rangeText}";
        root.Children.Add(DashboardControls.Subtle(covNote, 12));

        // Main KPIs + Bar chart
        var kpiRow = new Grid { ColumnSpacing = 12 };
        for (var i = 0; i < 4; i++) kpiRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        kpiRow.Children.Add(StatCard("Tokens", PulseDateHelpers.FormatCompactTokens(recap.Use.Tokens, unit),
            recap.Change.HasValue ? $"{PulseLocalization.L("较上一段")} {(recap.Change.Value >= 0 ? "+" : "")}{recap.Change.Value * 100:F0}%" : null, state, 0));
        kpiRow.Children.Add(StatCard("API", recap.Use.CostLabel(cur, state.ExchangeRates), null, state, 1));
        kpiRow.Children.Add(StatCard(PulseLocalization.L("活跃天数"), $"{recap.ActiveDays}", $"🔥 {recap.LongestStreak}", state, 2));
        kpiRow.Children.Add(StatCard(PulseLocalization.L("最忙时段（连续 3 小时）"),
            recap.BusiestHoursStart.HasValue ? $"{recap.BusiestHoursStart:D2}:00–{(recap.BusiestHoursStart + 3) % 24:D2}:00" : "—",
            recap.BusiestDay is { } bd ? $"{PulseLocalization.L("最忙的一天")} {bd.Date:MM-dd}" : null, state, 3));
        root.Children.Add(kpiRow);

        var bars = recap.Bars.Select(b =>
            (b.Start.ToUnixTimeSeconds().ToString(),
             recap.Period == RecapPeriod.Year ? PulseLocalization.Month(b.Start.Month) : b.Start.ToString("MM-dd"),
             (double)(b.Tokens ?? 0),
             b.Tokens.HasValue ? PulseColors.SeriesColor(0, dark) : Color.FromArgb(20, 128, 128, 128),
             b.Tokens.HasValue ? $"{b.Start:yyyy-MM-dd}: {PulseDateHelpers.FormatCompactTokens(b.Tokens.Value, unit)}" : "—")).ToList();
        root.Children.Add(DashboardControls.Card(new PulseBarChartControl(bars) { Height = 160 }, state));

        // Share Card Preview + Export PNG (live visual tree rendered via RenderTargetBitmap)
        var (cardPreview, sigPreviewBlock) = BuildShareCard(recap, view, cur, unit, state.ExchangeRates);
        var shareOptions = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 10 };
        var themeToggle = new ToggleSwitch { OffContent = PulseLocalization.L("浅色卡片"), OnContent = PulseLocalization.L("深色卡片"), IsOn = view.RecapCardDark };
        themeToggle.Toggled += (_, _) => { view.RecapCardDark = themeToggle.IsOn; state.NotifyChanged(); };
        var projToggle = new ToggleSwitch { OffContent = PulseLocalization.L("包含项目名称"), OnContent = PulseLocalization.L("包含项目名称"), IsOn = view.RecapIncludeProjects };
        projToggle.Toggled += (_, _) => { view.RecapIncludeProjects = projToggle.IsOn; state.NotifyChanged(); };
        var sigBox = new TextBox { PlaceholderText = PulseLocalization.L("自定义署名"), Text = view.RecapSignature, Width = 150 };
        sigBox.TextChanged += (_, _) =>
        {
            view.RecapSignature = sigBox.Text;
            var trimmed = sigBox.Text.Trim();
            sigPreviewBlock.Text = trimmed;
            sigPreviewBlock.Visibility = string.IsNullOrEmpty(trimmed) ? Visibility.Collapsed : Visibility.Visible;
        };
        var copySummaryBtn = new Button { Content = PulseLocalization.L("拷贝摘要") };
        copySummaryBtn.Click += (_, _) => DashboardControls.CopyText(BuildSummaryText(recap, view, cur, unit, state.ExchangeRates));
        var savePngBtn = new Button { Content = PulseLocalization.L("保存 PNG 图片") };
        savePngBtn.Click += async (_, _) => await SaveCardPngAsync(cardPreview, getWindowHandle(), recap);
        shareOptions.Children.Add(themeToggle);
        shareOptions.Children.Add(projToggle);
        shareOptions.Children.Add(sigBox);
        shareOptions.Children.Add(copySummaryBtn);
        shareOptions.Children.Add(savePngBtn);

        var shareSp = new StackPanel { Spacing = 12 };
        shareSp.Children.Add(DashboardControls.Heading(PulseLocalization.L("分享卡片")));
        shareSp.Children.Add(shareOptions);
        shareSp.Children.Add(cardPreview);
        root.Children.Add(DashboardControls.Card(shareSp, state));

        return root;
    }

    private static async Task LoadAsync(PulseAppState state, DashboardViewState view, string key)
    {
        if (view.RecapLoading) return;
        view.RecapLoading = true;
        state.NotifyChanged();
        try
        {
            view.CurrentRecap = await state.LoadRecapAsync(view.RecapPeriod, view.RecapOffset);
            view.RecapLoadedKey = key;
        }
        catch
        {
            view.CurrentRecap = null;
            view.RecapLoadedKey = key;
        }
        finally
        {
            view.RecapLoading = false;
            state.NotifyChanged();
        }
    }

    private static FrameworkElement StatCard(string label, string value, string? sub, PulseAppState state, int col)
    {
        var sp = new StackPanel { Spacing = 3 };
        sp.Children.Add(DashboardControls.Subtle(label, 11));
        sp.Children.Add(new TextBlock { Text = value, FontSize = 20, FontWeight = FontWeights.Bold });
        if (!string.IsNullOrEmpty(sub)) sp.Children.Add(DashboardControls.Subtle(sub, 10.5));
        var c = DashboardControls.Card(sp, state, 14);
        Grid.SetColumn(c, col);
        return c;
    }

    public static (Border Card, TextBlock SignatureBlock) BuildShareCard(
        UsageRecap recap,
        DashboardViewState view,
        CurrencyCode cur,
        TokenUnitStyle unit,
        IReadOnlyDictionary<CurrencyCode, double> exchangeRates)
    {
        var isDark = view.RecapCardDark;
        var bg = isDark ? Color.FromArgb(255, 18, 22, 32) : Color.FromArgb(255, 248, 250, 252);
        var fg = isDark ? Colors.White : Color.FromArgb(255, 15, 23, 42);
        var subFg = isDark ? Color.FromArgb(180, 226, 232, 240) : Color.FromArgb(170, 71, 85, 105);

        var sp = new StackPanel { Spacing = 10 };
        sp.Children.Add(new TextBlock { Text = $"Pulse · {recap.Period.Title()}", FontSize = 13, FontWeight = FontWeights.SemiBold, Foreground = PulseColors.Brush(subFg) });
        sp.Children.Add(new TextBlock { Text = PulseDateHelpers.FormatCompactTokens(recap.Use.Tokens, unit), FontSize = 36, FontWeight = FontWeights.Bold, Foreground = PulseColors.Brush(fg) });
        sp.Children.Add(new TextBlock { Text = $"API {recap.Use.CostLabel(cur, exchangeRates)} · {recap.ActiveDays} {PulseLocalization.L("活跃天")} · {recap.Calls:N0} {PulseLocalization.L("次调用")}", FontSize = 12, Foreground = PulseColors.Brush(subFg) });

        if (recap.Models.Count > 0)
        {
            sp.Children.Add(new TextBlock
            {
                Text = $"{PulseLocalization.L("最常用模型")}: " + string.Join(" · ", recap.Models.Take(3).Select(m => $"{m.Name} {m.Share * 100:F0}%")),
                FontSize = 12, Foreground = PulseColors.Brush(fg), TextWrapping = TextWrapping.Wrap
            });
        }
        if (view.RecapIncludeProjects && recap.Projects.Count > 0)
        {
            sp.Children.Add(new TextBlock
            {
                Text = $"{PulseLocalization.L("最常用项目")}: " + string.Join(" · ", recap.Projects.Take(3).Select(p => p.Name)),
                FontSize = 11.5, Foreground = PulseColors.Brush(subFg), TextWrapping = TextWrapping.Wrap
            });
        }
        var trimmedSig = view.RecapSignature?.Trim() ?? "";
        var sigBlock = new TextBlock
        {
            Text = trimmedSig,
            FontSize = 11,
            Foreground = PulseColors.Brush(subFg),
            HorizontalAlignment = HorizontalAlignment.Right,
            Visibility = string.IsNullOrEmpty(trimmedSig) ? Visibility.Collapsed : Visibility.Visible
        };
        sp.Children.Add(sigBlock);

        var border = new Border
        {
            Name = "RecapShareCard",
            Width = 520,
            HorizontalAlignment = HorizontalAlignment.Left,
            CornerRadius = new CornerRadius(14),
            Padding = new Thickness(24),
            Background = PulseColors.Brush(bg),
            BorderBrush = PulseColors.Brush(isDark ? Color.FromArgb(60, 255, 255, 255) : Color.FromArgb(30, 0, 0, 0)),
            BorderThickness = new Thickness(1),
            Child = sp
        };
        return (border, sigBlock);
    }

    public static async Task<(int Width, int Height)> RenderShareCardForTestAsync(Border cardPreview)
    {
        var rtb = new RenderTargetBitmap();
        await rtb.RenderAsync(cardPreview);
        return (rtb.PixelWidth, rtb.PixelHeight);
    }

    private static string BuildSummaryText(
        UsageRecap recap,
        DashboardViewState view,
        CurrencyCode cur,
        TokenUnitStyle unit,
        IReadOnlyDictionary<CurrencyCode, double> exchangeRates)
    {
        var lines = new List<string>
        {
            $"Pulse · {recap.Period.Title()} ({recap.CoveredStart:yyyy-MM-dd} — {recap.CoveredEnd.AddSeconds(-1):yyyy-MM-dd})",
            $"Tokens: {PulseDateHelpers.FormatCompactTokens(recap.Use.Tokens, unit)} · API {recap.Use.CostLabel(cur, exchangeRates)}",
            $"Active days: {recap.ActiveDays} · Longest streak: {recap.LongestStreak}"
        };
        if (recap.Models.Count > 0)
            lines.Add("Top models: " + string.Join(", ", recap.Models.Take(3).Select(m => $"{m.Name} ({m.Share * 100:F0}%)")));
        if (view.RecapIncludeProjects && recap.Projects.Count > 0)
            lines.Add("Top projects: " + string.Join(", ", recap.Projects.Take(3).Select(p => p.Name)));
        return string.Join("\n", lines);
    }

    private static async Task SaveCardPngAsync(Border cardPreview, IntPtr hwnd, UsageRecap recap)
    {
        try
        {
            var picker = new FileSavePicker { SuggestedFileName = $"Pulse-Recap-{recap.CoveredStart:yyyy-MM-dd}" };
            picker.FileTypeChoices.Add("PNG Image", [".png"]);
            InitializeWithWindow.Initialize(picker, hwnd);
            var file = await picker.PickSaveFileAsync();
            if (file is null) return;

            var rtb = new RenderTargetBitmap();
            await rtb.RenderAsync(cardPreview);
            if (rtb.PixelWidth <= 0 || rtb.PixelHeight <= 0) return;
            var pixels = await rtb.GetPixelsAsync();
            var dpi = (cardPreview.XamlRoot?.RasterizationScale ?? 1.0) * 96.0;
            using var stream = await file.OpenAsync(global::Windows.Storage.FileAccessMode.ReadWrite);
            var encoder = await BitmapEncoder.CreateAsync(BitmapEncoder.PngEncoderId, stream);
            encoder.SetPixelData(
                BitmapPixelFormat.Bgra8,
                BitmapAlphaMode.Premultiplied,
                (uint)rtb.PixelWidth,
                (uint)rtb.PixelHeight,
                dpi, dpi,
                pixels.ToArray());
            await encoder.FlushAsync();
        }
        catch { }
    }
}
