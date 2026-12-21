using System.Text.Json;
using Microsoft.UI.Xaml;
using Pulse.Core.Aggregation;
using Pulse.Core.Domain;
using Pulse.Core.Pricing;
using Pulse.Core.Storage;
using Pulse.Windows.Services.System;
using Velopack;

namespace Pulse.Windows.App;

public static class Program
{
    [STAThread]
    public static int Main(string[] args)
    {
        // Velopack MUST run first to handle install / update / uninstall hooks silently.
        VelopackApp.Build().Run();

        if (args.Any(a => string.Equals(a, "--self-check", StringComparison.OrdinalIgnoreCase)))
        {
            var outArg = args.FirstOrDefault(a => a.StartsWith("--self-check-out=", StringComparison.OrdinalIgnoreCase));
            var outPath = outArg is not null ? outArg["--self-check-out=".Length..] : null;
            return RunSelfCheck(outPath);
        }

        using var singleInstance = new SingleInstanceManager();
        if (!singleInstance.IsPrimary)
        {
            var deepLink = args.FirstOrDefault(a => a.StartsWith("pulse://", StringComparison.OrdinalIgnoreCase));
            SingleInstanceManager.NotifyPrimary(deepLink ?? "activate");
            return 0;
        }

        UrlProtocolRegistrar.EnsureRegistered("pulse");
        WinRT.ComWrappersSupport.InitializeComWrappers();

        Application.Start(p =>
        {
            var ctx = new Microsoft.UI.Dispatching.DispatcherQueueSynchronizationContext(
                Microsoft.UI.Dispatching.DispatcherQueue.GetForCurrentThread());
            SynchronizationContext.SetSynchronizationContext(ctx);
            _ = new App(args, singleInstance);
        });
        return 0;
    }

    private static int RunSelfCheck(string? outPath)
    {
        var tempDir = Path.Combine(Path.GetTempPath(), $"pulse-selfcheck-{Guid.NewGuid():N}");
        Directory.CreateDirectory(tempDir);
        try
        {
            var baseDir = AppContext.BaseDirectory;
            string[] requiredAssets =
            [
                Path.Combine("Assets", "version.json"),
                Path.Combine("Assets", "Pulse.ico"),
                Path.Combine("Assets", "Contracts", "schema.sql"),
                Path.Combine("Assets", "Contracts", "pricing-overrides.json")
            ];
            var missing = requiredAssets.Where(r => !File.Exists(Path.Combine(baseDir, r))).ToList();
            if (missing.Count > 0)
                throw new FileNotFoundException("Missing bundled assets: " + string.Join(", ", missing));

            var dbPath = Path.Combine(tempDir, "selfcheck.sqlite");
            using var store = new PulseSqliteStore(dbPath);
            var now = DateTimeOffset.UtcNow;
            var ev = new UsageEvent(
                "sc-1", ProviderId.Codex, "acct-sc", "codex_tur", "sess-sc", null, @"C:\repo\pulse",
                "gpt-6.3-astra", now, PulseDateHelpers.ToLocalDay(now), 10, 1200, 300, 0, 250, 0, 1750);
            store.UpsertUsageEventsAsync([ev]).GetAwaiter().GetResult();

            var pricing = PricingEngine.LoadDefault();
            var engine = new AnalyticsEngine(pricing);
            var range = PulseDateHelpers.DateRange(TimeRangePreset.Today, now);
            var report = engine.BuildReportAsync(store, range.Start, range.End, range.IsHourly, [], []).GetAwaiter().GetResult();
            var widgets = engine.BuildWidgetMetricsAsync(store, now).GetAwaiter().GetResult();

            var compactRange = CustomRangeFormatter.FormatCompact(
                new DateTimeOffset(2026, 12, 11, 0, 0, 0, TimeSpan.Zero),
                new DateTimeOffset(2026, 12, 21, 0, 0, 0, TimeSpan.Zero),
                exclusiveEnd: true,
                new DateTimeOffset(2026, 12, 20, 12, 0, 0, TimeSpan.Zero));
            var tip = TrayTooltipFormatter.FormatMultiline(
                PulseDateHelpers.FormatCompactTokens(report.Cost.TotalTokens),
                [new TrayTooltipEntry("Codex", "个人", 74, now.AddHours(4), now.AddHours(2), true, false)],
                TrayDisplayDensity.Standard,
                showRemaining: true,
                showCodexAccountLabel: true,
                now);

            var payload = JsonSerializer.Serialize(new
            {
                status = "SELF_CHECK_OK",
                baseDir,
                eventCount = store.EventCountAsync().GetAwaiter().GetResult(),
                builtInPricingRules = pricing.BuiltInRules.Count,
                reportTokens = report.Cost.TotalTokens,
                widgetTodayTokens = widgets.TodayTokens,
                compactRange,
                tooltipLength = tip.Length
            }, new JsonSerializerOptions { WriteIndented = true });

            if (!string.IsNullOrWhiteSpace(outPath))
            {
                Directory.CreateDirectory(Path.GetDirectoryName(Path.GetFullPath(outPath))!);
                File.WriteAllText(outPath, payload);
            }
            try { Console.WriteLine(payload); } catch { }
            return 0;
        }
        catch (Exception ex)
        {
            var err = $"SELF_CHECK_FAILED: {ex}";
            if (!string.IsNullOrWhiteSpace(outPath))
            {
                try { File.WriteAllText(outPath, err); } catch { }
            }
            try { Console.Error.WriteLine(err); } catch { }
            return 1;
        }
        finally
        {
            try { if (Directory.Exists(tempDir)) Directory.Delete(tempDir, true); } catch { }
        }
    }
}
