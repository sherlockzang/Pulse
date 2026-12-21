using Microsoft.UI;
using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Media.Imaging;
using Microsoft.UI.Xaml.Shapes;
using Pulse.Core.Domain;
using Windows.Foundation;
using Windows.UI;

namespace Pulse.Windows.App.Controls;

public static class PulseColors
{
    public static readonly Color Sapphire = Color.FromArgb(255, 0x4C, 0x8D, 0xF6);
    public static readonly Color OceanTeal = Color.FromArgb(255, 0x22, 0xB8, 0xA6);
    public static readonly Color IrisIndigo = Color.FromArgb(255, 0x7C, 0x6F, 0xF6);
    public static readonly Color WarmAmber = Color.FromArgb(255, 0xF5, 0x9E, 0x0B);
    public static readonly Color CoralRose = Color.FromArgb(255, 0xEC, 0x6B, 0x7E);
    public static readonly Color Emerald = Color.FromArgb(255, 0x22, 0xC5, 0x5E);
    public static readonly Color SoftViolet = Color.FromArgb(255, 0xA7, 0x8B, 0xFA);
    public static readonly Color CoolSlate = Color.FromArgb(255, 0x94, 0xA3, 0xB8);

    public static readonly Color[] ChartPalette = [Sapphire, OceanTeal, IrisIndigo, WarmAmber, CoralRose, Emerald, SoftViolet, CoolSlate];

    public static Color ForProvider(ProviderId p) => p switch
    {
        ProviderId.Codex => Sapphire,
        ProviderId.Antigravity => OceanTeal,
        ProviderId.DeepSeek => IrisIndigo,
        ProviderId.Claude => WarmAmber,
        ProviderId.Gemini => SoftViolet,
        ProviderId.OpenCode => Emerald,
        _ => CoolSlate
    };

    public static Color ForCompany(ModelCompany c) => c switch
    {
        ModelCompany.OpenAI => Sapphire,
        ModelCompany.Google => OceanTeal,
        ModelCompany.Anthropic => WarmAmber,
        ModelCompany.DeepSeek => IrisIndigo,
        ModelCompany.Xai => CoolSlate,
        ModelCompany.Meta => SoftViolet,
        ModelCompany.Zai => Emerald,
        _ => CoolSlate
    };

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
        1 => Color.FromArgb(72, 0x22, 0xC5, 0x5E),
        2 => Color.FromArgb(130, 0x22, 0xC5, 0x5E),
        3 => Color.FromArgb(190, 0x22, 0xC5, 0x5E),
        _ => Emerald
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

        var maxVal = Math.Max(bars.Max(b => b.Value), 1);
        RowDefinitions.Add(new RowDefinition { Height = new GridLength(1, GridUnitType.Star) });
        RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });

        var barGrid = new Grid { ColumnSpacing = bars.Count > 40 ? 1 : 3 };
        var labelGrid = new Grid { Margin = new Thickness(0, 4, 0, 0) };
        for (var i = 0; i < bars.Count; i++)
        {
            barGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            labelGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });

            var b = bars[i];
            var ratio = Math.Clamp(b.Value / maxVal, 0, 1);
            var colHost = new Grid { VerticalAlignment = VerticalAlignment.Stretch, Background = new SolidColorBrush(Colors.Transparent) };
            var rect = new Border
            {
                CornerRadius = new CornerRadius(3, 3, 1, 1),
                Background = PulseColors.Brush(b.Value > 0 ? b.Color : Color.FromArgb(20, 128, 128, 128)),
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
                rect.Height = b.Value > 0 ? Math.Max(3, h * ratio) : 2;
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
        if (size.Width < 10 || size.Height < 10 || values.Count < 2) return;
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
