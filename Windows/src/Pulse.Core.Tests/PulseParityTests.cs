using System.Diagnostics;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using Microsoft.Data.Sqlite;
using Pulse.Core.Aggregation;
using Pulse.Core.Alerts;
using Pulse.Core.Domain;
using Pulse.Core.Parsing;
using Pulse.Core.Pricing;
using Pulse.Core.Quota;
using Pulse.Core.Storage;
using Pulse.Core.Widgets;
using Pulse.Windows.Services.Paths;
using Pulse.Windows.Services.Updates;
using Xunit;
using Xunit.Abstractions;

namespace Pulse.Core.Tests;

public sealed class PulseParityTests(ITestOutputHelper output)
{
    private static string TempDbPath()
    {
        var dir = Path.Combine(Path.GetTempPath(), $"pulse-win-tests-{Guid.NewGuid():N}");
        Directory.CreateDirectory(dir);
        return Path.Combine(dir, "pulse.sqlite");
    }

    [Fact]
    public void PricingEngine_MatchesMacOsFormulas_LongContext_OffPeak_FastTier()
    {
        var engine = PricingEngine.LoadDefault();
        Assert.True(engine.BuiltInRules.Count >= 25);

        // Codex gpt-6.3-astra long context (>272k) + fast tier (2x)
        var evCodex = new UsageEvent(
            "t1", ProviderId.Codex, "h", "codex_tur", "s1", null, "/proj",
            "gpt-6.3-astra-high", new DateTimeOffset(2026, 12, 19, 2, 0, 0, TimeSpan.Zero),
            "2026-12-19", 10, 300_000, 200_000, 0, 10_000, 2_000, 310_000,
            ReasoningIncludedInOutput: true, ServiceTier: "fast");
        var res = engine.EstimateCost(evCodex);
        Assert.True(res.IsPriced);
        Assert.True(res.UsedLongContextTier);
        // inMult = 2.0 (longCtx) * 2.0 (fast) = 4.0; outMult = 1.5 * 2.0 = 3.0
        // fresh=100k*8*4=3.2, cache=200k*0.4*4=0.32, out=10k*40*3=1.2 => total = $4.72
        Assert.Equal(4.72, res.EstimatedUsd, precision: 4);
        Assert.True(res.CacheSavingsUsd > 0);

        // DeepSeek weekend all-day off-peak (Beijing Sunday 2026-12-20 02:00 UTC is in 01-04 UTC peak weekday,
        // but post-2026-08-22T16:00:00Z Beijing Sat/Sun is off-peak ALL day!)
        Assert.True(PricingEngine.IsDeepSeekOffPeak(new DateTimeOffset(2026, 12, 20, 2, 0, 0, TimeSpan.Zero)));
        // Monday 02:00 UTC IS peak
        Assert.False(PricingEngine.IsDeepSeekOffPeak(new DateTimeOffset(2026, 12, 21, 2, 0, 0, TimeSpan.Zero)));

        // Unknown model MUST remain unpriced (never guess)
        var unp = new UsageEvent(
            "t2", ProviderId.Codex, "h", "codex_tur", "s1", null, null,
            "codex-auto-review", DateTimeOffset.UtcNow, "2026-12-19", 10, 1000, 0, 0, 100, 0, 1100);
        Assert.False(engine.EstimateCost(unp).IsPriced);
    }

    [Fact]
    public void AntigravityPools_OrderGeminiBeforeClaudeGpt_NeverAverages()
    {
        var json = Encoding.UTF8.GetBytes("""
            {
              "buckets": [
                { "bucketId": "3p-weekly", "remainingFraction": 0.40, "resetTime": "2026-12-25T00:00:00Z" },
                { "bucketId": "3p-5h", "remainingFraction": 0.60, "resetTime": "2026-12-20T05:00:00Z" },
                { "bucketId": "gemini-weekly", "remainingFraction": 0.85, "resetTime": "2026-12-26T00:00:00Z" },
                { "bucketId": "gemini-5h", "remainingFraction": 0.92, "resetTime": "2026-12-20T04:00:00Z" }
              ]
            }
            """);
        var wins = AntigravityQuotaMapper.FromCloudCodeSummaries(json, "Google AI Pro", "acct", DateTimeOffset.UtcNow);
        Assert.Equal(4, wins.Count);
        Assert.Equal(("gemini", "session"), (wins[0].PoolId, wins[0].WindowId));
        Assert.Equal(("gemini", "weekly"), (wins[1].PoolId, wins[1].WindowId));
        Assert.Equal(("3p", "session"), (wins[2].PoolId, wins[2].WindowId));
        Assert.Equal(("3p", "weekly"), (wins[3].PoolId, wins[3].WindowId));
        Assert.Equal("Claude / GPT", wins[2].PoolName);
        Assert.Equal(60.0, wins[2].RemainingPercent!.Value, precision: 2);
        Assert.False(ProviderId.DeepSeek.ShowsQuota());
    }

    [Fact]
    public void CodexResetCards_ValidatesReadOnly_AndFiltersExpired()
    {
        var now = new DateTimeOffset(2026, 12, 20, 0, 0, 0, TimeSpan.Zero);
        var json = Encoding.UTF8.GetBytes("""
            {
              "plan_type": "pro",
              "rate_limit": {
                "primary_window": { "used_percent": 20, "limit_window_seconds": 18000, "reset_at": 1797740000 },
                "secondary_window": { "used_percent": 35, "limit_window_seconds": 604800, "reset_at": 1798300000 }
              },
              "rate_limit_reset_credits": {
                "available_count": 2,
                "credits": [
                  { "id": "SECRET_GRANT_ID_1", "status": "available", "expires_at": "2026-12-19T23:00:00Z" },
                  { "id": "SECRET_GRANT_ID_2", "status": "available", "expires_at": "2026-12-20T12:00:00Z" }
                ]
              }
            }
            """);
        var (wins, embedded) = CodexQuotaMapper.FromWhamUsage(json, null, "acct", now);
        Assert.Equal(2, wins.Count);
        Assert.Equal("Pro 200", wins[0].PlanName);
        Assert.NotNull(embedded);
        Assert.Equal(2, embedded!.Count);

        // One card already expired before `now`, only 1 active card remains
        var active = wins[0].ActiveResets(now);
        Assert.Equal(1, active.RemainingCount);
        Assert.Single(active.ActiveExpirations);
        Assert.Equal(new DateTimeOffset(2026, 12, 20, 12, 0, 0, TimeSpan.Zero), active.NextExpiration);
        // Secondary window must NOT duplicate account-level reset card count
        Assert.Null(wins[1].ResetsAvailableCount);
    }

    [Fact]
    public void CodexJsonlParser_IsolatesSubagentAndPreservesPreTur()
    {
        var dir = Path.Combine(Path.GetTempPath(), $"pulse-codex-test-{Guid.NewGuid():N}");
        Directory.CreateDirectory(dir);
        try
        {
            var file = Path.Combine(dir, "rollout-2026-12-19T10-00-00-11111111-1111-1111-1111-111111111111.jsonl");
            var lines = new[]
            {
                """{"timestamp":"2026-12-19T02:00:00Z","type":"session_meta","payload":{"id":"sub-id-1","session_id":"parent-id","parent_thread_id":"parent-id","cwd":"/proj/a"}}""",
                """{"timestamp":"2026-12-19T02:00:01Z","type":"turn_context","payload":{"model":"gpt-6.3-astra"}}""",
                """{"timestamp":"2026-12-19T02:00:02Z","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":100,"cached_input_tokens":50,"output_tokens":20,"total_tokens":120},"last_token_usage":{"input_tokens":100,"cached_input_tokens":50,"output_tokens":20,"total_tokens":120}}}}""",
                """{"timestamp":"2026-12-19T02:00:03Z","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":100,"cached_input_tokens":50,"output_tokens":20,"total_tokens":120},"last_token_usage":{"input_tokens":100,"cached_input_tokens":50,"output_tokens":20,"total_tokens":120}}}}""",
                """{"timestamp":"2026-12-19T02:00:04Z","type":"token_usage_record","payload":{"response_id":"resp-1","model":"gpt-6.3-astra","usage":{"input_tokens":500,"cached_input_tokens":200,"output_tokens":100,"total_tokens":600}}}"""
            };
            File.WriteAllText(file, string.Join("\n", lines) + "\n");

            var parsed = CodexJsonlParser.ParseFile(file, null);
            Assert.NotNull(parsed);
            Assert.Equal("sub-id-1", parsed!.SessionId); // Subagent isolated from parent!
            Assert.Equal(2, parsed.Events.Count); // 1 pre-TUR (heartbeat skipped) + 1 TUR preserved!
            Assert.Equal(720, parsed.Events.Sum(e => e.TotalTokens));
        }
        finally { Directory.Delete(dir, true); }
    }

    [Fact]
    public async Task SqliteStore_WidgetMetrics_And_AlertGuards()
    {
        var dbPath = TempDbPath();
        using var store = new PulseSqliteStore(dbPath);
        Assert.Equal(6, await store.GetSchemaVersionAsync());

        var now = new DateTimeOffset(2026, 12, 20, 12, 0, 0, TimeSpan.Zero);
        var today = PulseDateHelpers.ToLocalDay(now);
        var yest = PulseDateHelpers.ToLocalDay(now.AddDays(-1));
        await store.UpsertUsageEventsAsync(
        [
            new UsageEvent("e1", ProviderId.Codex, "h", "codex_tur", "s1", null, @"C:\proj\pulse", "gpt-6.3-astra", now.AddHours(-1), today, 11, 1000, 600, 0, 200, 50, 1200),
            new UsageEvent("e2", ProviderId.DeepSeek, "h", "dsh_session", "s2", null, @"C:\proj\pulse", "deepseek-flash", now.AddDays(-1), yest, 11, 500, 100, 0, 100, 50, 650, ReasoningIncludedInOutput: false)
        ]);

        var engine = new AnalyticsEngine(PricingEngine.LoadDefault());
        var metrics = await engine.BuildWidgetMetricsAsync(store, now);
        Assert.Equal(1200, metrics.TodayTokens);
        Assert.Equal(650, metrics.YesterdayTokens);
        Assert.Equal(14, metrics.DailyTrend.Count);
        Assert.Equal(28, metrics.HeatmapWeeks.Count);
        Assert.Equal(2, metrics.StreakDays);

        // Adaptive card generation covers all 6 widgets
        var snap = new PulseWidgetSnapshot(
            2, now, "$", 1.0, "english", true, 1200, 650, 84.6, 0.5, 0.2, false,
            1850, 0.8, 1850, 0.8, 1850,
            metrics.DailyTrend.Select(d => new PulseWidgetDailyPoint(d.Day, d.Tokens)).ToList(),
            [], [], "近 7 天", [], [],
            new PulseWidgetHeatmap(metrics.HeatmapWeeks, 2, 2));
        foreach (PulseWidgetKind k in Enum.GetValues<PulseWidgetKind>())
        {
            var cardJson = AdaptiveCardTemplateBuilder.BuildCardJson(k, snap, "medium", now);
            using var doc = JsonDocument.Parse(cardJson);
            Assert.Equal("AdaptiveCard", doc.RootElement.GetProperty("type").GetString());
        }

        // Alerts stay silent when stale or default off
        var alertEngine = new QuotaAlertEngine();
        var lowWin = new QuotaWindowSnapshot(ProviderId.Codex, "a", "codex", "Codex", "session", "5 小时", 300, 3, 97, now.AddHours(2), null, null, null, null, null, "test", now);
        Assert.Empty(await alertEngine.EvaluateAsync([lowWin], AlertsConfig.DefaultOff, true, false, store, now));
        var cfg = new AlertsConfig(true, true, true, true, false);
        Assert.Empty(await alertEngine.EvaluateAsync([lowWin], cfg, true, isStale: true, store, now));
        var fired = await alertEngine.EvaluateAsync([lowWin], cfg, true, isStale: false, store, now);
        Assert.Single(fired);
        Assert.Equal("low5", fired[0].Kind);
        // Deduplicated on replay
        Assert.Empty(await alertEngine.EvaluateAsync([lowWin], cfg, true, isStale: false, store, now));
    }

    [Fact]
    public void UpdateManifestVerifier_AcceptsValidAndRejectsTamperedAndWrongKey()
    {
        using var ecdsa = ECDsa.Create(ECCurve.NamedCurves.nistP256);
        using var wrongKey = ECDsa.Create(ECCurve.NamedCurves.nistP256);
        var privPem = ecdsa.ExportECPrivateKeyPem();
        var pubPem = ecdsa.ExportSubjectPublicKeyInfoPem();
        var wrongPubPem = wrongKey.ExportSubjectPublicKeyInfoPem();

        var manifestBytes = Encoding.UTF8.GetBytes("""
            {"schemaVersion":1,"version":"2.7.0","buildNumber":19,"channel":"stable","publishedAt":"2026-12-20T00:00:00Z","releaseNotes":"ok","assets":[]}
            """);
        var sig = UpdateManifestVerifier.SignManifestBytes(manifestBytes, privPem);

        Assert.True(UpdateManifestVerifier.VerifyManifestSignature(manifestBytes, sig, pubPem).IsValid);
        Assert.False(UpdateManifestVerifier.VerifyManifestSignature(manifestBytes, sig, "").IsValid);
        Assert.False(UpdateManifestVerifier.VerifyManifestSignature(manifestBytes, sig, wrongPubPem).IsValid);

        var tampered = Encoding.UTF8.GetBytes("""
            {"schemaVersion":1,"version":"2.7.9","buildNumber":99,"channel":"stable","publishedAt":"2026-12-20T00:00:00Z","releaseNotes":"evil","assets":[]}
            """);
        Assert.False(UpdateManifestVerifier.VerifyManifestSignature(tampered, sig, pubPem).IsValid);

        var tmpFile = Path.GetTempFileName();
        try
        {
            File.WriteAllText(tmpFile, "authentic-payload");
            var goodSha = Convert.ToHexString(SHA256.HashData(File.ReadAllBytes(tmpFile)));
            Assert.True(UpdateManifestVerifier.VerifyFileSha256(tmpFile, goodSha));
            Assert.False(UpdateManifestVerifier.VerifyFileSha256(tmpFile, new string('0', 64)));
        }
        finally { File.Delete(tmpFile); }
    }

    [Fact]
    public void WslPathHelpers_FiltersStoppedAndDocker_AndMapsMntDrives()
    {
        var raw = Encoding.Unicode.GetBytes(
            "  NAME                   STATE           VERSION\r\n" +
            "* Ubuntu                 Running         2\r\n" +
            "  Debian                 Stopped         1\r\n" +
            "  docker-desktop         Running         2\r\n" +
            "  docker-desktop-data    Running         2\r\n");
        var distros = WslPathHelpers.ParseWslListVerbose(raw);
        Assert.Single(distros);
        Assert.Equal("Ubuntu", distros[0].Name);
        Assert.True(distros[0].IsDefault);

        var unc = WslPathHelpers.MapWslCwdToUnc("/home/dev/Pulse", @"\\wsl.localhost\Ubuntu\home\dev\.codex\sessions\r.jsonl");
        Assert.Equal(@"\\wsl.localhost\Ubuntu\home\dev\Pulse", unc);
        Assert.Equal(@"C:\Users\dev\Pulse", WslPathHelpers.MapWslCwdToUnc("/mnt/c/Users/dev/Pulse", @"\\wsl.localhost\Ubuntu\home\dev\.codex\sessions\r.jsonl"));
        Assert.Equal(@"C:\dev\Pulse", WslPathHelpers.MapWslCwdToUnc(@"C:\dev\Pulse", @"\\wsl.localhost\Ubuntu\home\dev\.codex\sessions\r.jsonl"));
    }

    [Fact]
    public void AntigravityOfficialCliAndStatusline_ParseRealSchemas()
    {
        var now = new DateTimeOffset(2026, 12, 20, 0, 0, 0, TimeSpan.Zero);
        var agyJson = Encoding.UTF8.GetBytes("""
            {
              "command": {
                "data": {
                  "groups": [
                    {
                      "id": "g1",
                      "buckets": [
                        { "id": "gemini-5h", "remaining_fraction": 0.72, "reset_in_seconds": 3600 },
                        { "id": "3p-weekly", "remaining_fraction": 0.45, "reset_time": "2026-12-25T00:00:00Z" }
                      ]
                    }
                  ]
                }
              }
            }
            """);
        var cliWins = AntigravityQuotaMapper.FromOfficialCliJson(agyJson, now);
        Assert.Equal(2, cliWins.Count);
        Assert.Equal("gemini", cliWins[0].PoolId);
        Assert.Equal(72.0, cliWins[0].RemainingPercent!.Value, precision: 2);
        Assert.Equal("3p", cliWins[1].PoolId);
        Assert.Equal(45.0, cliWins[1].RemainingPercent!.Value, precision: 2);

        var statusJson = Encoding.UTF8.GetBytes("""
            {
              "product": "antigravity",
              "quota": {
                "gemini-5h": { "remaining_fraction": 0.88, "reset_in_seconds": 1800 },
                "3p-5h": { "remaining_fraction": 0.64, "reset_in_seconds": 2400 }
              }
            }
            """);
        var stWins = AntigravityQuotaMapper.FromStatuslineJson(statusJson, now);
        Assert.Equal(2, stWins.Count);
        Assert.Equal(88.0, stWins[0].RemainingPercent!.Value, precision: 2);
        Assert.Equal(64.0, stWins[1].RemainingPercent!.Value, precision: 2);
    }

    [Fact]
    public async Task DeepSeekHarnessParser_PostScanEndSeedDedup_AndRealSchema()
    {
        var dir = Path.Combine(Path.GetTempPath(), $"pulse-dsh-test-{Guid.NewGuid():N}");
        Directory.CreateDirectory(dir);
        var dbPath = TempDbPath();
        try
        {
            var file = Path.Combine(dir, "session.jsonl");
            var lines = new[]
            {
                """{"type":"session/start","time":1797700000000,"data":{"cwd":"C:\\proj\\pulse"}}""",
                """{"type":"message/assistant","time":1797700001000,"data":{"message":{"id":"seed-msg-1","source":{"model":"deepseek-chat"}},"usage":{"input_tokens":500,"output_tokens":100,"cache_read_tokens":200,"reasoning_tokens":50}}}""",
                """{"type":"session/end-seed","time":1797700002000,"data":{"inherited":true}}""",
                """{"type":"step/start","time":1797700003000,"data":{}}""",
                """{"type":"message/assistant","time":1797700008000,"data":{"message":{"id":"live-msg-1","source":{"model":"deepseek-flash"}},"stream":[{"time":1797700004000}],"usage":{"input_tokens":1000,"output_tokens":300,"cache_read_tokens":400,"reasoning_tokens":100}}}"""
            };
            File.WriteAllText(file, string.Join("\n", lines) + "\n");

            using var store = new PulseSqliteStore(dbPath);
            var parsed = await DeepSeekHarnessParser.ParseSessionFileAsync(file, "sess-fork", null, store);
            Assert.NotNull(parsed);
            // Layer 1 post-scan guard MUST exclude seed-msg-1 even though session/end-seed appeared AFTER it!
            Assert.Single(parsed!.Value.Events);
            var ev = parsed.Value.Events[0];
            Assert.Equal("dsh:live-msg-1", ev.EventId);
            Assert.Equal("deepseek-flash", ev.ModelId);
            Assert.Equal(@"C:\proj\pulse", ev.ProjectPath);
            Assert.Equal(1000, ev.TtftMs);
            Assert.Equal(4000, ev.GenerationMs);
            Assert.Equal(1800, ev.TotalTokens);
        }
        finally
        {
            if (Directory.Exists(dir)) Directory.Delete(dir, true);
            var dbDir = Path.GetDirectoryName(dbPath)!;
            if (Directory.Exists(dbDir)) Directory.Delete(dbDir, true);
        }
    }

    [Fact]
    public void PricingEngine_RejectsNegativeOpenRouterPrices_AllowsFreeModels()
    {
        var json = Encoding.UTF8.GetBytes("""
            {
              "data": [
                { "id": "router/auto", "pricing": { "prompt": "-1", "completion": "-1" } },
                { "id": "vendor/free-model", "pricing": { "prompt": "0", "completion": "0" } },
                { "id": "vendor/paid-model", "pricing": { "prompt": "0.000002", "completion": "0.000008" } }
              ]
            }
            """);
        var rules = PricingEngine.ParseOpenRouterModelsJson(json);
        Assert.DoesNotContain(rules, r => r.Model == "router/auto");
        Assert.Contains(rules, r => r.Model == "vendor/free-model");
        Assert.Contains(rules, r => r.Model == "vendor/paid-model" && Math.Abs(r.InputPerMTok - 2.0) < 0.001);
    }

    [Fact]
    public async Task AnalyticsEngine_ClipsBillingCycleRoi_On90DayRange()
    {
        var dbPath = TempDbPath();
        var dir = Path.GetDirectoryName(dbPath)!;
        try
        {
            using var store = new PulseSqliteStore(dbPath);
            var now = DateTimeOffset.Now;
            var twoMonthsAgo = now.AddDays(-65);
            await store.UpsertUsageEventsAsync(
            [
                new UsageEvent("roi-old", ProviderId.Codex, "h", "codex_tur", "s1", null, null, "gpt-6.3-astra", twoMonthsAgo, PulseDateHelpers.ToLocalDay(twoMonthsAgo), 10, 100_000, 0, 0, 10_000, 0, 110_000),
                new UsageEvent("roi-now", ProviderId.Codex, "h", "codex_tur", "s2", null, null, "gpt-6.3-astra", now.AddHours(-1), PulseDateHelpers.ToLocalDay(now), 10, 100_000, 0, 0, 10_000, 0, 110_000)
            ]);
            var engine = new AnalyticsEngine(PricingEngine.LoadDefault());
            var range = PulseDateHelpers.DateRange(TimeRangePreset.Days90, now);
            var subs = new[] { new SubscriptionConfig(ProviderId.Codex, "Pro", 200.0, CurrencyCode.USD, 1, true) };
            var report = await engine.BuildReportAsync(store, range.Start, range.End, false, [], subs);
            Assert.Single(report.SubscriptionRois);
            // Total 90d spend is 2x the single-event cost; current billing cycle ROI MUST include ONLY roi-now!
            Assert.True(report.SubscriptionRois[0].CycleApiEquivalentUsd < report.Cost.EstimatedApiEquivalentUsd * 0.75);
        }
        finally
        {
            if (Directory.Exists(dir)) Directory.Delete(dir, true);
        }
    }

    [Fact]
    public void CsvCell_NeutralizesFormulaInjection()
    {
        Assert.Equal("'=SUM(A1)", PulseSqliteStore.CsvCell("=SUM(A1)"));
        Assert.Equal("'+cmd", PulseSqliteStore.CsvCell("+cmd"));
        Assert.Equal("\"hello,world\"", PulseSqliteStore.CsvCell("hello,world"));
    }

    [Fact]
    public async Task SqliteStore_MigratesV1ToV4_WithBackupAndQuotaDedup()
    {
        var dbPath = TempDbPath();
        var dir = Path.GetDirectoryName(dbPath)!;
        try
        {
            using (var conn = new SqliteConnection($"Data Source={dbPath};Pooling=false"))
            {
                conn.Open();
                using var cmd = conn.CreateCommand();
                cmd.CommandText = """
                    CREATE TABLE schema_meta (key TEXT PRIMARY KEY, value TEXT NOT NULL);
                    INSERT INTO schema_meta VALUES ('schema_version', '1');
                    CREATE TABLE quota_snapshots (
                        id INTEGER PRIMARY KEY AUTOINCREMENT,
                        provider_id TEXT NOT NULL, account_hash TEXT NOT NULL, pool_id TEXT NOT NULL,
                        pool_name TEXT NOT NULL, window_id TEXT NOT NULL, window_label TEXT NOT NULL,
                        window_minutes INTEGER, remaining_percent REAL, used_percent REAL,
                        resets_at_epoch REAL, plan_name TEXT, credits_remaining REAL, credits_usd REAL,
                        resets_available_count INTEGER, next_reset_expiry_epoch REAL,
                        source_kind TEXT NOT NULL, captured_at_epoch REAL NOT NULL
                    );
                    INSERT INTO quota_snapshots (provider_id, account_hash, pool_id, pool_name, window_id, window_label, remaining_percent, used_percent, source_kind, captured_at_epoch)
                    VALUES ('codex','a','codex','Codex','session','5 小时',80,20,'test',1797700000);
                    INSERT INTO quota_snapshots (provider_id, account_hash, pool_id, pool_name, window_id, window_label, remaining_percent, used_percent, source_kind, captured_at_epoch)
                    VALUES ('codex','a','codex','Codex','session','5 小时',75,25,'test',1797700000);
                    CREATE TABLE usage_events (
                        event_id TEXT PRIMARY KEY, provider_id TEXT NOT NULL, account_hash TEXT NOT NULL,
                        source_kind TEXT NOT NULL, session_id TEXT NOT NULL, turn_id TEXT, project_path TEXT,
                        model_id TEXT NOT NULL, timestamp_epoch REAL NOT NULL, local_day TEXT NOT NULL,
                        local_hour INTEGER NOT NULL, input_tokens INTEGER NOT NULL, cached_input_tokens INTEGER NOT NULL,
                        cache_write_tokens INTEGER NOT NULL DEFAULT 0, output_tokens INTEGER NOT NULL,
                        reasoning_output_tokens INTEGER NOT NULL DEFAULT 0, total_tokens INTEGER NOT NULL,
                        reasoning_included_in_output INTEGER NOT NULL DEFAULT 1, actual_cost_usd REAL,
                        is_api_billed INTEGER NOT NULL DEFAULT 0
                    );
                    CREATE TABLE file_cursors (
                        file_path TEXT PRIMARY KEY, provider_id TEXT NOT NULL, dev INTEGER NOT NULL, ino INTEGER NOT NULL,
                        byte_offset INTEGER NOT NULL, file_size INTEGER NOT NULL, mtime_ns INTEGER NOT NULL,
                        has_tur INTEGER NOT NULL DEFAULT 0, last_total_in INTEGER NOT NULL DEFAULT 0,
                        last_total_cached INTEGER NOT NULL DEFAULT 0, last_total_out INTEGER NOT NULL DEFAULT 0,
                        last_total_reasoning INTEGER NOT NULL DEFAULT 0, last_total_all INTEGER NOT NULL DEFAULT 0,
                        last_model TEXT, last_cwd TEXT, last_account_hash TEXT, updated_at_epoch REAL NOT NULL
                    );
                    """;
                cmd.ExecuteNonQuery();
            }

            using var store = new PulseSqliteStore(dbPath);
            Assert.Equal(6, await store.GetSchemaVersionAsync());
            Assert.Equal(1, await store.QuotaSnapshotCountAsync());
            var latest = await store.FetchLatestQuotaSnapshotsAsync(ProviderId.Codex);
            Assert.Single(latest);
            Assert.Equal(75.0, latest[0].RemainingPercent!.Value, precision: 2);
            var backupDir = Path.Combine(dir, "backups");
            Assert.True(Directory.Exists(backupDir));
            Assert.NotEmpty(Directory.GetFiles(backupDir, "pulse-v1-*.sqlite"));
        }
        finally
        {
            if (Directory.Exists(dir)) Directory.Delete(dir, true);
        }
    }

    [Fact]
    public async Task Benchmark_StreamingScanAndSqliteMemoryFootprint()
    {
        var dbPath = TempDbPath();
        var dir = Path.GetDirectoryName(dbPath)!;
        try
        {
            using var store = new PulseSqliteStore(dbPath);
            var now = DateTimeOffset.Now;
            var events = new List<UsageEvent>(1000);
            for (var i = 0; i < 1000; i++)
            {
                var p = (i % 3) switch { 0 => ProviderId.Codex, 1 => ProviderId.Antigravity, _ => ProviderId.DeepSeek };
                var model = p switch { ProviderId.Codex => "gpt-6.3-astra", ProviderId.Antigravity => "gemini-4-hydrogen", _ => "deepseek-flash" };
                var ts = now.AddMinutes(-i * 30);
                events.Add(new UsageEvent(
                    $"bench-{i}", p, "acct-bench", "bench", $"sess-{i / 10}", null, @"C:\proj\pulse",
                    model, ts, PulseDateHelpers.ToLocalDay(ts), PulseDateHelpers.ToLocalHour(ts),
                    10_000, 6_000, 0, 1_500, 300, 11_500,
                    ReasoningIncludedInOutput: p != ProviderId.DeepSeek));
            }

            var sw = Stopwatch.StartNew();
            await store.UpsertUsageEventsAsync(events);
            var ingestMs = sw.ElapsedMilliseconds;

            var engine = new AnalyticsEngine(PricingEngine.LoadDefault());
            sw.Restart();
            var range = PulseDateHelpers.DateRange(TimeRangePreset.Days30, now);
            var report = await engine.BuildReportAsync(store, range.Start, range.End, false, [], []);
            var metrics = await engine.BuildWidgetMetricsAsync(store, now);
            var queryMs = sw.ElapsedMilliseconds;

            await store.ReleaseMemoryAsync(checkpointWal: true);
            GC.Collect(GC.MaxGeneration, GCCollectionMode.Forced, true, true);
            GC.WaitForPendingFinalizers();

            var proc = Process.GetCurrentProcess();
            var workingSetMb = proc.WorkingSet64 / 1_048_576.0;
            var privateMb = proc.PrivateMemorySize64 / 1_048_576.0;
            var managedMb = GC.GetTotalMemory(true) / 1_048_576.0;

            output.WriteLine($"BENCH_INGEST_1000_MS={ingestMs}");
            output.WriteLine($"BENCH_REPORT_AND_WIDGET_MS={queryMs}");
            output.WriteLine($"BENCH_WORKING_SET_MB={workingSetMb:F2}");
            output.WriteLine($"BENCH_PRIVATE_MB={privateMb:F2}");
            output.WriteLine($"BENCH_MANAGED_HEAP_MB={managedMb:F2}");

            Assert.Equal(1000, await store.EventCountAsync());
            Assert.True(report.Cost.TotalTokens > 0);
            Assert.True(metrics.Last30dTokens > 0);
            Assert.True(managedMb < 50.0, $"Managed heap too high: {managedMb:F2} MB");
        }
        finally
        {
            if (Directory.Exists(dir)) Directory.Delete(dir, true);
        }
    }

    // =========================================================================
    // Pulse v2.7.0 + v3.0.0 Regression Tests
    // =========================================================================

    [Fact]
    public void CodexAccounts_DeduplicatesAndResolvesPinFallback()
    {
        Assert.Equal("Work Main", Pulse.Core.Providers.CodexAccount.CleanNote("  Work   Main  "));
        var a1 = new Pulse.Core.Providers.CodexAccount("hash-aaa1", "", "dev@example.com", "#4C8DF6", []);
        var a2 = new Pulse.Core.Providers.CodexAccount("hash-bbb2", "Personal", "p@privaterelay.appleid.com", "#22B8A6", []);
        Assert.Equal("dev", a1.DisplayName(null));
        Assert.Equal("主力账号", a1.DisplayName(new Dictionary<string, string> { ["hash-aaa1"] = "主力账号" }));
        Assert.Equal("Personal", a2.FallbackName);

        var dir = new Pulse.Core.Providers.CodexAccountDirectory([a1, a2], StandardId: a1.Id, RecentId: a2.Id, CustomId: null);
        Assert.Equal(a2.Id, dir.SelectedId(pin: a2.Id, active: a1.Id));
        // Signed-out pinned account falls back to StandardId automatically
        Assert.Equal(a1.Id, dir.SelectedId(pin: "signed-out-id", active: null));

        // JWT presentation claim extraction (no verification / display only)
        var payload = Convert.ToBase64String(Encoding.UTF8.GetBytes("""{"https://api.openai.com/auth":{"chatgpt_account_id":"acct_123"},"email":"u@openai.com"}"""))
            .TrimEnd('=').Replace('+', '-').Replace('/', '_');
        var (aid, email) = Pulse.Core.Providers.CodexAccountSource.ReadJwtIdentity($"hdr.{payload}.sig");
        Assert.Equal("acct_123", aid);
        Assert.Equal("u@openai.com", email);
    }

    [Fact]
    public async Task QuotaPace_RequiresThreeSamplesTenMinutesTwoIncreases()
    {
        var dbPath = TempDbPath();
        var dir = Path.GetDirectoryName(dbPath)!;
        try
        {
            using var store = new PulseSqliteStore(dbPath);
            var start = new DateTimeOffset(2026, 12, 20, 4, 0, 0, TimeSpan.Zero);
            var reset = start.AddHours(5);
            var s1 = new QuotaWindowSnapshot(ProviderId.Antigravity, "acct", "gemini", "Gemini", "session", "5 小时", 300, 90, 10, reset, null, null, null, null, null, "antigravity_official_cli", start.AddMinutes(30), StartsAt: start);
            var s2 = s1 with { RemainingPercent = 82, UsedPercent = 18, CapturedAt = start.AddMinutes(40) };
            var s3 = s1 with { RemainingPercent = 70, UsedPercent = 30, CapturedAt = start.AddMinutes(50) };

            await store.InsertQuotaSnapshotsAsync([s1, s2]);
            var pace = await store.ComputeQuotaPaceAsync(s3);
            Assert.NotNull(pace);
            Assert.Equal(3, pace!.Samples);
            Assert.Equal(20.0, pace.Change, precision: 2);
            Assert.Equal(60.0, pace.PointsPerHour, precision: 1);
            Assert.True(pace.IsFresh(s3.CapturedAt.AddMinutes(2)));
            Assert.False(pace.IsFresh(s3.CapturedAt.AddMinutes(20)));
            Assert.NotNull(pace.Exhaustion(s3.CapturedAt.AddMinutes(2)));

            // Recovery resets pace calculation
            var sDrop = s1 with { RemainingPercent = 95, UsedPercent = 5, CapturedAt = start.AddMinutes(45) };
            await store.InsertQuotaSnapshotsAsync([sDrop]);
            Assert.Null(await store.ComputeQuotaPaceAsync(s3));
        }
        finally { if (Directory.Exists(dir)) Directory.Delete(dir, true); }
    }

    [Fact]
    public void GatewayBudget_ComputesPeriodsDerivesLimitsAndRefusesMissingHistory()
    {
        var now = new DateTimeOffset(2026, 12, 20, 6, 0, 0, TimeSpan.Zero); // 2026-12-20 14:00 UTC+8
        using var doc = JsonDocument.Parse("""{"window":"today","data":[{"credit":4.5,"total_tokens":1000},{"credit":null,"total_tokens":0}]}""");
        var today = GatewayBudget.Today(doc.RootElement);
        Assert.Equal(4.5, today!.Value, precision: 4);

        var badHist = GatewayBudget.History(Encoding.UTF8.GetBytes("""{"data":[{"date":"2026-12-19","credit":3},{"date":"2026-12-19","credit":4}]}"""));
        Assert.Empty(badHist);
        var mockHist = GatewayBudget.History(Encoding.UTF8.GetBytes("""{"mock":true,"data":[{"date":"2026-12-19","credit":3}]}"""));
        Assert.Empty(mockHist);

        var cfg = new Pulse.Core.Providers.CustomCreditsGatewayConfig("https://gw.test", "测试网关", DailyLimit: 10.0, DeriveLimits: true, WeekStart: 2, MonthStart: 1, TimeZoneId: "UTC+8");
        var wins = GatewayBudget.Windows(cfg, now, "acct-gw", today: 4.5, reportedLimit: null, history: new Dictionary<string, double>());
        Assert.Equal(3, wins.Count); // Day, derived Week (70), derived Month (310)
        Assert.Equal(4.5, wins[0].BillingUsed!.Value, precision: 2);
        Assert.Equal(10.0, wins[0].BillingLimit!.Value, precision: 2);
        // Prior days missing => weekly & monthly BillingUsed MUST be null (never interpolated!)
        Assert.Null(wins[1].BillingUsed);
        Assert.Equal(70.0, wins[1].BillingLimit!.Value, precision: 2);
        Assert.Null(wins[2].BillingUsed);
        Assert.Equal(310.0, wins[2].BillingLimit!.Value, precision: 2);
        Assert.False(wins[1].IsEmptyPool);
    }

    [Fact]
    public async Task TrendSeries_EarliestPeakTie_ActiveOnlyMean_AndSessionMatching()
    {
        var dbPath = TempDbPath();
        var dir = Path.GetDirectoryName(dbPath)!;
        try
        {
            using var store = new PulseSqliteStore(dbPath);
            var t0 = new DateTimeOffset(2026, 12, 20, 2, 0, 0, TimeSpan.Zero);
            var t1 = t0.AddHours(2);
            await store.UpsertUsageEventsAsync(
            [
                new UsageEvent("tr1", ProviderId.Codex, "h", "codex_tur", "s1", null, @"C:\repo\a", "gpt-6.3-astra", t0, PulseDateHelpers.ToLocalDay(t0), 10, 1000, 0, 0, 200, 0, 1200),
                new UsageEvent("tr2", ProviderId.Antigravity, "h", "agy", "s2", null, @"C:\repo\a", "gemini-4-hydrogen", t1, PulseDateHelpers.ToLocalDay(t1), 12, 1000, 0, 0, 200, 0, 1200),
                // Secondary model inside s1 (to verify SessionSummary.Matches keeps full session!)
                new UsageEvent("tr3", ProviderId.Codex, "h", "codex_tur", "s1", null, @"C:\repo\a", "gpt-6.2-sol", t0.AddMinutes(5), PulseDateHelpers.ToLocalDay(t0), 10, 300, 0, 0, 100, 0, 400)
            ]);

            var engine = new AnalyticsEngine(PricingEngine.LoadDefault());
            var range = PulseDateHelpers.DateRange(TimeRangePreset.Custom, customStart: t0.AddHours(-1), customEnd: t1.AddHours(1), exclusiveEnd: true);
            var report = await engine.BuildReportAsync(store, range.Start, range.End, true, [], [], new UsageSelection(Company: ModelCompany.OpenAI));
            Assert.Equal(1600, report.Cost.TotalTokens);
            Assert.NotEmpty(report.ResolvedProjectOptions);

            var full = await engine.BuildReportAsync(store, range.Start, range.End, true, [], []);
            var series = TrendSeries.Build(full, TrendScale.Hour);
            Assert.Equal(2, series.ActiveCount);
            Assert.Equal(1400, series.AverageActiveTokens);
            Assert.Equal(1600, series.Peak!.Sample.Tokens);

            var s1 = full.Sessions.First(s => s.SessionId == "s1");
            Assert.True(s1.Matches("gpt-6.2-sol", ModelCompany.OpenAI, "repo"));
            Assert.False(s1.Matches("gemini-4-hydrogen", null, ""));
        }
        finally { if (Directory.Exists(dir)) Directory.Delete(dir, true); }
    }

    [Fact]
    public void PulseDateHelpers_ExclusiveEnd_UsesHalfOpenInterval()
    {
        var start = new DateTimeOffset(2026, 12, 20, 10, 0, 0, TimeSpan.FromHours(8));
        var end = new DateTimeOffset(2026, 12, 20, 12, 0, 0, TimeSpan.FromHours(8));
        var (s, e, isHourly) = PulseDateHelpers.DateRange(TimeRangePreset.Custom, customStart: start, customEnd: end, exclusiveEnd: true);
        Assert.Equal(start, s);
        Assert.Equal(end, e);
        Assert.True(isHourly);
    }

    [Fact]
    public void CustomRangeFormatter_FormatsSameDayCrossDayCrossYearAndSubDay()
    {
        var now = new DateTimeOffset(2026, 12, 20, 12, 0, 0, TimeZoneInfo.Local.BaseUtcOffset);
        var d11 = new DateTimeOffset(2026, 12, 11, 0, 0, 0, TimeZoneInfo.Local.BaseUtcOffset);
        var d20 = new DateTimeOffset(2026, 12, 20, 0, 0, 0, TimeZoneInfo.Local.BaseUtcOffset);
        var d21 = new DateTimeOffset(2026, 12, 21, 0, 0, 0, TimeZoneInfo.Local.BaseUtcOffset);
        var d2025 = new DateTimeOffset(2025, 12, 28, 0, 0, 0, TimeZoneInfo.Local.BaseUtcOffset);
        var sSub = new DateTimeOffset(2026, 12, 20, 9, 0, 0, TimeZoneInfo.Local.BaseUtcOffset);
        var eSub = new DateTimeOffset(2026, 12, 20, 18, 30, 0, TimeZoneInfo.Local.BaseUtcOffset);

        Assert.Equal("12/11-12/20", CustomRangeFormatter.FormatCompact(d11, d21, exclusiveEnd: true, now));
        Assert.Equal("12/11-12/20", CustomRangeFormatter.FormatCompact(d11, d20, exclusiveEnd: false, now));
        Assert.Equal("12/20", CustomRangeFormatter.FormatCompact(d20, d21, exclusiveEnd: true, now));
        Assert.Equal("25/12/28-26/12/20", CustomRangeFormatter.FormatCompact(d2025, d21, exclusiveEnd: true, now));
        Assert.Equal("12/20 09:00-18:30", CustomRangeFormatter.FormatCompact(sSub, eSub, exclusiveEnd: true, now));
        Assert.Equal("2026-12-11 — 2026-12-20", CustomRangeFormatter.FormatFullInterval(d11, d21, exclusiveEnd: true));
    }

    [Fact]
    public void TrayDisplayDensity_DefaultsAndParsing()
    {
        Assert.Equal(TrayDisplayDensity.Standard, TrayDisplayDensityExtensions.Parse(null));
        Assert.Equal(TrayDisplayDensity.Standard, TrayDisplayDensityExtensions.Parse("standard"));
        Assert.Equal(TrayDisplayDensity.Compact, TrayDisplayDensityExtensions.Parse("compact"));
        Assert.Equal(TrayDisplayDensity.Minimal, TrayDisplayDensityExtensions.Parse("MINIMAL"));
        Assert.True(TrayDisplayDensity.Standard.DefaultShowCodexAccountLabel());
        Assert.False(TrayDisplayDensity.Compact.DefaultShowCodexAccountLabel());
        Assert.False(TrayDisplayDensity.Minimal.DefaultShowCodexAccountLabel());
    }

    [Fact]
    public void TrayTooltipFormatter_MultilineRespectsDensityAccountLabelAnd127CharLimit()
    {
        var now = new DateTimeOffset(2026, 12, 20, 12, 0, 0, TimeSpan.Zero);
        var entries = new[]
        {
            new TrayTooltipEntry("Codex", "个人", 74, now.AddHours(4).AddMinutes(12), now.AddHours(2), IsAtRisk: true, IsStale: false),
            new TrayTooltipEntry("AG", null, 85, now.AddHours(3), null, IsAtRisk: false, IsStale: false)
        };

        var std = TrayTooltipFormatter.FormatMultiline("561.9M", entries, TrayDisplayDensity.Standard, showRemaining: true, showCodexAccountLabel: true, now);
        Assert.Contains("Pulse · 今日 561.9M\n", std);
        Assert.Contains("Codex(个人) 余74% · 重置 4h 12m ⏳预计2h用完", std);
        Assert.Contains("AG 余85% · 重置 3h", std);

        var min = TrayTooltipFormatter.FormatMultiline("561.9M", entries, TrayDisplayDensity.Minimal, showRemaining: false, showCodexAccountLabel: false, now);
        Assert.Contains("Codex 用26 · 重置 4h 12m •", min);
        Assert.DoesNotContain("%", min);
        Assert.DoesNotContain("个人", min);

        var many = Enumerable.Range(0, 10)
            .Select(i => new TrayTooltipEntry($"Provider{i}", $"AccountLongName{i}", 50, now.AddHours(5), now.AddHours(1), true, false))
            .ToList();
        var clamped = TrayTooltipFormatter.FormatMultiline("999.9M", many, TrayDisplayDensity.Standard, true, true, now);
        Assert.True(clamped.Length <= TrayTooltipFormatter.MaxWin32TooltipLength);
        Assert.EndsWith("…", clamped);
    }

    [Fact]
    public void PulseDateHelpers_QuickRangeIntervals_MatchExpectedBoundaries()
    {
        var now = new DateTimeOffset(2026, 12, 20, 15, 0, 0, TimeSpan.FromHours(8));
        var (h24s, h24e, h24Hourly) = PulseDateHelpers.DateRange(TimeRangePreset.Hours24, now);
        Assert.True(h24Hourly);
        Assert.Equal(24.0, (h24e - h24s).TotalHours, precision: 2);

        var (d90s, d90e, d90Hourly) = PulseDateHelpers.DateRange(TimeRangePreset.Days90, now);
        Assert.False(d90Hourly);
        Assert.Equal(90, (int)Math.Round((d90e - d90s).TotalDays));
    }
}
