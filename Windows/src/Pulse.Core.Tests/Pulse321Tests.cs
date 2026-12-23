using System.Text;
using System.Text.Json;
using Microsoft.Data.Sqlite;
using Pulse.Core.Abstractions;
using Pulse.Core.Aggregation;
using Pulse.Core.Alerts;
using Pulse.Core.Domain;
using Pulse.Core.Localization;
using Pulse.Core.Parsing;
using Pulse.Core.Pricing;
using Pulse.Core.Providers;
using Pulse.Core.Storage;
using Pulse.Core.Widgets;
using Xunit;

[assembly: CollectionBehavior(DisableTestParallelization = true)]

namespace Pulse.Core.Tests;

public sealed class Pulse321Tests
{
    private static string TempDir()
    {
        var dir = Path.Combine(Path.GetTempPath(), $"pulse-321-tests-{Guid.NewGuid():N}");
        Directory.CreateDirectory(dir);
        return dir;
    }

    private sealed class FakeHttpClient(Func<PulseHttpRequest, PulseHttpResponse> handler) : IPulseHttpClient
    {
        public List<PulseHttpRequest> Requests { get; } = [];

        public Task<PulseHttpResponse> SendAsync(PulseHttpRequest request, CancellationToken ct = default)
        {
            Requests.Add(request);
            return Task.FromResult(handler(request));
        }
    }

    private sealed class FakePaths : IProviderPathResolver
    {
        public List<string> CodexSessionRoots { get; init; } = [];
        public List<string> CodexAuthFiles { get; init; } = [];
        public List<string> AntigravityBrainRoots { get; init; } = [];
        public List<string> AntigravitySummaryDbs { get; init; } = [];
        public List<string> AntigravityCliDirs { get; init; } = [];
        public List<string> DeepSeekSessionRoots { get; init; } = [];
        public List<string> ClaudeProjectRoots { get; init; } = [];
        public List<string> ClaudeCredentialFiles { get; init; } = [];
        public List<string> ClaudeDesktopSessionsRoots { get; init; } = [];
        public List<string> ClaudeDesktopUsageHistoryFiles { get; init; } = [];
        public List<string> ClaudeProfileFiles { get; init; } = [];
        public bool ClaudeDesktopInstalled { get; init; }
        public List<string> GeminiCliRoots { get; init; } = [];
        public List<string> OpenCodeDatabaseFiles { get; init; } = [];
        public List<string> CommandCodeProjectRoots { get; init; } = [];
        public List<string> CommandCodeAuthFiles { get; init; } = [];
        public List<string> TokenHarborConfigFiles { get; init; } = [];

        public IReadOnlyList<string> GetCodexSessionRoots() => CodexSessionRoots;
        public IReadOnlyList<string> GetCodexAuthFiles() => CodexAuthFiles;
        public IReadOnlyList<string> GetAntigravityBrainRoots() => AntigravityBrainRoots;
        public IReadOnlyList<string> GetAntigravitySummaryDbs() => AntigravitySummaryDbs;
        public IReadOnlyList<string> GetAntigravityCliDirs() => AntigravityCliDirs;
        public IReadOnlyList<string> GetDeepSeekSessionRoots() => DeepSeekSessionRoots;
        public IReadOnlyList<string> GetClaudeProjectRoots() => ClaudeProjectRoots;
        public IReadOnlyList<string> GetClaudeCredentialFiles() => ClaudeCredentialFiles;
        public IReadOnlyList<string> GetClaudeDesktopSessionsRoots() => ClaudeDesktopSessionsRoots;
        public IReadOnlyList<string> GetClaudeDesktopUsageHistoryFiles() => ClaudeDesktopUsageHistoryFiles;
        public IReadOnlyList<string> GetClaudeProfileFiles() => ClaudeProfileFiles;
        public bool IsClaudeDesktopInstalled() => ClaudeDesktopInstalled;
        public IReadOnlyList<string> GetGeminiCliRoots() => GeminiCliRoots;
        public IReadOnlyList<string> GetOpenCodeDatabaseFiles() => OpenCodeDatabaseFiles;
        public IReadOnlyList<string> GetCommandCodeProjectRoots() => CommandCodeProjectRoots;
        public IReadOnlyList<string> GetCommandCodeAuthFiles() => CommandCodeAuthFiles;
        public IReadOnlyList<string> GetTokenHarborConfigFiles() => TokenHarborConfigFiles;
        public string? NormalizeProjectPath(string? rawPath, string sourceFilePath) => rawPath;
        public IDisposable OpenSafeLocalSqliteCopy(string dbPath, out string localDbPath)
        {
            localDbPath = dbPath;
            return new NoopDisposable();
        }

        private sealed class NoopDisposable : IDisposable { public void Dispose() { } }
    }

    // -------------------------------------------------------------------------
    // 1. Storage & Schema v6
    // -------------------------------------------------------------------------

    [Fact]
    public async Task SqliteStore_MigratesV4ToV6_AddsResumeState_ResetsOnlyCodexCursors()
    {
        var dir = TempDir();
        var dbPath = Path.Combine(dir, "pulse.sqlite");
        try
        {
            using (var conn = new SqliteConnection($"Data Source={dbPath};Pooling=false"))
            {
                conn.Open();
                using var cmd = conn.CreateCommand();
                cmd.CommandText = """
                    CREATE TABLE schema_meta (key TEXT PRIMARY KEY, value TEXT NOT NULL);
                    INSERT INTO schema_meta VALUES ('schema_version', '4');
                    CREATE TABLE usage_events (
                        event_id TEXT PRIMARY KEY, provider_id TEXT NOT NULL, account_hash TEXT NOT NULL,
                        source_kind TEXT NOT NULL, session_id TEXT NOT NULL, turn_id TEXT, project_path TEXT,
                        model_id TEXT NOT NULL, timestamp_epoch REAL NOT NULL, local_day TEXT NOT NULL,
                        local_hour INTEGER NOT NULL, input_tokens INTEGER NOT NULL, cached_input_tokens INTEGER NOT NULL,
                        cache_write_tokens INTEGER NOT NULL DEFAULT 0, output_tokens INTEGER NOT NULL,
                        reasoning_output_tokens INTEGER NOT NULL DEFAULT 0, total_tokens INTEGER NOT NULL,
                        reasoning_included_in_output INTEGER NOT NULL DEFAULT 1, actual_cost_usd REAL,
                        is_api_billed INTEGER NOT NULL DEFAULT 0, service_tier TEXT, reasoning_effort TEXT,
                        compaction_count INTEGER NOT NULL DEFAULT 0, ttft_ms REAL, generation_ms REAL
                    );
                    INSERT INTO usage_events (event_id, provider_id, account_hash, source_kind, session_id, model_id, timestamp_epoch, local_day, local_hour, input_tokens, cached_input_tokens, output_tokens, total_tokens)
                    VALUES ('cx-keep', 'codex', 'a', 'codex_tur', 's1', 'gpt-6.3-astra', 1797700000, '2026-12-19', 10, 100, 0, 10, 110);
                    CREATE TABLE file_cursors (
                        file_path TEXT PRIMARY KEY, provider_id TEXT NOT NULL, dev INTEGER NOT NULL, ino INTEGER NOT NULL,
                        byte_offset INTEGER NOT NULL, file_size INTEGER NOT NULL, mtime_ns INTEGER NOT NULL,
                        has_tur INTEGER NOT NULL DEFAULT 0, last_total_in INTEGER NOT NULL DEFAULT 0,
                        last_total_cached INTEGER NOT NULL DEFAULT 0, last_total_out INTEGER NOT NULL DEFAULT 0,
                        last_total_reasoning INTEGER NOT NULL DEFAULT 0, last_total_all INTEGER NOT NULL DEFAULT 0,
                        last_model TEXT, last_cwd TEXT, last_account_hash TEXT, updated_at_epoch REAL NOT NULL
                    );
                    INSERT INTO file_cursors (file_path, provider_id, dev, ino, byte_offset, file_size, mtime_ns, updated_at_epoch)
                    VALUES ('c:\\codex\\r1.jsonl', 'codex', 0, 0, 100, 100, 1, 1797700000);
                    INSERT INTO file_cursors (file_path, provider_id, dev, ino, byte_offset, file_size, mtime_ns, updated_at_epoch)
                    VALUES ('c:\\claude\\p1.jsonl', 'claude', 0, 0, 200, 200, 1, 1797700000);
                    """;
                cmd.ExecuteNonQuery();
            }

            using var store = new PulseSqliteStore(dbPath);
            Assert.Equal(6, await store.GetSchemaVersionAsync());
            Assert.Equal(DatabaseRecoveryMode.None, store.RecoveryMode);
            // v6 resets Codex cursors only; Claude cursor & existing events are preserved
            Assert.Empty(await store.FetchCursorsAsync(ProviderId.Codex));
            Assert.Single(await store.FetchCursorsAsync(ProviderId.Claude));
            Assert.Equal(1, await store.EventCountAsync());
            Assert.True(Directory.Exists(Path.Combine(dir, "backups")));
            Assert.NotEmpty(Directory.GetFiles(Path.Combine(dir, "backups"), "pulse-v4-*.sqlite"));
        }
        finally { Directory.Delete(dir, true); }
    }

    [Fact]
    public async Task SqliteStore_RecoversCorruptDatabase_AndNeverDowngradesNewerSchema()
    {
        var dir = TempDir();
        var corruptDb = Path.Combine(dir, "corrupt.sqlite");
        var newerDb = Path.Combine(dir, "newer.sqlite");
        try
        {
            await File.WriteAllTextAsync(corruptDb, "this is definitely not a sqlite database header");
            await File.WriteAllTextAsync(corruptDb + "-wal", "stale-wal");
            await File.WriteAllTextAsync(corruptDb + "-shm", "stale-shm");

            using (var recovered = new PulseSqliteStore(corruptDb))
            {
                Assert.Equal(DatabaseRecoveryMode.StartedEmpty, recovered.RecoveryMode);
                Assert.Equal(6, await recovered.GetSchemaVersionAsync());
                Assert.False(File.Exists(corruptDb + "-wal") && new FileInfo(corruptDb + "-wal").Length == "stale-wal".Length);
            }

            // Newer schema version MUST NOT be downgraded
            using (var conn = new SqliteConnection($"Data Source={newerDb};Pooling=false"))
            {
                conn.Open();
                using var cmd = conn.CreateCommand();
                cmd.CommandText = "CREATE TABLE schema_meta (key TEXT PRIMARY KEY, value TEXT NOT NULL); INSERT INTO schema_meta VALUES ('schema_version', '99');";
                cmd.ExecuteNonQuery();
            }
            using (var store = new PulseSqliteStore(newerDb))
            {
                Assert.Equal(99, await store.GetSchemaVersionAsync());
            }
        }
        finally { Directory.Delete(dir, true); }
    }

    [Fact]
    public async Task SqliteStore_IngestAsync_RemoveTwinsScopedToRestatingSessions_PreservesOtherSessionsAndMultiLog()
    {
        var dir = TempDir();
        try
        {
            using var store = new PulseSqliteStore(Path.Combine(dir, "pulse.sqlite"));
            var ts = new DateTimeOffset(2026, 12, 20, 4, 0, 0, TimeSpan.Zero);

            var oldInSameSession = new UsageEvent("codex:tc:old", ProviderId.Codex, "h", "codex_tc_fallback", "sess-A", null, null, "gpt-6.3-astra", ts, "2026-12-20", 12, 100, 0, 0, 20, 0, 120);
            var unrelatedTwin = new UsageEvent("codex:tc:other", ProviderId.Codex, "h", "codex_tc_fallback", "sess-B", null, null, "gpt-6.3-astra", ts, "2026-12-20", 12, 100, 0, 0, 20, 0, 120);
            var siblingInSameSession = new UsageEvent("codex:resp:log2", ProviderId.Codex, "h", "codex_tur", "sess-A", null, null, "gpt-6.3-astra", ts.AddSeconds(10), "2026-12-20", 12, 500, 0, 0, 100, 0, 600);
            await store.UpsertUsageEventsAsync([oldInSameSession, unrelatedTwin, siblingInSameSession]);

            var restated = new UsageEvent("codex:tc:new", ProviderId.Codex, "h", "codex_tc_fallback", "sess-A", null, null, "gpt-6.3-astra", ts, "2026-12-20", 12, 100, 0, 0, 20, 0, 120);
            var cursor = new FileCursor("c:\\log1.jsonl", ProviderId.Codex, 0, 0, 10, 10, 1, false, 0, 0, 0, 0, 0, null, null, null, ts);
            await store.IngestAsync([restated], [], cursor, restatingSessions: ["sess-A"]);

            var seen = new List<string>();
            await store.StreamUsageEventsAsync(ts.AddHours(-1), ts.AddHours(1), null, ev => seen.Add(ev.EventId));
            // Old twin in sess-A replaced, sibling TUR preserved, unrelated sess-B twin preserved!
            Assert.DoesNotContain("codex:tc:old", seen);
            Assert.Contains("codex:tc:new", seen);
            Assert.Contains("codex:resp:log2", seen);
            Assert.Contains("codex:tc:other", seen);
        }
        finally { Directory.Delete(dir, true); }
    }

    [Fact]
    public async Task SqliteStore_CompactQuotaHistory_DropsOldDuplicatesKeepsLatest()
    {
        var dir = TempDir();
        try
        {
            using var store = new PulseSqliteStore(Path.Combine(dir, "pulse.sqlite"));
            var t0 = new DateTimeOffset(2026, 11, 1, 0, 0, 0, TimeSpan.Zero);
            var snaps = new List<QuotaWindowSnapshot>();
            for (var i = 0; i < 6; i++)
            {
                snaps.Add(new QuotaWindowSnapshot(
                    ProviderId.Codex, "a", "codex", "Codex", "session", "5 小时", 300,
                    90, 10, t0.AddHours(5), null, null, null, null, null, "test", t0.AddMinutes(i * 5)));
            }
            await store.InsertQuotaSnapshotsAsync(snaps);
            Assert.Equal(6, await store.QuotaSnapshotCountAsync());

            var removed = await store.CompactQuotaHistoryAsync(t0.AddDays(10));
            Assert.Equal(4, removed);
            Assert.Equal(2, await store.QuotaSnapshotCountAsync());
        }
        finally { Directory.Delete(dir, true); }
    }

    // -------------------------------------------------------------------------
    // 2. Codex Parser (compaction dedup, fork ownsSession, resume state)
    // -------------------------------------------------------------------------

    [Fact]
    public void CodexJsonlParser_DeduplicatesCompactionNotices_AndPreservesResumeStateAcrossAppends()
    {
        var dir = TempDir();
        try
        {
            var file = Path.Combine(dir, "rollout-2026-12-20T10-00-00-22222222-2222-2222-2222-222222222222.jsonl");
            var part1 = string.Join("\n",
            [
                """{"timestamp":"2026-12-20T02:00:00Z","type":"session_meta","payload":{"id":"sess-cmp","cwd":"/proj/p"}}""",
                """{"timestamp":"2026-12-20T02:00:01Z","type":"turn_context","payload":{"model":"gpt-6.3-astra","effort":"high"}}""",
                """{"timestamp":"2026-12-20T02:00:02Z","type":"compacted","payload":{"message":"summary"}}""",
                """{"timestamp":"2026-12-20T02:00:03Z","type":"event_msg","payload":{"type":"context_compacted"}}""",
                """{"timestamp":"2026-12-20T02:00:04Z","type":"token_usage_record","payload":{"response_id":"r1","model":"gpt-6.3-astra","usage":{"input_tokens":200,"cached_input_tokens":50,"output_tokens":40,"total_tokens":240}}}"""
            ]) + "\n";
            File.WriteAllText(file, part1);

            var r1 = CodexJsonlParser.ParseFile(file, null);
            Assert.NotNull(r1);
            Assert.Single(r1!.Events);
            // Both `compacted` and `context_compacted` describe one compaction -> deduped to 1
            Assert.Equal(1, r1.Events[0].CompactionCount);
            Assert.Equal("high", r1.Events[0].ReasoningEffort);

            // Append second chunk and resume using previous Cursor (with ResumeState)
            var part2 = """{"timestamp":"2026-12-20T02:01:00Z","type":"token_usage_record","payload":{"response_id":"r2","usage":{"input_tokens":300,"cached_input_tokens":100,"output_tokens":50,"total_tokens":350}}}""" + "\n";
            File.AppendAllText(file, part2);

            var r2 = CodexJsonlParser.ParseFile(file, r1.NewCursor);
            Assert.NotNull(r2);
            Assert.Single(r2!.Events);
            Assert.Equal("codex:resp:r2", r2.Events[0].EventId);
            Assert.Equal("gpt-6.3-astra", r2.Events[0].ModelId);
            Assert.Equal("high", r2.Events[0].ReasoningEffort);
            Assert.Equal(0, r2.Events[0].CompactionCount);
            Assert.False(string.IsNullOrEmpty(r2.NewCursor.ResumeState));
        }
        finally { Directory.Delete(dir, true); }
    }

    // -------------------------------------------------------------------------
    // 3. Claude Code Data Sources & Adapter
    // -------------------------------------------------------------------------

    [Fact]
    public void ClaudeSources_StatusLine_UsageCache_DesktopUsage_AndMerge()
    {
        var dir = TempDir();
        try
        {
            var now = new DateTimeOffset(2026, 12, 20, 12, 0, 0, TimeSpan.Zero);
            var resetSec = now.AddHours(3).ToUnixTimeSeconds();
            var slJson = Encoding.UTF8.GetBytes($$"""
                {"rate_limits":{"five_hour":{"used_percentage":42.5,"resets_at":{{resetSec}} },"seven_day":{"used_percentage":15.0,"resets_at":{{now.AddDays(5).ToUnixTimeSeconds()}} } } }
                """);
            var line = ClaudeStatusLine.Capture(slJson, now, dir);
            Assert.Contains("5h 57.5%", line);
            var slWins = ClaudeStatusLine.Windows(now, dir);
            Assert.Equal(2, slWins.Count);
            // At +6h only the 5h window has expired; the 7d window (+5d) stays valid.
            var after6h = ClaudeStatusLine.Windows(now.AddHours(6), dir);
            Assert.Single(after6h);
            Assert.Equal("weekly", after6h[0].WindowId);
            Assert.Empty(ClaudeStatusLine.Windows(now.AddDays(6), dir)); // both expired

            // Desktop CLI session id extraction
            var desktopFile = Path.Combine(dir, "local_abc-123.json");
            File.WriteAllText(desktopFile, """{"cliSessionId":"cli-999"}""");
            Assert.Equal("cli-999", ClaudeSourceDiscovery.ParseDesktopCliSessionId(desktopFile));

            // Usage cache requires matching accountUuid
            var cacheBytes = Encoding.UTF8.GetBytes($$"""
                {
                  "oauthAccount":{"accountUuid":"acct-1","organizationUuid":"org-1"},
                  "cachedUsageUtilization":{
                    "accountUuid":"acct-1",
                    "fetchedAtMs":{{now.AddMinutes(-2).ToUnixTimeMilliseconds()}},
                    "utilization":{"five_hour":{"utilization":30,"resets_at":"{{now.AddHours(3):O}}"} }
                  }
                }
                """);
            var cacheWins = ClaudeUsageCache.Windows(cacheBytes, now);
            Assert.Single(cacheWins);
            Assert.Equal(30.0, cacheWins[0].UsedPercent!.Value, precision: 2);

            // Desktop usage history requires matching organizationUuid
            var histFile = Path.Combine(dir, "history.json");
            File.WriteAllText(histFile, $$"""
                {"version":2,"samples":[{"org":"org-1","t":{{now.AddMinutes(-1).ToUnixTimeMilliseconds()}},"u":{"fh":33} }]}
                """);
            var dWins = ClaudeDesktopUsage.Windows(histFile, cacheBytes, now);
            Assert.Single(dWins);
            Assert.Equal(33.0, dWins[0].UsedPercent!.Value, precision: 2);
            Assert.Null(dWins[0].ResetsAt);

            // Merge prefers newest reading (33% from desktop) and borrows reset time from earlier (30% from cache)!
            var merged = ClaudeQuotaMerge.Newest(cacheWins.Concat(dWins), now);
            Assert.Single(merged);
            Assert.Equal(33.0, merged[0].UsedPercent!.Value, precision: 2);
            Assert.NotNull(merged[0].ResetsAt);
        }
        finally { Directory.Delete(dir, true); }
    }

    [Fact]
    public async Task ClaudeProviderAdapter_DefaultsOff_RespectsRateLimitAndRejects401()
    {
        var dir = TempDir();
        try
        {
            using var store = new PulseSqliteStore(Path.Combine(dir, "pulse.sqlite"));
            var credFile = Path.Combine(dir, ".credentials.json");
            var now = new DateTimeOffset(2026, 12, 20, 12, 0, 0, TimeSpan.Zero);
            File.WriteAllText(credFile, $$"""
                {"claudeAiOauth":{"accessToken":"tok-abc","expiresAt":{{now.AddHours(2).ToUnixTimeMilliseconds()}} } }
                """);
            var paths = new FakePaths { ClaudeCredentialFiles = [credFile] };

            // Offline by default -> zero HTTP calls, PacesItself = true
            var httpOff = new FakeHttpClient(_ => throw new InvalidOperationException("Should not call HTTP when opt-in is off"));
            var offAdapter = new ClaudeProviderAdapter(store, paths, httpOff, () => false, statusLineDataDir: dir);
            var offRes = await offAdapter.FetchQuotaAsync(now);
            Assert.True(offRes.PacesItself);
            Assert.Empty(httpOff.Requests);

            // 429 Retry-After backoff
            var http429 = new FakeHttpClient(_ => new PulseHttpResponse(429, new Dictionary<string, string> { ["Retry-After"] = "180" }, []));
            var rlAdapter = new ClaudeProviderAdapter(store, paths, http429, () => true, statusLineDataDir: dir);
            await rlAdapter.FetchQuotaAsync(now);
            Assert.Single(http429.Requests);
            await rlAdapter.FetchQuotaAsync(now.AddSeconds(30));
            Assert.Single(http429.Requests); // still backed off!

            // 401 caches rejected token and stops retrying it
            var http401 = new FakeHttpClient(_ => new PulseHttpResponse(401, new Dictionary<string, string>(), []));
            var authAdapter = new ClaudeProviderAdapter(store, paths, http401, () => true, statusLineDataDir: dir);
            var r1 = await authAdapter.FetchQuotaAsync(now);
            Assert.Equal(ProviderHealthStatus.PermissionDenied, r1.Status);
            Assert.Single(http401.Requests);
            await authAdapter.FetchQuotaAsync(now.AddMinutes(5));
            Assert.Single(http401.Requests); // rejected token skipped!
        }
        finally { Directory.Delete(dir, true); }
    }

    // -------------------------------------------------------------------------
    // 4. Pricing 2.0 & Cost Simulation
    // -------------------------------------------------------------------------

    [Fact]
    public void PricingEngine_VariantIsolation_AndOpenRouterMissingCacheDefaultsToPrompt()
    {
        var engine = PricingEngine.LoadDefault();
        // :batch variant must NOT silently inherit base model pricing
        Assert.Null(engine.ResolveRule("gpt-6.3-astra:batch", ProviderId.Codex, DateTimeOffset.UtcNow));

        var orJson = Encoding.UTF8.GetBytes("""
            {
              "data": [
                { "id": "acme/model-x", "pricing": { "prompt": "0.000003", "completion": "0.000015" } }
              ]
            }
            """);
        var rules = PricingEngine.ParseOpenRouterModelsJson(orJson);
        Assert.Single(rules);
        Assert.Equal(3.0, rules[0].InputPerMTok, precision: 4);
        Assert.Equal(3.0, rules[0].CacheReadPerMTok, precision: 4); // missing cache defaults to prompt, NEVER 0
        Assert.Equal(3.0, rules[0].CacheWritePerMTok, precision: 4);
    }

    [Fact]
    public async Task AnalyticsEngine_CostSimulation_AndCheaperAlternative()
    {
        var dir = TempDir();
        try
        {
            using var store = new PulseSqliteStore(Path.Combine(dir, "pulse.sqlite"));
            var now = new DateTimeOffset(2026, 12, 20, 12, 0, 0, TimeSpan.Zero);
            await store.UpsertUsageEventsAsync(
            [
                new UsageEvent("sim1", ProviderId.Codex, "h", "codex_tur", "s1", null, null, "gpt-6.3-astra", now, "2026-12-20", 12, 200_000, 0, 0, 20_000, 0, 220_000),
                new UsageEvent("sim2", ProviderId.Codex, "h", "codex_tur", "s2", null, null, "gpt-6.2-sol", now, "2026-12-20", 12, 100_000, 0, 0, 10_000, 0, 110_000)
            ]);
            var analytics = new AnalyticsEngine(PricingEngine.LoadDefault());
            var sim = await analytics.SimulateAsync(store, now.AddHours(-1), now.AddHours(1), null, [], null, ["gpt-6.3-astra", "gpt-6.2-sol"], now);
            Assert.Equal(2, sim.Calls);
            Assert.Equal(2, sim.Rows.Count);
            Assert.True(sim.Rows[0].Usd <= sim.Rows[1].Usd);

            var report = await analytics.BuildReportAsync(store, now.AddHours(-1), now.AddHours(1), true, [], []);
            var alt = await analytics.CheaperAlternativeAsync(store, now.AddHours(-1), now.AddHours(1), null, [], report, now);
            if (alt.HasValue)
                Assert.True(alt.Value.OtherUsd < alt.Value.Usd);
        }
        finally { Directory.Delete(dir, true); }
    }

    // -------------------------------------------------------------------------
    // 5. Alerts 2.0 & Unusual Usage
    // -------------------------------------------------------------------------

    [Fact]
    public async Task QuotaAlertEngine_CycleRecovery_RecoveryOnlyAfterLow_AndExhaustionLeadLate()
    {
        var dir = TempDir();
        try
        {
            using var store = new PulseSqliteStore(Path.Combine(dir, "pulse.sqlite"));
            var engine = new QuotaAlertEngine();
            var t0 = new DateTimeOffset(2026, 12, 20, 10, 0, 0, TimeSpan.Zero);

            // ExhaustionLead.Late: 5h window alerts only within 1h; weekly alerts within 24h
            var w5 = new QuotaWindowSnapshot(ProviderId.Codex, "a", "codex", "Codex", "session", "5 小时", 300, 10, 90, t0.AddHours(4), null, null, null, null, null, "test", t0);
            var wWeek = w5 with { WindowId = "weekly", WindowMinutes = 10_080, ResetsAt = t0.AddDays(5) };
            Assert.False(QuotaAlertEngine.IsDue(t0.AddHours(2), w5, ExhaustionLead.Late, t0));
            Assert.True(QuotaAlertEngine.IsDue(t0.AddMinutes(45), w5, ExhaustionLead.Late, t0));
            Assert.True(QuotaAlertEngine.IsDue(t0.AddHours(20), wWeek, ExhaustionLead.Late, t0));

            // RecoveryOnlyAfterLow: drop from 30% used -> 5% used does NOT alert recovery
            var cfg = new AlertsConfig(Enabled: true, Low20Enabled: true, Low5Enabled: true, ResetRecoveryEnabled: true, PredictiveBurnRateEnabled: true, RecoveryOnlyAfterLow: true, ExhaustionLead: ExhaustionLead.Late);
            var mid = w5 with { RemainingPercent = 70, UsedPercent = 30, CapturedAt = t0 };
            Assert.Empty(await engine.EvaluateAsync([mid], cfg, true, false, store, t0));
            var midReset = mid with { RemainingPercent = 95, UsedPercent = 5, ResetsAt = t0.AddHours(10), CapturedAt = t0.AddHours(5) };
            Assert.Empty(await engine.EvaluateAsync([midReset], cfg, true, false, store, t0.AddHours(5)));

            // Low (85% used) -> resets to 2% used -> emits Recovery alert and persists in RecentAlerts
            var low = w5 with { RemainingPercent = 15, UsedPercent = 85, ResetsAt = t0.AddHours(10), CapturedAt = t0.AddHours(6) };
            var lowFired = await engine.EvaluateAsync([low], cfg, true, false, store, t0.AddHours(6));
            Assert.Contains(lowFired, a => a.Kind == "low20");

            var recovered = low with { RemainingPercent = 98, UsedPercent = 2, ResetsAt = t0.AddHours(16), CapturedAt = t0.AddHours(11) };
            var recFired = await engine.EvaluateAsync([recovered], cfg, true, false, store, t0.AddHours(11));
            Assert.Contains(recFired, a => a.Kind == "recovery");

            var recent = await store.FetchRecentAlertsAsync(10);
            Assert.True(recent.Count >= 2);
        }
        finally { Directory.Delete(dir, true); }
    }

    [Fact]
    public void UnusualUsage_RespectsThresholds()
    {
        var hours = new Dictionary<int, long>();
        for (var d = 1; d <= 8; d++)
            for (var k = 0; k < 3; k++)
                hours[d * 24 + k] = 1_000_000;
        hours[0] = 6_000_000; // 6x typical, >= 5M, >= 20 prior hours across 8 days

        Assert.NotNull(UnusualUsage.Evaluate(ProviderId.Codex, hours, UnusualUsageLevel.High));
        Assert.NotNull(UnusualUsage.Evaluate(ProviderId.Codex, hours, UnusualUsageLevel.Highest));

        hours[0] = 2_000_000; // only 2x typical (< 3x)
        Assert.Null(UnusualUsage.Evaluate(ProviderId.Codex, hours, UnusualUsageLevel.High));
    }

    // -------------------------------------------------------------------------
    // 6. Analytics, Trend, Scan, Growth, Recap, Layout, Status, Scanner, i18n
    // -------------------------------------------------------------------------

    [Fact]
    public void UsageEvent_GeneratedTokens_NoDoubleCount()
    {
        var incl = new UsageEvent("1", ProviderId.Codex, "h", "s", "s1", null, null, "m", DateTimeOffset.UtcNow, "2026-12-20", 1, 100, 0, 0, 50, 20, 150, ReasoningIncludedInOutput: true);
        var excl = incl with { ReasoningIncludedInOutput = false };
        Assert.Equal(50, incl.GeneratedTokens);
        Assert.Equal(70, excl.GeneratedTokens);
    }

    [Fact]
    public async Task Analytics_TodaySummary_Growth_SessionScan_AndRecap()
    {
        var dir = TempDir();
        try
        {
            using var store = new PulseSqliteStore(Path.Combine(dir, "pulse.sqlite"));
            var now = new DateTimeOffset(2026, 12, 20, 14, 0, 0, TimeSpan.Zero);
            var prev = now.AddDays(-7);
            var events = new List<UsageEvent>();
            for (var i = 0; i < 6; i++)
            {
                events.Add(new UsageEvent($"p{i}", ProviderId.Codex, "h", "codex_tur", "ps1", null, "/proj/a", "gpt-6.3-astra", prev.AddMinutes(i), PulseDateHelpers.ToLocalDay(prev), PulseDateHelpers.ToLocalHour(prev), 200_000, 50_000, 0, 10_000, 0, 210_000));
                events.Add(new UsageEvent($"c{i}", ProviderId.Codex, "h", "codex_tur", "cs1", null, "/proj/a", "codex-auto-review", now.AddMinutes(-30 + i), PulseDateHelpers.ToLocalDay(now), PulseDateHelpers.ToLocalHour(now), 300_000, 30_000, 0, 15_000, 0, 315_000));
            }
            events.Add(new UsageEvent("cs2-0", ProviderId.Codex, "h", "codex_tur", "cs2", null, "/proj/a", "gpt-6.3-astra", now.AddMinutes(-10), PulseDateHelpers.ToLocalDay(now), PulseDateHelpers.ToLocalHour(now), 100_000, 50_000, 0, 5_000, 0, 105_000));
            await store.UpsertUsageEventsAsync(events);

            var analytics = new AnalyticsEngine(PricingEngine.LoadDefault());
            var (todayStart, todayEnd, _) = PulseDateHelpers.DateRange(TimeRangePreset.Today, now);
            var today = await analytics.BuildTodaySummaryAsync(store, todayStart, todayEnd);
            Assert.Equal(24, today.ResolvedHourly.Count);
            Assert.NotEmpty(today.ResolvedTopModels);

            var pBefore = await analytics.BuildProfileAsync(store, prev.AddHours(-1), prev.AddHours(1), null, []);
            var pAfter = await analytics.BuildProfileAsync(store, now.AddHours(-2), now.AddHours(1), null, []);
            var growth = new GrowthAnalysis(pBefore, pAfter);
            Assert.Equal(growth.Change, growth.Effects.Sum(e => e.Tokens));

            var report = await analytics.BuildReportAsync(store, now.AddHours(-2), now.AddHours(1), true, [], []);
            var scan = new SessionScan(report.Sessions);
            Assert.True(scan.Count(SessionFlag.LowCache) > 0);
            Assert.True(scan.Count(SessionFlag.Unpriced) > 0);

            var advice = UsageAdvice.Find(report, scan, pAfter, null);
            Assert.NotEmpty(advice);

            var (ws, we) = RecapPeriod.Week.IntervalContaining(now);
            var firstDay = PulseDateHelpers.ToLocalDay(now.AddDays(-2));
            var recap = await analytics.BuildRecapAsync(store, RecapPeriod.Week, ws, we, firstDay, [], now);
            Assert.NotNull(recap);
            Assert.True(recap!.StartsLate);
            Assert.Equal(7, recap.Bars.Count);
        }
        finally { Directory.Delete(dir, true); }
    }

    [Fact]
    public void Trend_HeatScale_SeriesSlots_AndDashboardLayout()
    {
        var start = new DateTimeOffset(2026, 12, 1, 0, 0, 0, TimeSpan.Zero);
        Assert.Equal(TrendScale.Week, TrendScaleExtensions.Fitting(start, start.AddDays(180), 40));

        // Single huge spike must NOT flatten normal days to level 1
        var vals = new List<long> { 10, 20, 30, 40, 50, 60, 70, 80, 100_000 };
        var hs = new HeatScale(vals);
        Assert.True(hs.Level(80) >= 3);
        Assert.Equal(4, hs.Level(100_000));
        Assert.Equal(0, hs.Level(0));

        var slots = new SeriesSlots(["m-a", "m-b", "m-c"]);
        var assigned = slots.Assign(["m-c", "m-a", "m-b"]);
        Assert.Equal(0, assigned["m-a"]);
        Assert.Equal(1, assigned["m-b"]);
        Assert.Equal(2, assigned["m-c"]);

        var layout = DashboardLayout.Standard
            .WithItem(DashboardModule.Heatmap, isVisible: false, isHalf: true)
            .MoveOffset(DashboardModule.Growth, -1);
        var roundTrip = DashboardLayout.Parse(layout.Saved());
        Assert.False(roundTrip.Get(DashboardModule.Heatmap).IsVisible);
        Assert.NotEmpty(roundTrip.Rows());
    }

    [Fact]
    public void ServiceStatus_DeepSeekHealth_AndDiskScannerRiskLevels()
    {
        const string okPage = """<script>self.__next_f.push([1,"{\"active_changes\":[]}"])</script>""";
        var (okStatus, _) = ServiceStatusClient.DeepSeekHealth(okPage);
        Assert.Equal("operational", okStatus);

        const string incidentPage = """<script>self.__next_f.push([1,"{\"active_changes\":[{\"type\":\"incident\",\"status\":\"investigating\",\"title\":\"API slow\",\"affected_components\":[{\"status\":\"full_outage\"}]}]}"])</script>""";
        var (incStatus, incDetail) = ServiceStatusClient.DeepSeekHealth(incidentPage);
        Assert.Equal("outage", incStatus);
        Assert.Contains("API slow", incDetail);

        var dir = TempDir();
        try
        {
            var codexDir = Path.Combine(dir, ".codex");
            var sessions = Path.Combine(codexDir, "sessions");
            var archived = Path.Combine(codexDir, "archived_sessions");
            var cache = Path.Combine(codexDir, "cache");
            var geminiTmp = Path.Combine(dir, ".gemini", "tmp");
            Directory.CreateDirectory(sessions);
            Directory.CreateDirectory(archived);
            Directory.CreateDirectory(cache);
            Directory.CreateDirectory(geminiTmp);
            File.WriteAllText(Path.Combine(cache, "c.bin"), "cache");
            File.WriteAllText(Path.Combine(archived, "a.jsonl"), "{}");
            File.WriteAllText(Path.Combine(geminiTmp, "g.json"), "{}");

            var snap = LocalDiskStorageScanner.Scan(new FakePaths
            {
                CodexSessionRoots = [sessions, archived],
                GeminiCliRoots = [geminiTmp]
            });
            Assert.Contains(snap.Items, i => i.Path == archived && i.Risk == StorageCleanupRisk.ReviewFirst);
            Assert.Contains(snap.Items, i => i.Path == geminiTmp && i.Risk == StorageCleanupRisk.ReviewFirst);
            Assert.Contains(snap.Items, i => i.Path == cache && i.Risk == StorageCleanupRisk.SafeToClear);
        }
        finally { Directory.Delete(dir, true); }
    }

    [Fact]
    public void Localization_LoadsEmbeddedEnglishStrings_AndLocalizesAdaptiveCard()
    {
        try
        {
            Assert.True(PulseLocalization.LoadedEnglishEntryCount > 0);
            PulseLocalization.Select(AppLanguage.English);
            Assert.True(PulseLocalization.IsEnglish);
            Assert.NotEqual("总览", PulseLocalization.L("总览"));
            Assert.Equal("2nd 1st", PulseLocalization.Fill("%2$@ %1$@", ["1st", "2nd"]));
            Assert.Equal("1 day", PulseLocalization.Fill("%@ {1|day|days}", ["1"]));
            Assert.Equal("3 days", PulseLocalization.Fill("%@ {1|day|days}", ["3"]));

            var now = new DateTimeOffset(2026, 12, 20, 12, 0, 0, TimeSpan.Zero);
            var snap = new PulseWidgetSnapshot(
                2, now, "$", 1.0, "english", true, 1200, 650, 84.6, 0.5, 0.2, false,
                1850, 0.8, 1850, 0.8, 1850,
                [], [], [], "近 7 天", [], [], PulseWidgetHeatmap.Empty,
                Language: "en");
            var cardJson = AdaptiveCardTemplateBuilder.BuildCardJson(PulseWidgetKind.Summary, snap, "medium", now);
            using var doc = JsonDocument.Parse(cardJson);
            Assert.Equal("AdaptiveCard", doc.RootElement.GetProperty("type").GetString());
        }
        finally
        {
            PulseLocalization.Select(AppLanguage.Chinese);
        }
    }

    [Fact]
    public void Localization_TranslatesAllCoreAndUiLabelsInEnglish()
    {
        try
        {
            PulseLocalization.Select(AppLanguage.English);
            string[] keys =
            [
                "总览", "实时配额", "会话与项目", "时段与热力图", "成本与订阅", "洞察与诊断", "使用回顾",
                "监测", "分析", "自定义总览", "恢复默认", "半宽", "整行", "搜索", "最近", "费用", "缓存命中率",
                "暂无数据", "暂无符合条件的会话", "暂无实时配额数据", "暂无模型用量", "Antigravity 显示额度池",
                "托盘图标样式", "今日统计显示", "托盘符号风格", "托盘显示的 Codex 账号", "额外 Claude 日志目录",
                "锁定位置与大小", "隐藏此组件", "小尺寸", "中尺寸", "大尺寸", "打开主界面",
                "保存自定义价格", "请填写模型名称", "订阅回本对比", "成本模拟器", "性能指标", "项目习惯"
            ];
            foreach (var key in keys)
            {
                var translated = PulseLocalization.L(key);
                Assert.False(string.IsNullOrWhiteSpace(translated), $"Empty translation for {key}");
                Assert.NotEqual(key, translated);
            }
        }
        finally
        {
            PulseLocalization.Select(AppLanguage.Chinese);
        }
    }

    [Fact]
    public void TrayTooltip_AndRecapEmptyPeriod_AndLayoutBoundsAreSafe()
    {
        var now = new DateTimeOffset(2026, 12, 20, 12, 0, 0, TimeSpan.Zero);
        foreach (var density in new[] { TrayDisplayDensity.Standard, TrayDisplayDensity.Compact, TrayDisplayDensity.Minimal })
        {
            var tip = TrayTooltipFormatter.FormatMultiline("0", [], density, true, true, now);
            Assert.False(string.IsNullOrWhiteSpace(tip));
            Assert.True(tip.Length <= 127);

            var multi = TrayTooltipFormatter.FormatMultiline(
                "12.3M",
                [
                    new TrayTooltipEntry("Codex", "Work", 50, now.AddHours(2), now.AddHours(1), true, false),
                    new TrayTooltipEntry("Codex", "Personal", 15, now.AddHours(3), null, false, true)
                ],
                density, false, true, now);
            Assert.True(multi.Length <= 127);
        }

        // Empty recap returns null cleanly (no crash, no NaN)
        var (ws, we) = RecapPeriod.Week.IntervalContaining(now);
        Assert.Null(UsageRecap.Build(RecapPeriod.Week, ws, we, AnalyticsReport.Empty, now, null, now));

        // Out-of-bounds MoveOffset and duplicate/unknown saved layout entries stay valid
        var corrupted = DashboardLayout.Parse(["unknown", "summary:bad", "summary:visible:half", "summary:hidden:full"]);
        Assert.Equal(DashboardModuleExtensions.All.Length, corrupted.Items.Count);
        var moved = corrupted.MoveOffset(DashboardModule.Summary, -99).MoveOffset(DashboardModule.Summary, 999);
        Assert.Equal(DashboardModuleExtensions.All.Length, moved.Items.Count);
        Assert.NotEmpty(moved.Rows());
    }
}
