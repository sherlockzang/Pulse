using Microsoft.UI;
using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Media.Imaging;
using Microsoft.UI.Xaml.Shapes;
using Pulse.Core.Aggregation;
using Pulse.Core.Domain;
using Pulse.Core.Localization;
using Windows.Foundation;
using Windows.UI;

namespace Pulse.Windows.App.Controls;

public static class PulseColors
{
    public static readonly Color Sapphire = Color.FromArgb(255, 0x25, 0x7D, 0xE0);
    public static readonly Color OceanTeal = Color.FromArgb(255, 0x00, 0xB8, 0x94);
    public static readonly Color IrisIndigo = Color.FromArgb(255, 0x6A, 0x4C, 0xE2);
    public static readonly Color WarmAmber = Color.FromArgb(255, 0xF4, 0x72, 0x30);
    public static readonly Color CoralRose = Color.FromArgb(255, 0xEC, 0x46, 0x47);
    public static readonly Color Emerald = Color.FromArgb(255, 0x00, 0x8A, 0x17);
    public static readonly Color SoftViolet = Color.FromArgb(255, 0xEE, 0x7F, 0xAC);
    public static readonly Color CoolSlate = Color.FromArgb(255, 0x94, 0xA3, 0xB8);

    // Colorblind-checked 8-hue adaptive palette matching macOS v3.2.0 PulseTheme.swift
    private static readonly Color[] LightSeriesHues =
    [
        Color.FromArgb(255, 0x25, 0x7D, 0xE0), // blue
        Color.FromArgb(255, 0xF4, 0x72, 0x30), // orange
        Color.FromArgb(255, 0x00, 0xB8, 0x94), // aqua
        Color.FromArgb(255, 0xF2, 0xA6, 0x00), // yellow
        Color.FromArgb(255, 0xEE, 0x7F, 0xAC), // magenta
        Color.FromArgb(255, 0x00, 0x8A, 0x17), // green
        Color.FromArgb(255, 0x6A, 0x4C, 0xE2), // violet
        Color.FromArgb(255, 0xEC, 0x46, 0x47)  // red
    ];

    private static readonly Color[] DarkSeriesHues =
    [
        Color.FromArgb(255, 0x33, 0x8C, 0xED), // blue
        Color.FromArgb(255, 0xE7, 0x66, 0x24), // orange
        Color.FromArgb(255, 0x00, 0xA8, 0x88), // aqua
        Color.FromArgb(255, 0xD2, 0x8E, 0x05), // yellow
        Color.FromArgb(255, 0xE2, 0x4D, 0x8B), // magenta
        Color.FromArgb(255, 0x0A, 0xAC, 0x23), // green
        Color.FromArgb(255, 0x98, 0x87, 0xEF), // violet
        Color.FromArgb(255, 0xEB, 0x62, 0x63)  // red
    ];

    public const int SeriesCount = 8;
    public static readonly Color[] ChartPalette = LightSeriesHues;

    public static Color SeriesColor(int? slot, bool isDark = true)
    {
        if (!slot.HasValue) return CoolSlate;
        var hues = isDark ? DarkSeriesHues : LightSeriesHues;
        var idx = ((slot.Value % hues.Length) + hues.Length) % hues.Length;
        return hues[idx];
    }

    public static Color ForModel(string modelId, SeriesSlots slots, bool isDark = true) =>
        SeriesColor(slots.SlotFor(modelId), isDark);

    public static Color ForProvider(ProviderId p, bool isDark = true) => p switch
    {
        ProviderId.Codex => SeriesColor(0, isDark),
        ProviderId.Antigravity => SeriesColor(2, isDark),
        ProviderId.DeepSeek => SeriesColor(6, isDark),
        ProviderId.Claude => SeriesColor(1, isDark),
        ProviderId.Gemini => SeriesColor(4, isDark),
        ProviderId.OpenCode => SeriesColor(5, isDark),
        _ => CoolSlate
    };

    public static Color ForCompany(ModelCompany c, bool isDark = true) => c switch
    {
        ModelCompany.OpenAI => SeriesColor(0, isDark),
        ModelCompany.Google => SeriesColor(2, isDark),
        ModelCompany.Anthropic => SeriesColor(1, isDark),
        ModelCompany.DeepSeek => SeriesColor(6, isDark),
        ModelCompany.Xai => SeriesColor(7, isDark),
        ModelCompany.Meta => SeriesColor(4, isDark),
        ModelCompany.Zai => SeriesColor(5, isDark),
        _ => CoolSlate
    };

    public static SolidColorBrush SurfaceCardBrush(bool isDark) =>
        Brush(isDark ? Color.FromArgb(22, 255, 255, 255) : Color.FromArgb(210, 255, 255, 255));

    public static SolidColorBrush SurfaceStrokeBrush(bool isDark) =>
        Brush(isDark ? Color.FromArgb(38, 255, 255, 255) : Color.FromArgb(28, 0, 0, 0));

    public static SolidColorBrush ControlFillBrush(bool isDark) =>
        Brush(isDark ? Color.FromArgb(30, 255, 255, 255) : Color.FromArgb(18, 0, 0, 0));

    public static Color QuotaStatus(double usedPercent, bool isAtRisk = false, bool isStale = false)
    {
        if (isStale) return CoolSlate;
        if (usedPercent >= 90 || isAtRisk) return CoralRose;
        if (usedPercent >= 70) return WarmAmber;
        return Emerald;
    }

    public static Color HeatmapLevel(int level, bool isDark) => Math.Clamp(level, 0, 4) switch
    {
        0 => isDark ? Color.FromArgb(18, 255, 255, 255) : Color.FromArgb(15, 0, 0, 0),
        1 => Color.FromArgb(72, 0x0A, 0xAC, 0x23),
        2 => Color.FromArgb(130, 0x0A, 0xAC, 0x23),
        3 => Color.FromArgb(190, 0x0A, 0xAC, 0x23),
        _ => isDark ? Color.FromArgb(255, 0x0A, 0xAC, 0x23) : Color.FromArgb(255, 0x00, 0x8A, 0x17)
    };

    private static readonly Dictionary<uint, SolidColorBrush> BrushCache = new();

    public static SolidColorBrush Brush(Color c)
    {
        var key = ((uint)c.A << 24) | ((uint)c.R << 16) | ((uint)c.G << 8) | c.B;
        if (!BrushCache.TryGetValue(key, out var brush))
        {
            brush = new SolidColorBrush(c);
            BrushCache[key] = brush;
        }
        return brush;
    }
}

public static class ProviderIconFactory
{
    private static readonly Dictionary<string, SvgImageSource> SvgCache = new(StringComparer.OrdinalIgnoreCase);

    public static FrameworkElement Create(ProviderId provider, double size = 18, bool colored = true)
    {
        var slug = provider.IconSlug();
        var subDir = colored ? "ProviderIconsColor" : "ProviderIcons";
        var path = System.IO.Path.Combine(AppContext.BaseDirectory, "Assets", subDir, $"provider-{slug}.svg");
        if (!File.Exists(path))
            path = System.IO.Path.Combine(AppContext.BaseDirectory, "Assets", "ProviderIcons", $"provider-{slug}.svg");

        if (File.Exists(path))
        {
            try
            {
                var cacheKey = $"{path}|{(int)Math.Round(size * 2)}";
                if (!SvgCache.TryGetValue(cacheKey, out var src))
                {
                    src = new SvgImageSource(new Uri(path)) { RasterizePixelWidth = size * 2, RasterizePixelHeight = size * 2 };
                    SvgCache[cacheKey] = src;
                }
                return new Image
                {
                    Width = size,
                    Height = size,
                    Source = src,
                    Stretch = Stretch.Uniform
                };
            }
            catch { /* Fall through to typographic badge */ }
        }

        // Clean typographic fallback
        return new Border
        {
            Width = size,
            Height = size,
            CornerRadius = new CornerRadius(size / 4),
            Background = PulseColors.Brush(PulseColors.ForProvider(provider)),
            Child = new TextBlock
            {
                Text = provider.Abbreviation(),
                FontSize = Math.Max(8, size * 0.44),
                FontWeight = FontWeights.Bold,
                Foreground = new SolidColorBrush(Colors.White),
                HorizontalAlignment = HorizontalAlignment.Center,
                VerticalAlignment = VerticalAlignment.Center
            }
        };
    }
}

/// <summary>Uniform-height rounded quota progress track with optional vertical pace reference line.</summary>
public sealed class QuotaProgressTrack : Grid
{
    public QuotaProgressTrack(double displayFraction, double usedFractionForColor, double? expectedUsedFraction = null, double height = 8, bool showRemaining = true, bool isAtRisk = false, bool isStale = false)
    {
        Height = height;
        HorizontalAlignment = HorizontalAlignment.Stretch;
        var barColor = PulseColors.QuotaStatus(usedFractionForColor * 100, isAtRisk, isStale);

        var track = new Border
        {
            CornerRadius = new CornerRadius(height / 2),
            Background = new SolidColorBrush(Color.FromArgb(30, 128, 128, 128)),
            HorizontalAlignment = HorizontalAlignment.Stretch
        };
        var fill = new Border
        {
            CornerRadius = new CornerRadius(height / 2),
            Background = PulseColors.Brush(barColor),
            HorizontalAlignment = HorizontalAlignment.Left
        };
        var marker = new Border
        {
            Width = 1.5,
            Height = height + 4,
            CornerRadius = new CornerRadius(1),
            Background = new SolidColorBrush(Color.FromArgb(185, 160, 160, 160)),
            HorizontalAlignment = HorizontalAlignment.Left,
            Visibility = expectedUsedFraction.HasValue ? Visibility.Visible : Visibility.Collapsed
        };

        Children.Add(track);
        Children.Add(fill);
        Children.Add(marker);

        ActualThemeChanged += (_, _) =>
        {
            var dark = ActualTheme != ElementTheme.Light;
            marker.Background = new SolidColorBrush(dark ? Color.FromArgb(190, 255, 255, 255) : Color.FromArgb(190, 20, 20, 20));
        };

        SizeChanged += (_, e) =>
        {
            var w = e.NewSize.Width;
            if (!double.IsFinite(w) || w <= 0) return;
            var safeDisp = double.IsFinite(displayFraction) ? displayFraction : 0;
            var f = Math.Clamp(safeDisp, 0, 1);
            fill.Width = f > 0 ? Math.Max(height, w * f) : 0;
            if (expectedUsedFraction.HasValue && double.IsFinite(expectedUsedFraction.Value))
            {
                var exp = showRemaining ? (1.0 - Math.Clamp(expectedUsedFraction.Value, 0, 1)) : Math.Clamp(expectedUsedFraction.Value, 0, 1);
                marker.Margin = new Thickness(Math.Clamp(w * exp - 0.75, 0, Math.Max(0, w - 1.5)), -2, 0, -2);
            }
        };
    }
}

/// <summary>Native WinUI 3 vector bar chart (zero WebView/Chromium) supporting hover tooltips and click drilldown.</summary>
public sealed class PulseBarChartControl : Grid
{
    public PulseBarChartControl(IReadOnlyList<(string Id, string Label, double Value, Color Color, string Tooltip)> bars, Action<string>? onClick = null)
    {
        if (bars.Count == 0)
        {
            Children.Add(new TextBlock
            {
                Text = "暂无数据",
                FontSize = 12,
                Opacity = 0.55,
                HorizontalAlignment = HorizontalAlignment.Center,
                VerticalAlignment = VerticalAlignment.Center
            });
            return;
        }

        var maxVal = Math.Max(bars.Max(b => double.IsFinite(b.Value) && b.Value > 0 ? b.Value : 0), 1);
        RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
        RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });

        var barGrid = new Grid { ColumnSpacing = bars.Count > 40 ? 1 : 3 };
        var labelGrid = new Grid { Margin = new Thickness(0, 4, 0, 0) };
        for (var i = 0; i < bars.Count; i++)
        {
            barGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            labelGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });

            var b = bars[i];
            var safeVal = double.IsFinite(b.Value) && b.Value > 0 ? b.Value : 0;
            var ratio = Math.Clamp(safeVal / maxVal, 0, 1);
            var colHost = new Grid { VerticalAlignment = VerticalAlignment.Stretch, Background = new SolidColorBrush(Colors.Transparent) };
            var rect = new Border
            {
                CornerRadius = new CornerRadius(3, 3, 1, 1),
                Background = PulseColors.Brush(safeVal > 0 ? b.Color : Color.FromArgb(20, 128, 128, 128)),
                VerticalAlignment = VerticalAlignment.Bottom,
                HorizontalAlignment = HorizontalAlignment.Stretch
            };
            ToolTipService.SetToolTip(colHost, b.Tooltip);
            colHost.PointerEntered += (_, _) => rect.Opacity = 0.78;
            colHost.PointerExited += (_, _) => rect.Opacity = 1.0;
            if (onClick is not null)
            {
                var id = b.Id;
                colHost.Tapped += (_, _) => onClick(id);
            }
            colHost.SizeChanged += (_, e) =>
            {
                var h = e.NewSize.Height;
                if (!double.IsFinite(h) || h <= 0) return;
                rect.Height = safeVal > 0 ? Math.Max(3, h * ratio) : 2;
            };
            colHost.Children.Add(rect);
            Grid.SetColumn(colHost, i);
            barGrid.Children.Add(colHost);

            var showLabel = bars.Count <= 12 || i == 0 || i == bars.Count - 1 || (bars.Count > 12 && i % Math.Max(1, bars.Count / 6) == 0);
            if (showLabel)
            {
                var lbl = new TextBlock
                {
                    Text = b.Label,
                    FontSize = 10,
                    Opacity = 0.6,
                    HorizontalAlignment = HorizontalAlignment.Center
                };
                Grid.SetColumn(lbl, i);
                labelGrid.Children.Add(lbl);
            }
        }

        Grid.SetRow(barGrid, 0);
        Grid.SetRow(labelGrid, 1);
        Children.Add(barGrid);
        Children.Add(labelGrid);
    }
}

/// <summary>Native Monday-start calendar heatmap grid supporting hover tooltips and click selection.</summary>
public sealed class PulseHeatmapGridControl : Grid
{
    public PulseHeatmapGridControl(IReadOnlyList<int[]> weeks, IReadOnlyList<string>? dayLabels = null, bool isDark = true, Action<int, int>? onCellClick = null, double cellSpacing = 2.5)
    {
        var cols = Math.Max(weeks.Count, 1);
        for (var c = 0; c < cols; c++)
            ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        for (var r = 0; r < 7; r++)
            RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });

        ColumnSpacing = cellSpacing;
        RowSpacing = cellSpacing;

        for (var c = 0; c < weeks.Count; c++)
        {
            var col = weeks[c];
            for (var r = 0; r < Math.Min(7, col.Length); r++)
            {
                var lvl = col[r];
                var cell = new Border
                {
                    CornerRadius = new CornerRadius(2.5),
                    Background = PulseColors.Brush(PulseColors.HeatmapLevel(lvl, isDark)),
                    MinWidth = 4,
                    MinHeight = 4
                };
                if (dayLabels is not null)
                {
                    var idx = c * 7 + r;
                    if (idx < dayLabels.Count) ToolTipService.SetToolTip(cell, dayLabels[idx]);
                }
                if (onCellClick is not null)
                {
                    var cc = c; var rr = r;
                    cell.PointerEntered += (_, _) => cell.Opacity = 0.78;
                    cell.PointerExited += (_, _) => cell.Opacity = 1.0;
                    cell.Tapped += (_, _) => onCellClick(cc, rr);
                }
                Grid.SetColumn(cell, c);
                Grid.SetRow(cell, r);
                Children.Add(cell);
            }
        }
    }
}

/// <summary>Native stacked column chart supporting deterministic model colors, hover breakdown tooltips, and click drilldown.</summary>
public sealed class PulseStackedBarChartControl : Grid
{
    public PulseStackedBarChartControl(
        IReadOnlyList<(string Id, string Label, double Total, IReadOnlyList<(string Series, double Value, Color Color)> Segments, string Tooltip, bool IsSelected)> columns,
        Action<string>? onClick = null)
    {
        if (columns.Count == 0)
        {
            Children.Add(new TextBlock
            {
                Text = PulseLocalization.L("暂无数据"),
                FontSize = 12,
                Opacity = 0.55,
                HorizontalAlignment = HorizontalAlignment.Center,
                VerticalAlignment = VerticalAlignment.Center
            });
            return;
        }

        var maxVal = Math.Max(columns.Max(c => double.IsFinite(c.Total) && c.Total > 0 ? c.Total : 0), 1);
        RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
        RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });

        var colGrid = new Grid { ColumnSpacing = columns.Count > 50 ? 1 : 2 };
        var labelGrid = new Grid { Margin = new Thickness(0, 4, 0, 0) };
        var labelStep = Math.Max(1, columns.Count / 7);

        for (var i = 0; i < columns.Count; i++)
        {
            colGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            labelGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });

            var col = columns[i];
            var safeTotal = double.IsFinite(col.Total) && col.Total > 0 ? col.Total : 0;
            var totalRatio = Math.Clamp(safeTotal / maxVal, 0, 1);
            var host = new Grid
            {
                VerticalAlignment = VerticalAlignment.Stretch,
                Background = new SolidColorBrush(col.IsSelected ? Color.FromArgb(26, 51, 140, 237) : Colors.Transparent),
                CornerRadius = new CornerRadius(3)
            };
            var stack = new StackPanel { VerticalAlignment = VerticalAlignment.Bottom, Spacing = 0 };
            var segBorders = new List<(Border B, double Share)>();
            foreach (var seg in col.Segments.Where(s => double.IsFinite(s.Value) && s.Value > 0).Reverse())
            {
                var share = safeTotal > 0 ? Math.Clamp(seg.Value / safeTotal, 0, 1) : 0;
                var b = new Border { Background = PulseColors.Brush(seg.Color), CornerRadius = new CornerRadius(0) };
                segBorders.Add((b, share));
                stack.Children.Add(b);
            }
            if (segBorders.Count == 1)
                segBorders[0].B.CornerRadius = new CornerRadius(3, 3, 1, 1);
            else if (segBorders.Count > 1)
            {
                segBorders[0].B.CornerRadius = new CornerRadius(3, 3, 0, 0);
                segBorders[^1].B.CornerRadius = new CornerRadius(0, 0, 1, 1);
            }

            host.SizeChanged += (_, e) =>
            {
                var h = e.NewSize.Height;
                if (!double.IsFinite(h) || h <= 0) return;
                var colHeight = safeTotal > 0 ? Math.Max(3, h * totalRatio) : 0;
                foreach (var (b, share) in segBorders)
                    b.Height = Math.Max(1, colHeight * share);
            };
            ToolTipService.SetToolTip(host, col.Tooltip);
            host.PointerEntered += (_, _) => stack.Opacity = 0.78;
            host.PointerExited += (_, _) => stack.Opacity = 1.0;
            if (onClick is not null)
            {
                var id = col.Id;
                host.Tapped += (_, _) => onClick(id);
            }
            host.Children.Add(stack);
            Grid.SetColumn(host, i);
            colGrid.Children.Add(host);

            if (columns.Count <= 12 || i == 0 || i == columns.Count - 1 || i % labelStep == 0)
            {
                var lbl = new TextBlock { Text = col.Label, FontSize = 10, Opacity = 0.6, HorizontalAlignment = HorizontalAlignment.Center };
                Grid.SetColumn(lbl, i);
                labelGrid.Children.Add(lbl);
            }
        }

        Grid.SetRow(colGrid, 0);
        Grid.SetRow(labelGrid, 1);
        Children.Add(colGrid);
        Children.Add(labelGrid);
    }
}

/// <summary>Pure vector sparkline for Quick Panel / Floating Summary Widget (zero WebView).</summary>
public sealed class PulseSparklineControl : Canvas
{
    public PulseSparklineControl(IReadOnlyList<double> values, Color color)
    {
        SizeChanged += (_, e) => Redraw(e.NewSize, values, color);
    }

    private void Redraw(Size size, IReadOnlyList<double> values, Color color)
    {
        Children.Clear();
        if (!double.IsFinite(size.Width) || !double.IsFinite(size.Height) || size.Width < 10 || size.Height < 10 || values.Count < 2) return;
        var max = Math.Max(values.Max(), 1);
        var min = Math.Min(values.Min(), max);
        var span = Math.Max(max - min, max * 0.15);
        var stepX = size.Width / (values.Count - 1);

        var line = new Polyline
        {
            Stroke = PulseColors.Brush(color),
            StrokeThickness = 1.8,
            StrokeLineJoin = PenLineJoin.Round
        };
        var area = new Polygon
        {
            Fill = new LinearGradientBrush
            {
                StartPoint = new Point(0, 0),
                EndPoint = new Point(0, 1),
                GradientStops =
                {
                    new GradientStop { Color = Color.FromArgb(80, color.R, color.G, color.B), Offset = 0 },
                    new GradientStop { Color = Color.FromArgb(5, color.R, color.G, color.B), Offset = 1 }
                }
            }
        };
        area.Points.Add(new Point(0, size.Height));
        for (var i = 0; i < values.Count; i++)
        {
            var safeVal = double.IsFinite(values[i]) ? values[i] : min;
            var x = i * stepX;
            var y = 2 + (size.Height - 4) * (1.0 - Math.Clamp((safeVal - min) / span, 0, 1));
            line.Points.Add(new Point(x, y));
            area.Points.Add(new Point(x, y));
        }
        area.Points.Add(new Point(size.Width, size.Height));
        Children.Add(area);
        Children.Add(line);
    }
}
