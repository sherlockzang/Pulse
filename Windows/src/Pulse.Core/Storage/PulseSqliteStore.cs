using System.Globalization;
using System.Reflection;
using System.Text;
using System.Text.Json;
using Microsoft.Data.Sqlite;
using Pulse.Core.Abstractions;
using Pulse.Core.Aggregation;
using Pulse.Core.Alerts;
using Pulse.Core.Domain;
using Pulse.Core.Localization;

namespace Pulse.Core.Storage;

public enum DatabaseRecoveryMode
{
    None,
    RestoredBackup,
    StartedEmpty
}

/// <summary>
/// Cross-platform SQLite v6 store strictly matching Pulse macOS Contracts/schema.sql.
/// Designed for low constant RAM (1.5 MB page cache, WAL, streaming reads, non-destructive quick_check recovery).
/// </summary>
public sealed class PulseSqliteStore : IDisposable
{
    public const int TargetSchemaVersion = 6;
    public const string AlertCycleKind = "cycle";
    private readonly string _databasePath;
    private readonly SemaphoreSlim _gate = new(1, 1);
    private SqliteConnection _connection;
    private long _usageRevision;

    public string DatabasePath => _databasePath;
    public DatabaseRecoveryMode RecoveryMode { get; private set; } = DatabaseRecoveryMode.None;

    public PulseSqliteStore(string? databasePath = null)
    {
        _databasePath = databasePath ?? PulseDataPaths.DefaultDatabasePath();
        var dir = Path.GetDirectoryName(_databasePath);
        if (!string.IsNullOrEmpty(dir)) Directory.CreateDirectory(dir);

        if (File.Exists(_databasePath))
            RecoveryMode = CheckAndRecoverIfDamaged(_databasePath);

        _connection = OpenAndConfigure(_databasePath);
        InitializeOrMigrate();
    }

    private static SqliteConnection OpenAndConfigure(string path)
    {
        var csb = new SqliteConnectionStringBuilder
        {
            DataSource = path,
            Mode = SqliteOpenMode.ReadWriteCreate,
            Cache = SqliteCacheMode.Private,
            Pooling = false
        };
        var conn = new SqliteConnection(csb.ToString());
        conn.Open();
        using var cmd = conn.CreateCommand();
        cmd.CommandText = """
            PRAGMA busy_timeout = 5000;
            PRAGMA foreign_keys = ON;
            PRAGMA journal_mode = WAL;
            PRAGMA synchronous = NORMAL;
            PRAGMA cache_size = -1536;
            PRAGMA temp_store = FILE;
            PRAGMA mmap_size = 0;
            """;
        cmd.ExecuteNonQuery();
        return conn;
    }

    private static DatabaseRecoveryMode CheckAndRecoverIfDamaged(string path)
    {
        var damaged = false;
        try
        {
            using var conn = OpenAndConfigure(path);
            using var cmd = conn.CreateCommand();
            cmd.CommandText = "PRAGMA quick_check(1);";
            var res = cmd.ExecuteScalar()?.ToString();
            if (string.Equals(res, "ok", StringComparison.OrdinalIgnoreCase))
                return DatabaseRecoveryMode.None;
            damaged = true;
        }
        catch (SqliteException ex) when (ex.SqliteErrorCode is 11 /* SQLITE_CORRUPT */ or 26 /* SQLITE_NOTADB */)
        {
            damaged = true;
        }

        // Locked / busy / permission / IO errors say nothing about contents — leave the database untouched.
        if (!damaged) return DatabaseRecoveryMode.None;

        var dir = Path.GetDirectoryName(path) ?? ".";
        var stamp = DateTime.UtcNow.ToString("yyyyMMdd-HHmmss-fff", CultureInfo.InvariantCulture);
        var corruptDest = Path.Combine(dir, $"pulse-corrupt-{stamp}.sqlite");
        File.Move(path, corruptDest, true);
        foreach (var suffix in new[] { "-wal", "-shm" })
        {
            var src = path + suffix;
            if (File.Exists(src))
            {
                try { File.Move(src, corruptDest + suffix, true); } catch { }
            }
        }

        var backupDir = Path.Combine(dir, "backups");
        if (Directory.Exists(backupDir))
        {
            foreach (var candidate in new DirectoryInfo(backupDir).GetFiles("*.sqlite").OrderByDescending(f => f.LastWriteTimeUtc))
            {
                try
                {
                    using (var chk = OpenAndConfigure(candidate.FullName))
                    using (var cmd = chk.CreateCommand())
                    {
                        cmd.CommandText = "PRAGMA quick_check(1);";
                        if (!string.Equals(cmd.ExecuteScalar()?.ToString(), "ok", StringComparison.OrdinalIgnoreCase))
                            continue;
                    }
                    File.Copy(candidate.FullName, path, true);
                    return DatabaseRecoveryMode.RestoredBackup;
                }
                catch { }
            }
        }
        return DatabaseRecoveryMode.StartedEmpty;
    }

    private static string LoadSchemaSql()
    {
        var asm = Assembly.GetExecutingAssembly();
        using var s = asm.GetManifestResourceStream("Pulse.Core.Contracts.schema.sql");
        if (s is not null)
        {
            using var r = new StreamReader(s, Encoding.UTF8);
            return r.ReadToEnd();
        }
        throw new InvalidOperationException("Embedded Contracts/schema.sql resource missing.");
    }

    private void InitializeOrMigrate()
    {
        var current = ReadSchemaVersionUnlocked();
        if (current == 0)
        {
            ApplySchemaUnlocked(stripPragmas: true);
            SetMetaUnlocked("schema_version", TargetSchemaVersion.ToString(CultureInfo.InvariantCulture));
            return;
        }
        if (current < TargetSchemaVersion)
        {
            MigrateWithBackupUnlocked(current);
        }
        else
        {
            ApplySchemaUnlocked(stripPragmas: true);
            // Forward-compat: never downgrade a newer schema_version.
        }
    }

    private int ReadSchemaVersionUnlocked()
    {
        using var check = _connection.CreateCommand();
        check.CommandText = "SELECT name FROM sqlite_master WHERE type='table' AND name='schema_meta';";
        if (check.ExecuteScalar() is null) return 0;

        using var cmd = _connection.CreateCommand();
        cmd.CommandText = "SELECT value FROM schema_meta WHERE key='schema_version' LIMIT 1;";
        var raw = cmd.ExecuteScalar()?.ToString();
        return int.TryParse(raw, out var v) ? v : 1;
    }

    private void MigrateWithBackupUnlocked(int oldVersion)
    {
        var dir = Path.GetDirectoryName(_databasePath) ?? PulseDataPaths.DefaultDataDirectory();
        var backupDir = Path.Combine(dir, "backups");
        Directory.CreateDirectory(backupDir);
        var stamp = DateTime.UtcNow.ToString("yyyyMMdd-HHmmss", CultureInfo.InvariantCulture);
        var backupPath = Path.Combine(backupDir, $"pulse-v{oldVersion}-{stamp}.sqlite");
        OnlineBackupUnlocked(backupPath);
        PruneBackups(backupDir, keepLatest: 5);

        using var tx = _connection.BeginTransaction();
        if (oldVersion < 2)
        {
            ExecUnlocked(tx, """
                DELETE FROM quota_snapshots
                WHERE id NOT IN (
                    SELECT MAX(id) FROM quota_snapshots
                    GROUP BY provider_id, account_hash, pool_id, window_id, captured_at_epoch
                );
                CREATE UNIQUE INDEX IF NOT EXISTS idx_quota_unique
                    ON quota_snapshots (provider_id, account_hash, pool_id, window_id, captured_at_epoch);
                """);
        }
        if (oldVersion < 3)
        {
            TryAddColumnUnlocked(tx, "usage_events", "cache_write_1h_tokens", "INTEGER NOT NULL DEFAULT 0");
            TryAddColumnUnlocked(tx, "usage_events", "reasoning_effort", "TEXT");
            TryAddColumnUnlocked(tx, "usage_events", "service_tier", "TEXT");
            TryAddColumnUnlocked(tx, "usage_events", "compaction_count", "INTEGER NOT NULL DEFAULT 0");
            TryAddColumnUnlocked(tx, "usage_events", "turn_count", "INTEGER NOT NULL DEFAULT 0");
            TryAddColumnUnlocked(tx, "usage_events", "ttft_ms", "INTEGER");
            TryAddColumnUnlocked(tx, "usage_events", "generation_ms", "INTEGER");
            TryAddColumnUnlocked(tx, "quota_snapshots", "starts_at_epoch", "REAL");
            TryAddColumnUnlocked(tx, "quota_snapshots", "billing_kind", "TEXT");
            TryAddColumnUnlocked(tx, "quota_snapshots", "billing_used", "REAL");
            TryAddColumnUnlocked(tx, "quota_snapshots", "billing_limit", "REAL");
            TryAddColumnUnlocked(tx, "quota_snapshots", "billing_currency", "TEXT");
            TryAddColumnUnlocked(tx, "quota_snapshots", "reset_expirations_json", "TEXT");
            ExecUnlocked(tx, """
                CREATE TABLE IF NOT EXISTS dsh_message_owners (
                    message_key TEXT PRIMARY KEY,
                    owner_session_id TEXT NOT NULL
                );
                """);
        }
        if (oldVersion < 4)
        {
            // Rebuild Codex events & cursors cleanly after subagent session_id isolation & pre-TUR preservation.
            ExecUnlocked(tx, """
                DELETE FROM usage_events WHERE provider_id = 'codex';
                DELETE FROM file_cursors WHERE provider_id = 'codex';
                """);
            Interlocked.Increment(ref _usageRevision);
        }
        if (oldVersion < 5)
        {
            TryAddColumnUnlocked(tx, "file_cursors", "resume_state", "TEXT");
        }
        if (oldVersion < 6)
        {
            // Forget only Codex read positions so the next scan restores any rows lost during reread without dropping history.
            ExecUnlocked(tx, "DELETE FROM file_cursors WHERE provider_id = 'codex';");
        }
        tx.Commit();

        ApplySchemaUnlocked(stripPragmas: true);
        SetMetaUnlocked("schema_version", TargetSchemaVersion.ToString(CultureInfo.InvariantCulture));
    }

    private void TryAddColumnUnlocked(SqliteTransaction tx, string table, string col, string definition)
    {
        using var check = _connection.CreateCommand();
        check.Transaction = tx;
        check.CommandText = $"PRAGMA table_info({table});";
        using var r = check.ExecuteReader();
        while (r.Read())
        {
            if (string.Equals(r.GetString(1), col, StringComparison.OrdinalIgnoreCase)) return;
        }
        ExecUnlocked(tx, $"ALTER TABLE {table} ADD COLUMN {col} {definition};");
    }

    private void ApplySchemaUnlocked(bool stripPragmas)
    {
        var raw = LoadSchemaSql();
        var sb = new StringBuilder();
        foreach (var line in raw.Split('\n'))
        {
            var trimmed = line.TrimStart();
            if (stripPragmas && trimmed.StartsWith("PRAGMA ", StringComparison.OrdinalIgnoreCase)) continue;
            sb.AppendLine(line);
        }
        using var cmd = _connection.CreateCommand();
        cmd.CommandText = sb.ToString();
        cmd.ExecuteNonQuery();
    }

    private void ExecUnlocked(SqliteTransaction? tx, string sql)
    {
        using var cmd = _connection.CreateCommand();
        cmd.Transaction = tx;
        cmd.CommandText = sql;
        cmd.ExecuteNonQuery();
    }

    private void SetMetaUnlocked(string key, string value)
    {
        using var cmd = _connection.CreateCommand();
        cmd.CommandText = "INSERT INTO schema_meta (key, value) VALUES ($k, $v) ON CONFLICT(key) DO UPDATE SET value=excluded.value;";
        cmd.Parameters.AddWithValue("$k", key);
        cmd.Parameters.AddWithValue("$v", value);
        cmd.ExecuteNonQuery();
    }

    private void OnlineBackupUnlocked(string destinationPath)
    {
        var csb = new SqliteConnectionStringBuilder { DataSource = destinationPath, Mode = SqliteOpenMode.ReadWriteCreate, Pooling = false };
        using var dest = new SqliteConnection(csb.ToString());
        dest.Open();
        _connection.BackupDatabase(dest);
    }

    private static void PruneBackups(string backupDir, int keepLatest)
    {
        foreach (var f in new DirectoryInfo(backupDir).GetFiles("*.sqlite")
                     .OrderByDescending(x => x.LastWriteTimeUtc).Skip(keepLatest))
        {
            try { f.Delete(); } catch { }
        }
    }

    public async Task BackupToAsync(string destinationPath, CancellationToken ct = default)
    {
        await _gate.WaitAsync(ct).ConfigureAwait(false);
        try
        {
            var dir = Path.GetDirectoryName(destinationPath);
            if (!string.IsNullOrEmpty(dir)) Directory.CreateDirectory(dir);
            OnlineBackupUnlocked(destinationPath);
        }
        finally { _gate.Release(); }
    }

    public async Task<int> GetSchemaVersionAsync(CancellationToken ct = default)
    {
        await _gate.WaitAsync(ct).ConfigureAwait(false);
        try { return ReadSchemaVersionUnlocked(); }
        finally { _gate.Release(); }
    }

    public async Task<string> GetUsageCacheKeyAsync(CancellationToken ct = default)
    {
        await _gate.WaitAsync(ct).ConfigureAwait(false);
        try
        {
            using var cmd = _connection.CreateCommand();
            cmd.CommandText = "PRAGMA data_version;";
            var dv = cmd.ExecuteScalar()?.ToString() ?? "0";
            return $"{Interlocked.Read(ref _usageRevision)}:{dv}";
        }
        finally { _gate.Release(); }
    }

    public async Task ReleaseMemoryAsync(bool checkpointWal = false, CancellationToken ct = default)
    {
        await _gate.WaitAsync(ct).ConfigureAwait(false);
        try
        {
            using var cmd = _connection.CreateCommand();
            cmd.CommandText = checkpointWal ? "PRAGMA wal_checkpoint(PASSIVE); PRAGMA shrink_memory;" : "PRAGMA shrink_memory;";
            cmd.ExecuteNonQuery();
        }
        finally { _gate.Release(); }
    }

    // MARK: - Counts

    public async Task<int> EventCountAsync(CancellationToken ct = default)
    {
        await _gate.WaitAsync(ct).ConfigureAwait(false);
        try
        {
            using var cmd = _connection.CreateCommand();
            cmd.CommandText = "SELECT COUNT(*) FROM usage_events;";
            return Convert.ToInt32(cmd.ExecuteScalar(), CultureInfo.InvariantCulture);
        }
        finally { _gate.Release(); }
    }

    public async Task<int> CursorCountAsync(CancellationToken ct = default)
    {
        await _gate.WaitAsync(ct).ConfigureAwait(false);
        try
        {
            using var cmd = _connection.CreateCommand();
            cmd.CommandText = "SELECT COUNT(*) FROM file_cursors;";
            return Convert.ToInt32(cmd.ExecuteScalar(), CultureInfo.InvariantCulture);
        }
        finally { _gate.Release(); }
    }

    public async Task<int> QuotaSnapshotCountAsync(CancellationToken ct = default)
    {
        await _gate.WaitAsync(ct).ConfigureAwait(false);
        try
        {
            using var cmd = _connection.CreateCommand();
            cmd.CommandText = "SELECT COUNT(*) FROM quota_snapshots;";
            return Convert.ToInt32(cmd.ExecuteScalar(), CultureInfo.InvariantCulture);
        }
        finally { _gate.Release(); }
    }

    // MARK: - File Cursors

    private const string CursorColumnsSql = """
        file_path, provider_id, dev, ino, byte_offset, file_size, mtime_ns, has_tur,
        last_total_in, last_total_cached, last_total_out, last_total_reasoning, last_total_all,
        last_model, last_cwd, last_account_hash, resume_state, updated_at_epoch
        """;

    private static FileCursor ReadCursor(SqliteDataReader r)
    {
        var pid = ProviderIdExtensions.Parse(r.GetString(1)) ?? ProviderId.Codex;
        return new FileCursor(
            r.GetString(0), pid, r.GetInt64(2), r.GetInt64(3), r.GetInt64(4), r.GetInt64(5),
            r.GetInt64(6), r.GetInt32(7) != 0, r.GetInt64(8), r.GetInt64(9), r.GetInt64(10),
            r.GetInt64(11), r.GetInt64(12),
            r.IsDBNull(13) ? null : r.GetString(13),
            r.IsDBNull(14) ? null : r.GetString(14),
            r.IsDBNull(15) ? null : r.GetString(15),
            DateTimeOffset.FromUnixTimeSeconds((long)r.GetDouble(17)),
            r.IsDBNull(16) ? null : r.GetString(16));
    }

    public async Task<FileCursor?> FetchCursorAsync(string filePath, CancellationToken ct = default)
    {
        await _gate.WaitAsync(ct).ConfigureAwait(false);
        try
        {
            using var cmd = _connection.CreateCommand();
            cmd.CommandText = $"SELECT {CursorColumnsSql} FROM file_cursors WHERE file_path = $p LIMIT 1;";
            cmd.Parameters.AddWithValue("$p", filePath);
            using var r = cmd.ExecuteReader();
            return r.Read() ? ReadCursor(r) : null;
        }
        finally { _gate.Release(); }
    }

    public async Task<Dictionary<string, FileCursor>> FetchCursorsAsync(ProviderId provider, CancellationToken ct = default)
    {
        await _gate.WaitAsync(ct).ConfigureAwait(false);
        try
        {
            using var cmd = _connection.CreateCommand();
            cmd.CommandText = $"SELECT {CursorColumnsSql} FROM file_cursors WHERE provider_id = $p;";
            cmd.Parameters.AddWithValue("$p", provider.ToIdString());
            var outMap = new Dictionary<string, FileCursor>(StringComparer.OrdinalIgnoreCase);
            using var r = cmd.ExecuteReader();
            while (r.Read())
            {
                var c = ReadCursor(r);
                outMap[c.FilePath] = c;
            }
            return outMap;
        }
        finally { _gate.Release(); }
    }

    public async Task UpsertCursorAsync(FileCursor c, CancellationToken ct = default)
    {
        await _gate.WaitAsync(ct).ConfigureAwait(false);
        try { UpsertCursorUnlocked(null, c); }
        finally { _gate.Release(); }
    }

    private void UpsertCursorUnlocked(SqliteTransaction? tx, FileCursor c)
    {
        using var cmd = _connection.CreateCommand();
        cmd.Transaction = tx;
        cmd.CommandText = $"""
            INSERT INTO file_cursors ({CursorColumnsSql})
            VALUES ($fp,$pid,$dev,$ino,$off,$sz,$mt,$tur,$in,$ca,$out,$re,$all,$m,$cwd,$ah,$rs,$up)
            ON CONFLICT(file_path) DO UPDATE SET
                provider_id=excluded.provider_id, dev=excluded.dev, ino=excluded.ino,
                byte_offset=excluded.byte_offset, file_size=excluded.file_size, mtime_ns=excluded.mtime_ns,
                has_tur=excluded.has_tur, last_total_in=excluded.last_total_in,
                last_total_cached=excluded.last_total_cached, last_total_out=excluded.last_total_out,
                last_total_reasoning=excluded.last_total_reasoning, last_total_all=excluded.last_total_all,
                last_model=excluded.last_model, last_cwd=excluded.last_cwd,
                last_account_hash=excluded.last_account_hash, resume_state=excluded.resume_state,
                updated_at_epoch=excluded.updated_at_epoch;
            """;
        cmd.Parameters.AddWithValue("$fp", c.FilePath);
        cmd.Parameters.AddWithValue("$pid", c.Provider.ToIdString());
        cmd.Parameters.AddWithValue("$dev", c.Dev);
        cmd.Parameters.AddWithValue("$ino", c.Ino);
        cmd.Parameters.AddWithValue("$off", c.ByteOffset);
        cmd.Parameters.AddWithValue("$sz", c.FileSize);
        cmd.Parameters.AddWithValue("$mt", c.MtimeNs);
        cmd.Parameters.AddWithValue("$tur", c.HasTur ? 1 : 0);
        cmd.Parameters.AddWithValue("$in", c.LastTotalIn);
        cmd.Parameters.AddWithValue("$ca", c.LastTotalCached);
        cmd.Parameters.AddWithValue("$out", c.LastTotalOut);
        cmd.Parameters.AddWithValue("$re", c.LastTotalReasoning);
        cmd.Parameters.AddWithValue("$all", c.LastTotalAll);
        cmd.Parameters.AddWithValue("$m", (object?)c.LastModel ?? DBNull.Value);
        cmd.Parameters.AddWithValue("$cwd", (object?)c.LastCwd ?? DBNull.Value);
        cmd.Parameters.AddWithValue("$ah", (object?)c.LastAccountHash ?? DBNull.Value);
        cmd.Parameters.AddWithValue("$rs", (object?)c.ResumeState ?? DBNull.Value);
        cmd.Parameters.AddWithValue("$up", (double)c.UpdatedAt.ToUnixTimeSeconds());
        cmd.ExecuteNonQuery();
    }

    /// <summary>
    /// Stores everything parsed from one log atomically in a single transaction so usage and cursor never disagree.
    /// When restatingSessions is non-empty, replaces positional twin rows ONLY within those named sessions (v3.2.1 fix).
    /// </summary>
    public async Task IngestAsync(
        IReadOnlyList<UsageEvent> events,
        IReadOnlyList<QuotaWindowSnapshot> quotas,
        FileCursor cursor,
        IReadOnlyCollection<string>? restatingSessions = null,
        CancellationToken ct = default)
    {
        await _gate.WaitAsync(ct).ConfigureAwait(false);
        try
        {
            using var tx = _connection.BeginTransaction();
            if (restatingSessions is { Count: > 0 } && events.Count > 0)
                RemoveTwinsUnlocked(tx, events, restatingSessions);
            if (events.Count > 0)
            {
                WriteUsageEventsUnlocked(tx, events);
                Interlocked.Increment(ref _usageRevision);
            }
            if (quotas.Count > 0)
                WriteQuotaSnapshotsUnlocked(tx, quotas);
            UpsertCursorUnlocked(tx, cursor);
            tx.Commit();
        }
        finally { _gate.Release(); }
    }

    private void RemoveTwinsUnlocked(SqliteTransaction tx, IReadOnlyList<UsageEvent> events, IReadOnlyCollection<string> sessions)
    {
        using var cmd = _connection.CreateCommand();
        cmd.Transaction = tx;
        // Unary '+' keeps SQLite on the timestamp index, narrower than scanning an entire session.
        cmd.CommandText = """
            DELETE FROM usage_events
            WHERE timestamp_epoch = $ts AND provider_id = $p AND source_kind = $sk
              AND total_tokens = $tot AND input_tokens = $in AND output_tokens = $out
              AND event_id <> $eid AND +session_id = $sid;
            """;
        var pTs = cmd.Parameters.Add("$ts", SqliteType.Real);
        var pP = cmd.Parameters.Add("$p", SqliteType.Text);
        var pSk = cmd.Parameters.Add("$sk", SqliteType.Text);
        var pTot = cmd.Parameters.Add("$tot", SqliteType.Integer);
        var pIn = cmd.Parameters.Add("$in", SqliteType.Integer);
        var pOut = cmd.Parameters.Add("$out", SqliteType.Integer);
        var pEid = cmd.Parameters.Add("$eid", SqliteType.Text);
        var pSid = cmd.Parameters.Add("$sid", SqliteType.Text);

        foreach (var ev in events)
        {
            if (ev.EventId.StartsWith("codex:resp:", StringComparison.Ordinal)) continue;
            pTs.Value = ev.Timestamp.ToUnixTimeMilliseconds() / 1000.0;
            pP.Value = ev.Provider.ToIdString();
            pSk.Value = ev.SourceKind;
            pTot.Value = ev.TotalTokens;
            pIn.Value = ev.InputTokens;
            pOut.Value = ev.OutputTokens;
            pEid.Value = ev.EventId;
            foreach (var sid in sessions)
            {
                pSid.Value = sid;
                cmd.ExecuteNonQuery();
            }
        }
    }

    // MARK: - Usage Events

    public async Task UpsertUsageEventsAsync(IReadOnlyList<UsageEvent> events, CancellationToken ct = default)
    {
        if (events.Count == 0) return;
        await _gate.WaitAsync(ct).ConfigureAwait(false);
        try
        {
            using var tx = _connection.BeginTransaction();
            WriteUsageEventsUnlocked(tx, events);
            tx.Commit();
            Interlocked.Increment(ref _usageRevision);
        }
        finally { _gate.Release(); }
    }

    private void WriteUsageEventsUnlocked(SqliteTransaction tx, IReadOnlyList<UsageEvent> events)
    {
        using var cmd = _connection.CreateCommand();
        cmd.Transaction = tx;
        cmd.CommandText = """
            INSERT INTO usage_events (
                event_id, provider_id, account_hash, source_kind, session_id, turn_id, project_path,
                model_id, timestamp_epoch, local_day, local_hour, input_tokens, cached_input_tokens,
                cache_write_tokens, output_tokens, reasoning_output_tokens, total_tokens,
                reasoning_included_in_output, actual_cost_usd, is_api_billed,
                cache_write_1h_tokens, reasoning_effort, service_tier, compaction_count, turn_count,
                ttft_ms, generation_ms
            ) VALUES ($id,$pid,$ah,$sk,$sid,$tid,$pp,$mid,$ts,$day,$hr,$in,$ca,$cw,$out,$re,$tot,$ri,$cost,$api,$cw1h,$eff,$st,$cc,$tc,$ttft,$gen)
            ON CONFLICT(event_id) DO UPDATE SET
                project_path=COALESCE(excluded.project_path, usage_events.project_path),
                model_id=excluded.model_id,
                input_tokens=excluded.input_tokens,
                cached_input_tokens=excluded.cached_input_tokens,
                cache_write_tokens=excluded.cache_write_tokens,
                output_tokens=excluded.output_tokens,
                reasoning_output_tokens=excluded.reasoning_output_tokens,
                total_tokens=excluded.total_tokens,
                reasoning_included_in_output=excluded.reasoning_included_in_output,
                actual_cost_usd=COALESCE(excluded.actual_cost_usd, usage_events.actual_cost_usd),
                is_api_billed=MAX(usage_events.is_api_billed, excluded.is_api_billed),
                cache_write_1h_tokens=MAX(usage_events.cache_write_1h_tokens, excluded.cache_write_1h_tokens),
                reasoning_effort=COALESCE(excluded.reasoning_effort, usage_events.reasoning_effort),
                service_tier=COALESCE(excluded.service_tier, usage_events.service_tier),
                compaction_count=MAX(usage_events.compaction_count, excluded.compaction_count),
                turn_count=MAX(usage_events.turn_count, excluded.turn_count),
                ttft_ms=COALESCE(excluded.ttft_ms, usage_events.ttft_ms),
                generation_ms=COALESCE(excluded.generation_ms, usage_events.generation_ms);
            """;
        var pId = cmd.Parameters.Add("$id", SqliteType.Text);
        var pPid = cmd.Parameters.Add("$pid", SqliteType.Text);
        var pAh = cmd.Parameters.Add("$ah", SqliteType.Text);
        var pSk = cmd.Parameters.Add("$sk", SqliteType.Text);
        var pSid = cmd.Parameters.Add("$sid", SqliteType.Text);
        var pTid = cmd.Parameters.Add("$tid", SqliteType.Text);
        var pPp = cmd.Parameters.Add("$pp", SqliteType.Text);
        var pMid = cmd.Parameters.Add("$mid", SqliteType.Text);
        var pTs = cmd.Parameters.Add("$ts", SqliteType.Real);
        var pDay = cmd.Parameters.Add("$day", SqliteType.Text);
        var pHr = cmd.Parameters.Add("$hr", SqliteType.Integer);
        var pIn = cmd.Parameters.Add("$in", SqliteType.Integer);
        var pCa = cmd.Parameters.Add("$ca", SqliteType.Integer);
        var pCw = cmd.Parameters.Add("$cw", SqliteType.Integer);
        var pOut = cmd.Parameters.Add("$out", SqliteType.Integer);
        var pRe = cmd.Parameters.Add("$re", SqliteType.Integer);
        var pTot = cmd.Parameters.Add("$tot", SqliteType.Integer);
        var pRi = cmd.Parameters.Add("$ri", SqliteType.Integer);
        var pCost = cmd.Parameters.Add("$cost", SqliteType.Real);
        var pApi = cmd.Parameters.Add("$api", SqliteType.Integer);
        var pCw1h = cmd.Parameters.Add("$cw1h", SqliteType.Integer);
        var pEff = cmd.Parameters.Add("$eff", SqliteType.Text);
        var pSt = cmd.Parameters.Add("$st", SqliteType.Text);
        var pCc = cmd.Parameters.Add("$cc", SqliteType.Integer);
        var pTc = cmd.Parameters.Add("$tc", SqliteType.Integer);
        var pTtft = cmd.Parameters.Add("$ttft", SqliteType.Integer);
        var pGen = cmd.Parameters.Add("$gen", SqliteType.Integer);

        foreach (var ev in events)
        {
            pId.Value = ev.EventId;
            pPid.Value = ev.Provider.ToIdString();
            pAh.Value = ev.AccountHash;
            pSk.Value = ev.SourceKind;
            pSid.Value = ev.SessionId;
            pTid.Value = (object?)ev.TurnId ?? DBNull.Value;
            pPp.Value = (object?)ev.ProjectPath ?? DBNull.Value;
            pMid.Value = ev.ModelId;
            pTs.Value = ev.Timestamp.ToUnixTimeMilliseconds() / 1000.0;
            pDay.Value = ev.LocalDay;
            pHr.Value = ev.LocalHour;
            pIn.Value = ev.InputTokens;
            pCa.Value = ev.CachedInputTokens;
            pCw.Value = ev.CacheWriteTokens;
            pOut.Value = ev.OutputTokens;
            pRe.Value = ev.ReasoningOutputTokens;
            pTot.Value = ev.TotalTokens;
            pRi.Value = ev.ReasoningIncludedInOutput ? 1 : 0;
            pCost.Value = ev.ActualCostUsd.HasValue ? ev.ActualCostUsd.Value : DBNull.Value;
            pApi.Value = ev.IsApiBilled ? 1 : 0;
            pCw1h.Value = ev.CacheWrite1hTokens;
            pEff.Value = (object?)ev.ReasoningEffort ?? DBNull.Value;
            pSt.Value = (object?)ev.ServiceTier ?? DBNull.Value;
            pCc.Value = ev.CompactionCount;
            pTc.Value = ev.TurnCount;
            pTtft.Value = ev.TtftMs.HasValue ? ev.TtftMs.Value : DBNull.Value;
            pGen.Value = ev.GenerationMs.HasValue ? ev.GenerationMs.Value : DBNull.Value;
            cmd.ExecuteNonQuery();
        }
    }

    public async Task DeleteUsageEventsForSessionAsync(ProviderId provider, string sessionId, CancellationToken ct = default)
    {
        await _gate.WaitAsync(ct).ConfigureAwait(false);
        try
        {
            using var cmd = _connection.CreateCommand();
            cmd.CommandText = "DELETE FROM usage_events WHERE provider_id=$p AND session_id=$s;";
            cmd.Parameters.AddWithValue("$p", provider.ToIdString());
            cmd.Parameters.AddWithValue("$s", sessionId);
            cmd.ExecuteNonQuery();
            Interlocked.Increment(ref _usageRevision);
        }
        finally { _gate.Release(); }
    }

    public async Task StreamUsageEventsAsync(
        DateTimeOffset start,
        DateTimeOffset end,
        IReadOnlySet<ProviderId>? providers,
        Action<UsageEvent> visitor,
        CancellationToken ct = default)
    {
        await _gate.WaitAsync(ct).ConfigureAwait(false);
        try
        {
            using var cmd = _connection.CreateCommand();
            var sb = new StringBuilder("""
                SELECT event_id, provider_id, account_hash, source_kind, session_id, turn_id, project_path,
                       model_id, timestamp_epoch, local_day, local_hour, input_tokens, cached_input_tokens,
                       cache_write_tokens, output_tokens, reasoning_output_tokens, total_tokens,
                       reasoning_included_in_output, actual_cost_usd, is_api_billed,
                       cache_write_1h_tokens, reasoning_effort, service_tier, compaction_count, turn_count,
                       ttft_ms, generation_ms
                FROM usage_events
                WHERE timestamp_epoch >= $s AND timestamp_epoch < $e
                """);
            cmd.Parameters.AddWithValue("$s", start.ToUnixTimeMilliseconds() / 1000.0);
            cmd.Parameters.AddWithValue("$e", end.ToUnixTimeMilliseconds() / 1000.0);
            if (providers is { Count: > 0 })
            {
                var names = new List<string>();
                var idx = 0;
                foreach (var p in providers)
                {
                    var pname = $"$p{idx++}";
                    names.Add(pname);
                    cmd.Parameters.AddWithValue(pname, p.ToIdString());
                }
                sb.Append($" AND provider_id IN ({string.Join(",", names)})");
            }
            sb.Append(" ORDER BY timestamp_epoch ASC;");
            cmd.CommandText = sb.ToString();

            using var r = cmd.ExecuteReader();
            while (r.Read())
            {
                ct.ThrowIfCancellationRequested();
                visitor(ReadUsageEvent(r));
            }
        }
        finally { _gate.Release(); }
    }

    private static UsageEvent ReadUsageEvent(SqliteDataReader r)
    {
        var pid = ProviderIdExtensions.Parse(r.GetString(1)) ?? ProviderId.Codex;
        var epochMs = (long)Math.Round(r.GetDouble(8) * 1000.0);
        return new UsageEvent(
            EventId: r.GetString(0),
            Provider: pid,
            AccountHash: r.GetString(2),
            SourceKind: r.GetString(3),
            SessionId: r.GetString(4),
            TurnId: r.IsDBNull(5) ? null : r.GetString(5),
            ProjectPath: r.IsDBNull(6) ? null : r.GetString(6),
            ModelId: r.GetString(7),
            Timestamp: DateTimeOffset.FromUnixTimeMilliseconds(epochMs),
            LocalDay: r.GetString(9),
            LocalHour: r.GetInt32(10),
            InputTokens: r.GetInt64(11),
            CachedInputTokens: r.GetInt64(12),
            CacheWriteTokens: r.GetInt64(13),
            OutputTokens: r.GetInt64(14),
            ReasoningOutputTokens: r.GetInt64(15),
            TotalTokens: r.GetInt64(16),
            ReasoningIncludedInOutput: r.GetInt32(17) != 0,
            ActualCostUsd: r.IsDBNull(18) ? null : r.GetDouble(18),
            IsApiBilled: r.GetInt32(19) != 0,
            CacheWrite1hTokens: r.GetInt64(20),
            ReasoningEffort: r.IsDBNull(21) ? null : r.GetString(21),
            ServiceTier: r.IsDBNull(22) ? null : r.GetString(22),
            CompactionCount: r.GetInt32(23),
            TurnCount: r.GetInt32(24),
            TtftMs: r.IsDBNull(25) ? null : r.GetInt64(25),
            GenerationMs: r.IsDBNull(26) ? null : r.GetInt64(26));
    }

    // MARK: - Fast SQL Aggregations

    public async Task<IReadOnlyList<DailyHeatmapCell>> FetchDailyTotalsAsync(
        DateTimeOffset since,
        ProviderId? provider = null,
        CancellationToken ct = default)
    {
        await _gate.WaitAsync(ct).ConfigureAwait(false);
        try
        {
            using var cmd = _connection.CreateCommand();
            var sql = provider.HasValue
                ? "SELECT local_day, provider_id, SUM(total_tokens), COUNT(*) FROM usage_events WHERE timestamp_epoch >= $s AND provider_id = $p GROUP BY local_day, provider_id ORDER BY local_day ASC;"
                : "SELECT local_day, provider_id, SUM(total_tokens), COUNT(*) FROM usage_events WHERE timestamp_epoch >= $s GROUP BY local_day, provider_id ORDER BY local_day ASC;";
            cmd.CommandText = sql;
            cmd.Parameters.AddWithValue("$s", since.ToUnixTimeMilliseconds() / 1000.0);
            if (provider.HasValue) cmd.Parameters.AddWithValue("$p", provider.Value.ToIdString());

            var byDay = new SortedDictionary<string, (long Total, int Count, Dictionary<ProviderId, long> Providers)>(StringComparer.Ordinal);
            using var r = cmd.ExecuteReader();
            while (r.Read())
            {
                var day = r.GetString(0);
                var pid = ProviderIdExtensions.Parse(r.GetString(1));
                var tok = r.GetInt64(2);
                var cnt = r.GetInt32(3);
                if (!byDay.TryGetValue(day, out var entry))
                    entry = (0, 0, new Dictionary<ProviderId, long>());
                entry.Total += tok;
                entry.Count += cnt;
                if (pid.HasValue)
                    entry.Providers[pid.Value] = entry.Providers.GetValueOrDefault(pid.Value) + tok;
                byDay[day] = entry;
            }

            var scale = new HeatScale(byDay.Values.Select(v => v.Total));
            var list = new List<DailyHeatmapCell>(byDay.Count);
            foreach (var (day, entry) in byDay)
            {
                if (!DateTime.TryParseExact(day, "yyyy-MM-dd", CultureInfo.InvariantCulture, DateTimeStyles.None, out var dt))
                    continue;
                list.Add(new DailyHeatmapCell(day, new DateTimeOffset(dt, TimeZoneInfo.Local.GetUtcOffset(dt)), entry.Total, 0, entry.Count, entry.Providers, scale.Level(entry.Total)));
            }
            return list;
        }
        finally { _gate.Release(); }
    }

    public async Task<Dictionary<ProviderId, (long Tokens, int Sessions)>> FetchProviderRecentTotalsAsync(
        DateTimeOffset since, CancellationToken ct = default)
    {
        await _gate.WaitAsync(ct).ConfigureAwait(false);
        try
        {
            using var cmd = _connection.CreateCommand();
            cmd.CommandText = "SELECT provider_id, SUM(total_tokens), COUNT(DISTINCT session_id) FROM usage_events WHERE timestamp_epoch >= $s GROUP BY provider_id;";
            cmd.Parameters.AddWithValue("$s", since.ToUnixTimeMilliseconds() / 1000.0);
            var outMap = new Dictionary<ProviderId, (long, int)>();
            using var r = cmd.ExecuteReader();
            while (r.Read())
            {
                var pid = ProviderIdExtensions.Parse(r.GetString(0));
                if (pid.HasValue) outMap[pid.Value] = (r.GetInt64(1), r.GetInt32(2));
            }
            return outMap;
        }
        finally { _gate.Release(); }
    }

    public async Task<HashSet<ProviderId>> FetchProvidersWithUsageEventsAsync(CancellationToken ct = default)
    {
        await _gate.WaitAsync(ct).ConfigureAwait(false);
        try
        {
            using var cmd = _connection.CreateCommand();
            cmd.CommandText = "SELECT DISTINCT provider_id FROM usage_events;";
            var set = new HashSet<ProviderId>();
            using var r = cmd.ExecuteReader();
            while (r.Read())
            {
                var pid = ProviderIdExtensions.Parse(r.GetString(0));
                if (pid.HasValue) set.Add(pid.Value);
            }
            return set;
        }
        finally { _gate.Release(); }
    }

    public async Task<LifetimeOverviewStats> FetchLifetimeOverviewStatsAsync(DateTimeOffset? now = null, CancellationToken ct = default, TimeZoneInfo? tz = null)
    {
        await _gate.WaitAsync(ct).ConfigureAwait(false);
        try
        {
            var zone = tz ?? TimeZoneInfo.Local;
            var cur = TimeZoneInfo.ConvertTime(now ?? DateTimeOffset.Now, zone);
            var s7 = PulseDateHelpers.LocalMidnight(cur.Date.AddDays(-6), zone).ToUnixTimeMilliseconds() / 1000.0;
            var s30 = PulseDateHelpers.LocalMidnight(cur.Date.AddDays(-29), zone).ToUnixTimeMilliseconds() / 1000.0;

            long t7 = 0, t30 = 0, all = 0;
            int totalEvents = 0, totalSessions = 0, activeDays = 0;
            string? firstDay = null;
            using (var cmd = _connection.CreateCommand())
            {
                cmd.CommandText = """
                    SELECT
                        COALESCE(SUM(CASE WHEN timestamp_epoch >= $s7 THEN total_tokens ELSE 0 END), 0),
                        COALESCE(SUM(CASE WHEN timestamp_epoch >= $s30 THEN total_tokens ELSE 0 END), 0),
                        COALESCE(SUM(total_tokens), 0),
                        COUNT(*),
                        COUNT(DISTINCT provider_id || ':' || session_id)
                    FROM usage_events;
                    """;
                cmd.Parameters.AddWithValue("$s7", s7);
                cmd.Parameters.AddWithValue("$s30", s30);
                using var r = cmd.ExecuteReader();
                if (r.Read())
                {
                    t7 = r.GetInt64(0);
                    t30 = r.GetInt64(1);
                    all = r.GetInt64(2);
                    totalEvents = r.GetInt32(3);
                    totalSessions = r.GetInt32(4);
                }
            }

            // Compute active days & firstUsedDay dynamically in the active TimeZoneInfo (never stale ingestion local_day)
            using (var stampCmd = _connection.CreateCommand())
            {
                stampCmd.CommandText = "SELECT timestamp_epoch FROM usage_events ORDER BY timestamp_epoch;";
                using var sr = stampCmd.ExecuteReader();
                var nextDayBoundary = DateTimeOffset.MinValue;
                while (sr.Read())
                {
                    var dt = DateTimeOffset.FromUnixTimeMilliseconds((long)Math.Round(sr.GetDouble(0) * 1000.0));
                    if (dt < nextDayBoundary) continue;
                    var local = TimeZoneInfo.ConvertTime(dt, zone);
                    if (firstDay is null) firstDay = local.ToString("yyyy-MM-dd", CultureInfo.InvariantCulture);
                    activeDays++;
                    nextDayBoundary = PulseDateHelpers.LocalMidnight(local.Date.AddDays(1), zone);
                }
            }

            var top = new List<TopModelRank>();
            var ranking = new List<string>();
            using (var cmd = _connection.CreateCommand())
            {
                cmd.CommandText = "SELECT model_id, SUM(total_tokens) AS s FROM usage_events GROUP BY model_id ORDER BY s DESC, model_id;";
                using var r = cmd.ExecuteReader();
                while (r.Read())
                {
                    var mid = r.GetString(0);
                    ranking.Add(mid);
                    if (top.Count >= 3) continue;
                    var tok = r.GetInt64(1);
                    top.Add(new TopModelRank(mid, tok, all > 0 ? (double)tok / all : 0));
                }
            }

            return new LifetimeOverviewStats(t7, t30, all, activeDays > 0 ? all / activeDays : 0, totalEvents, totalSessions, firstDay, activeDays, top, ranking);
        }
        finally { _gate.Release(); }
    }

    // MARK: - DSH Cross-Fork Message Ownership Ledger

    public async Task<string> ClaimDshMessageOwnerAsync(string messageKey, string sessionId, CancellationToken ct = default)
    {
        await _gate.WaitAsync(ct).ConfigureAwait(false);
        try
        {
            using (var q = _connection.CreateCommand())
            {
                q.CommandText = "SELECT owner_session_id FROM dsh_message_owners WHERE message_key=$k LIMIT 1;";
                q.Parameters.AddWithValue("$k", messageKey);
                var existing = q.ExecuteScalar()?.ToString();
                if (!string.IsNullOrEmpty(existing)) return existing;
            }
            using (var ins = _connection.CreateCommand())
            {
                ins.CommandText = "INSERT OR IGNORE INTO dsh_message_owners (message_key, owner_session_id) VALUES ($k, $s);";
                ins.Parameters.AddWithValue("$k", messageKey);
                ins.Parameters.AddWithValue("$s", sessionId);
                ins.ExecuteNonQuery();
            }
            return sessionId;
        }
        finally { _gate.Release(); }
    }

    // MARK: - Quota Snapshots

    public async Task InsertQuotaSnapshotsAsync(IReadOnlyList<QuotaWindowSnapshot> snapshots, CancellationToken ct = default)
    {
        if (snapshots.Count == 0) return;
        await _gate.WaitAsync(ct).ConfigureAwait(false);
        try
        {
            using var tx = _connection.BeginTransaction();
            WriteQuotaSnapshotsUnlocked(tx, snapshots);
            tx.Commit();
        }
        finally { _gate.Release(); }
    }

    private void WriteQuotaSnapshotsUnlocked(SqliteTransaction tx, IReadOnlyList<QuotaWindowSnapshot> snapshots)
    {
        using var cmd = _connection.CreateCommand();
        cmd.Transaction = tx;
        cmd.CommandText = """
            INSERT OR REPLACE INTO quota_snapshots (
                provider_id, account_hash, pool_id, pool_name, window_id, window_label, window_minutes,
                remaining_percent, used_percent, resets_at_epoch, plan_name, credits_remaining, credits_usd,
                resets_available_count, next_reset_expiry_epoch, source_kind, captured_at_epoch,
                starts_at_epoch, billing_kind, billing_used, billing_limit, billing_currency, reset_expirations_json
            ) VALUES ($pid,$ah,$pl,$pln,$wid,$wlb,$wm,$rem,$used,$rst,$plan,$cr,$cru,$rac,$nre,$sk,$cap,$st,$bk,$bu,$bl,$bc,$rej);
            """;
        foreach (var w in snapshots)
        {
            cmd.Parameters.Clear();
            cmd.Parameters.AddWithValue("$pid", w.Provider.ToIdString());
            cmd.Parameters.AddWithValue("$ah", w.AccountHash);
            cmd.Parameters.AddWithValue("$pl", w.PoolId);
            cmd.Parameters.AddWithValue("$pln", w.PoolName);
            cmd.Parameters.AddWithValue("$wid", w.WindowId);
            cmd.Parameters.AddWithValue("$wlb", w.WindowLabel);
            cmd.Parameters.AddWithValue("$wm", w.WindowMinutes.HasValue ? w.WindowMinutes.Value : DBNull.Value);
            cmd.Parameters.AddWithValue("$rem", w.RemainingPercent.HasValue ? w.RemainingPercent.Value : DBNull.Value);
            cmd.Parameters.AddWithValue("$used", w.UsedPercent.HasValue ? w.UsedPercent.Value : DBNull.Value);
            cmd.Parameters.AddWithValue("$rst", w.ResetsAt.HasValue ? w.ResetsAt.Value.ToUnixTimeSeconds() : DBNull.Value);
            cmd.Parameters.AddWithValue("$plan", (object?)w.PlanName ?? DBNull.Value);
            cmd.Parameters.AddWithValue("$cr", w.CreditsRemaining.HasValue ? w.CreditsRemaining.Value : DBNull.Value);
            cmd.Parameters.AddWithValue("$cru", w.CreditsUsd.HasValue ? w.CreditsUsd.Value : DBNull.Value);
            cmd.Parameters.AddWithValue("$rac", w.ResetsAvailableCount.HasValue ? w.ResetsAvailableCount.Value : DBNull.Value);
            cmd.Parameters.AddWithValue("$nre", w.NextResetExpiry.HasValue ? w.NextResetExpiry.Value.ToUnixTimeSeconds() : DBNull.Value);
            cmd.Parameters.AddWithValue("$sk", w.SourceKind);
            cmd.Parameters.AddWithValue("$cap", w.CapturedAt.ToUnixTimeMilliseconds() / 1000.0);
            cmd.Parameters.AddWithValue("$st", w.StartsAt.HasValue ? w.StartsAt.Value.ToUnixTimeSeconds() : DBNull.Value);
            cmd.Parameters.AddWithValue("$bk", (object?)w.BillingKind ?? DBNull.Value);
            cmd.Parameters.AddWithValue("$bu", w.BillingUsed.HasValue ? w.BillingUsed.Value : DBNull.Value);
            cmd.Parameters.AddWithValue("$bl", w.BillingLimit.HasValue ? w.BillingLimit.Value : DBNull.Value);
            cmd.Parameters.AddWithValue("$bc", (object?)w.BillingCurrency ?? DBNull.Value);
            var rej = w.ResetExpirations is { Count: > 0 }
                ? JsonSerializer.Serialize(w.ResetExpirations.Select(d => (double)d.ToUnixTimeSeconds()).ToArray())
                : null;
            cmd.Parameters.AddWithValue("$rej", (object?)rej ?? DBNull.Value);
            cmd.ExecuteNonQuery();
        }
    }

    /// <summary>Thins redundant consecutive quota samples older than cutoff while keeping start/end of each unchanged stretch.</summary>
    public async Task<int> CompactQuotaHistoryAsync(DateTimeOffset cutoff, CancellationToken ct = default)
    {
        await _gate.WaitAsync(ct).ConfigureAwait(false);
        try
        {
            using var cmd = _connection.CreateCommand();
            cmd.CommandText = """
                DELETE FROM quota_snapshots WHERE id IN (
                    WITH samples AS (
                        SELECT id, captured_at_epoch, LEAD(id) OVER w AS next_id,
                            remaining_percent IS LAG(remaining_percent) OVER w AND used_percent IS LAG(used_percent) OVER w
                            AND credits_remaining IS LAG(credits_remaining) OVER w AND credits_usd IS LAG(credits_usd) OVER w
                            AND billing_used IS LAG(billing_used) OVER w AND billing_limit IS LAG(billing_limit) OVER w
                            AND plan_name IS LAG(plan_name) OVER w AND resets_available_count IS LAG(resets_available_count) OVER w
                            AND (resets_at_epoch IS LAG(resets_at_epoch) OVER w
                                 OR ABS(resets_at_epoch - LAG(resets_at_epoch) OVER w) <= 60
                                 OR used_percent = 0) AS repeats
                        FROM quota_snapshots
                        WINDOW w AS (PARTITION BY provider_id, account_hash, pool_id, window_id, source_kind ORDER BY captured_at_epoch)
                    )
                    SELECT s.id FROM samples s JOIN samples n ON n.id = s.next_id
                    WHERE s.repeats AND n.repeats AND s.captured_at_epoch < $cutoff
                );
                """;
            cmd.Parameters.AddWithValue("$cutoff", cutoff.ToUnixTimeMilliseconds() / 1000.0);
            return cmd.ExecuteNonQuery();
        }
        finally { _gate.Release(); }
    }

    public async Task<IReadOnlyList<QuotaWindowSnapshot>> FetchLatestQuotaSnapshotsAsync(
        ProviderId? provider = null, CancellationToken ct = default)
    {
        await _gate.WaitAsync(ct).ConfigureAwait(false);
        try
        {
            using var cmd = _connection.CreateCommand();
            var filter = provider.HasValue ? "WHERE provider_id = $p" : "";
            cmd.CommandText = $"""
                SELECT q.provider_id, q.account_hash, q.pool_id, q.pool_name, q.window_id, q.window_label, q.window_minutes,
                       q.remaining_percent, q.used_percent, q.resets_at_epoch, q.plan_name, q.credits_remaining, q.credits_usd,
                       q.resets_available_count, q.next_reset_expiry_epoch, q.source_kind, q.captured_at_epoch,
                       q.starts_at_epoch, q.billing_kind, q.billing_used, q.billing_limit, q.billing_currency, q.reset_expirations_json
                FROM quota_snapshots q
                INNER JOIN (
                    SELECT provider_id, account_hash, pool_id, window_id, MAX(captured_at_epoch) AS max_cap
                    FROM quota_snapshots {filter}
                    GROUP BY provider_id, account_hash, pool_id, window_id
                ) m ON q.provider_id=m.provider_id AND q.account_hash=m.account_hash AND q.pool_id=m.pool_id
                   AND q.window_id=m.window_id AND q.captured_at_epoch=m.max_cap
                ORDER BY q.captured_at_epoch DESC;
                """;
            if (provider.HasValue) cmd.Parameters.AddWithValue("$p", provider.Value.ToIdString());

            var raw = new List<QuotaWindowSnapshot>();
            using var r = cmd.ExecuteReader();
            while (r.Read())
                raw.Add(ReadQuotaSnapshot(r));

            // Keep most recent account per provider
            var bestAccount = new Dictionary<ProviderId, string>();
            foreach (var w in raw)
            {
                if (!bestAccount.ContainsKey(w.Provider))
                    bestAccount[w.Provider] = w.AccountHash;
            }
            return raw
                .Where(w => bestAccount.TryGetValue(w.Provider, out var acct) && w.AccountHash == acct)
                .OrderBy(w => w.Provider)
                .ThenBy(w => w.PresentationOrder)
                .ToList();
        }
        finally { _gate.Release(); }
    }

    private static QuotaWindowSnapshot ReadQuotaSnapshot(SqliteDataReader r)
    {
        var pid = ProviderIdExtensions.Parse(r.GetString(0)) ?? ProviderId.Codex;
        IReadOnlyList<DateTimeOffset>? exps = null;
        if (!r.IsDBNull(22))
        {
            try
            {
                var epochs = JsonSerializer.Deserialize<double[]>(r.GetString(22));
                if (epochs is { Length: > 0 })
                    exps = epochs.Select(e => DateTimeOffset.FromUnixTimeSeconds((long)e)).ToList();
            }
            catch { }
        }
        return new QuotaWindowSnapshot(
            Provider: pid,
            AccountHash: r.GetString(1),
            PoolId: r.GetString(2),
            PoolName: r.GetString(3),
            WindowId: r.GetString(4),
            WindowLabel: r.GetString(5),
            WindowMinutes: r.IsDBNull(6) ? null : r.GetInt32(6),
            RemainingPercent: r.IsDBNull(7) ? null : r.GetDouble(7),
            UsedPercent: r.IsDBNull(8) ? null : r.GetDouble(8),
            ResetsAt: r.IsDBNull(9) ? null : DateTimeOffset.FromUnixTimeSeconds((long)r.GetDouble(9)),
            PlanName: r.IsDBNull(10) ? null : r.GetString(10),
            CreditsRemaining: r.IsDBNull(11) ? null : r.GetDouble(11),
            CreditsUsd: r.IsDBNull(12) ? null : r.GetDouble(12),
            ResetsAvailableCount: r.IsDBNull(13) ? null : r.GetInt32(13),
            NextResetExpiry: r.IsDBNull(14) ? null : DateTimeOffset.FromUnixTimeSeconds((long)r.GetDouble(14)),
            SourceKind: r.GetString(15),
            CapturedAt: DateTimeOffset.FromUnixTimeMilliseconds((long)Math.Round(r.GetDouble(16) * 1000.0)),
            StartsAt: r.IsDBNull(17) ? null : DateTimeOffset.FromUnixTimeSeconds((long)r.GetDouble(17)),
            BillingKind: r.IsDBNull(18) ? null : r.GetString(18),
            BillingUsed: r.IsDBNull(19) ? null : r.GetDouble(19),
            BillingLimit: r.IsDBNull(20) ? null : r.GetDouble(20),
            BillingCurrency: r.IsDBNull(21) ? null : r.GetString(21),
            ResetExpirations: exps);
    }

    // MARK: - Provider Health

    public async Task UpsertHealthAsync(ProviderHealthRecord h, CancellationToken ct = default)
    {
        await _gate.WaitAsync(ct).ConfigureAwait(false);
        try
        {
            using var cmd = _connection.CreateCommand();
            cmd.CommandText = """
                INSERT INTO provider_health (
                    provider_id, status, source_label, last_attempt_epoch, last_success_epoch,
                    missed_refreshes, retry_after_epoch, error_message, diagnostics_json
                ) VALUES ($p,$st,$sl,$la,$ls,$mr,$ra,$em,$dj)
                ON CONFLICT(provider_id) DO UPDATE SET
                    status=excluded.status, source_label=excluded.source_label,
                    last_attempt_epoch=excluded.last_attempt_epoch, last_success_epoch=excluded.last_success_epoch,
                    missed_refreshes=excluded.missed_refreshes, retry_after_epoch=excluded.retry_after_epoch,
                    error_message=excluded.error_message, diagnostics_json=excluded.diagnostics_json;
                """;
            cmd.Parameters.AddWithValue("$p", h.Provider.ToIdString());
            cmd.Parameters.AddWithValue("$st", h.Status.ToIdString());
            cmd.Parameters.AddWithValue("$sl", h.SourceLabel);
            cmd.Parameters.AddWithValue("$la", h.LastAttemptAt.HasValue ? (double)h.LastAttemptAt.Value.ToUnixTimeSeconds() : DBNull.Value);
            cmd.Parameters.AddWithValue("$ls", h.LastSuccessAt.HasValue ? (double)h.LastSuccessAt.Value.ToUnixTimeSeconds() : DBNull.Value);
            cmd.Parameters.AddWithValue("$mr", h.MissedRefreshes);
            cmd.Parameters.AddWithValue("$ra", h.RetryAfter.HasValue ? (double)h.RetryAfter.Value.ToUnixTimeSeconds() : DBNull.Value);
            cmd.Parameters.AddWithValue("$em", (object?)h.ErrorMessage ?? DBNull.Value);
            cmd.Parameters.AddWithValue("$dj", (object?)h.DiagnosticsJson ?? DBNull.Value);
            cmd.ExecuteNonQuery();
        }
        finally { _gate.Release(); }
    }

    public async Task<Dictionary<ProviderId, ProviderHealthRecord>> FetchAllHealthAsync(CancellationToken ct = default)
    {
        await _gate.WaitAsync(ct).ConfigureAwait(false);
        try
        {
            using var cmd = _connection.CreateCommand();
            cmd.CommandText = "SELECT provider_id, status, source_label, last_attempt_epoch, last_success_epoch, missed_refreshes, retry_after_epoch, error_message, diagnostics_json FROM provider_health;";
            var map = new Dictionary<ProviderId, ProviderHealthRecord>();
            using var r = cmd.ExecuteReader();
            while (r.Read())
            {
                var pid = ProviderIdExtensions.Parse(r.GetString(0));
                if (!pid.HasValue) continue;
                map[pid.Value] = new ProviderHealthRecord(
                    pid.Value,
                    ProviderHealthStatusExtensions.Parse(r.GetString(1)),
                    r.GetString(2),
                    r.IsDBNull(3) ? null : DateTimeOffset.FromUnixTimeSeconds((long)r.GetDouble(3)),
                    r.IsDBNull(4) ? null : DateTimeOffset.FromUnixTimeSeconds((long)r.GetDouble(4)),
                    r.GetInt32(5),
                    r.IsDBNull(6) ? null : DateTimeOffset.FromUnixTimeSeconds((long)r.GetDouble(6)),
                    r.IsDBNull(7) ? null : r.GetString(7),
                    r.IsDBNull(8) ? null : r.GetString(8));
            }
            return map;
        }
        finally { _gate.Release(); }
    }

    // MARK: - Custom Pricing Rules

    public async Task<IReadOnlyList<CustomPricingRecord>> FetchCustomPricingRulesAsync(CancellationToken ct = default)
    {
        await _gate.WaitAsync(ct).ConfigureAwait(false);
        try
        {
            using var cmd = _connection.CreateCommand();
            cmd.CommandText = "SELECT id, provider_id, model_pattern, input_per_mtok, output_per_mtok, cache_read_per_mtok, cache_write_per_mtok, effective_date, source_note, updated_at_epoch FROM custom_pricing_rules ORDER BY updated_at_epoch DESC;";
            var list = new List<CustomPricingRecord>();
            using var r = cmd.ExecuteReader();
            while (r.Read())
            {
                list.Add(new CustomPricingRecord(
                    r.GetString(0),
                    r.IsDBNull(1) ? null : ProviderIdExtensions.Parse(r.GetString(1)),
                    r.GetString(2),
                    r.GetDouble(3), r.GetDouble(4), r.GetDouble(5), r.GetDouble(6),
                    r.GetString(7), r.GetString(8),
                    DateTimeOffset.FromUnixTimeSeconds((long)r.GetDouble(9))));
            }
            return list;
        }
        finally { _gate.Release(); }
    }

    public async Task UpsertCustomPricingRuleAsync(CustomPricingRecord rule, CancellationToken ct = default)
    {
        await _gate.WaitAsync(ct).ConfigureAwait(false);
        try
        {
            using var cmd = _connection.CreateCommand();
            cmd.CommandText = """
                INSERT INTO custom_pricing_rules (id, provider_id, model_pattern, input_per_mtok, output_per_mtok, cache_read_per_mtok, cache_write_per_mtok, effective_date, source_note, updated_at_epoch)
                VALUES ($id,$p,$mp,$in,$out,$cr,$cw,$ed,$sn,$up)
                ON CONFLICT(id) DO UPDATE SET
                    provider_id=excluded.provider_id, model_pattern=excluded.model_pattern,
                    input_per_mtok=excluded.input_per_mtok, output_per_mtok=excluded.output_per_mtok,
                    cache_read_per_mtok=excluded.cache_read_per_mtok, cache_write_per_mtok=excluded.cache_write_per_mtok,
                    effective_date=excluded.effective_date, source_note=excluded.source_note, updated_at_epoch=excluded.updated_at_epoch;
                """;
            cmd.Parameters.AddWithValue("$id", rule.Id);
            cmd.Parameters.AddWithValue("$p", rule.Provider.HasValue ? rule.Provider.Value.ToIdString() : DBNull.Value);
            cmd.Parameters.AddWithValue("$mp", rule.ModelPattern);
            cmd.Parameters.AddWithValue("$in", rule.InputPerMTok);
            cmd.Parameters.AddWithValue("$out", rule.OutputPerMTok);
            cmd.Parameters.AddWithValue("$cr", rule.CacheReadPerMTok);
            cmd.Parameters.AddWithValue("$cw", rule.CacheWritePerMTok);
            cmd.Parameters.AddWithValue("$ed", rule.EffectiveDate);
            cmd.Parameters.AddWithValue("$sn", rule.SourceNote);
            cmd.Parameters.AddWithValue("$up", (double)rule.UpdatedAt.ToUnixTimeSeconds());
            cmd.ExecuteNonQuery();
            Interlocked.Increment(ref _usageRevision);
        }
        finally { _gate.Release(); }
    }

    public async Task DeleteCustomPricingRuleAsync(string id, CancellationToken ct = default)
    {
        await _gate.WaitAsync(ct).ConfigureAwait(false);
        try
        {
            using var cmd = _connection.CreateCommand();
            cmd.CommandText = "DELETE FROM custom_pricing_rules WHERE id=$id;";
            cmd.Parameters.AddWithValue("$id", id);
            cmd.ExecuteNonQuery();
            Interlocked.Increment(ref _usageRevision);
        }
        finally { _gate.Release(); }
    }

    // MARK: - Project Groups

    public async Task<IReadOnlyList<ProjectGroup>> FetchProjectGroupsAsync(CancellationToken ct = default)
    {
        await _gate.WaitAsync(ct).ConfigureAwait(false);
        try
        {
            var pathsByGroup = new Dictionary<string, List<string>>();
            using (var pcmd = _connection.CreateCommand())
            {
                pcmd.CommandText = "SELECT group_id, directory_path FROM project_group_paths ORDER BY directory_path ASC;";
                using var r = pcmd.ExecuteReader();
                while (r.Read())
                {
                    var gid = r.GetString(0);
                    if (!pathsByGroup.TryGetValue(gid, out var list)) pathsByGroup[gid] = list = [];
                    list.Add(r.GetString(1));
                }
            }
            var groups = new List<ProjectGroup>();
            using (var gcmd = _connection.CreateCommand())
            {
                gcmd.CommandText = "SELECT id, display_name, created_at_epoch FROM project_groups ORDER BY display_name ASC;";
                using var r = gcmd.ExecuteReader();
                while (r.Read())
                {
                    var id = r.GetString(0);
                    groups.Add(new ProjectGroup(
                        id, r.GetString(1),
                        pathsByGroup.TryGetValue(id, out var ps) ? ps : [],
                        DateTimeOffset.FromUnixTimeSeconds((long)r.GetDouble(2))));
                }
            }
            return groups;
        }
        finally { _gate.Release(); }
    }

    public async Task UpsertProjectGroupAsync(ProjectGroup group, CancellationToken ct = default)
    {
        await _gate.WaitAsync(ct).ConfigureAwait(false);
        try
        {
            using var tx = _connection.BeginTransaction();
            using (var g = _connection.CreateCommand())
            {
                g.Transaction = tx;
                g.CommandText = """
                    INSERT INTO project_groups (id, display_name, created_at_epoch) VALUES ($id,$n,$c)
                    ON CONFLICT(id) DO UPDATE SET display_name=excluded.display_name;
                    """;
                g.Parameters.AddWithValue("$id", group.Id);
                g.Parameters.AddWithValue("$n", group.DisplayName);
                g.Parameters.AddWithValue("$c", (double)group.CreatedAt.ToUnixTimeSeconds());
                g.ExecuteNonQuery();
            }
            using (var d = _connection.CreateCommand())
            {
                d.Transaction = tx;
                d.CommandText = "DELETE FROM project_group_paths WHERE group_id=$id;";
                d.Parameters.AddWithValue("$id", group.Id);
                d.ExecuteNonQuery();
            }
            using (var ins = _connection.CreateCommand())
            {
                ins.Transaction = tx;
                ins.CommandText = "INSERT OR REPLACE INTO project_group_paths (group_id, directory_path) VALUES ($id, $p);";
                var pg = ins.Parameters.Add("$id", SqliteType.Text);
                var pp = ins.Parameters.Add("$p", SqliteType.Text);
                foreach (var path in group.Paths.Distinct(StringComparer.OrdinalIgnoreCase))
                {
                    pg.Value = group.Id;
                    pp.Value = path;
                    ins.ExecuteNonQuery();
                }
            }
            tx.Commit();
            Interlocked.Increment(ref _usageRevision);
        }
        finally { _gate.Release(); }
    }

    public async Task DeleteProjectGroupAsync(string id, CancellationToken ct = default)
    {
        await _gate.WaitAsync(ct).ConfigureAwait(false);
        try
        {
            using var cmd = _connection.CreateCommand();
            cmd.CommandText = "DELETE FROM project_groups WHERE id=$id;";
            cmd.Parameters.AddWithValue("$id", id);
            cmd.ExecuteNonQuery();
            Interlocked.Increment(ref _usageRevision);
        }
        finally { _gate.Release(); }
    }

    // MARK: - Subscriptions

    public async Task<IReadOnlyList<SubscriptionConfig>> FetchSubscriptionsAsync(CancellationToken ct = default)
    {
        await _gate.WaitAsync(ct).ConfigureAwait(false);
        try
        {
            using var cmd = _connection.CreateCommand();
            cmd.CommandText = "SELECT provider_id, plan_name, monthly_amount, currency, billing_day, enabled FROM subscriptions;";
            var list = new List<SubscriptionConfig>();
            using var r = cmd.ExecuteReader();
            while (r.Read())
            {
                var pid = ProviderIdExtensions.Parse(r.GetString(0));
                if (!pid.HasValue) continue;
                list.Add(new SubscriptionConfig(
                    pid.Value, r.GetString(1), r.GetDouble(2),
                    CurrencyCodeExtensions.Parse(r.GetString(3)),
                    Math.Clamp(r.GetInt32(4), 1, 31),
                    r.GetInt32(5) != 0));
            }
            return list;
        }
        finally { _gate.Release(); }
    }

    public async Task UpsertSubscriptionAsync(SubscriptionConfig sub, CancellationToken ct = default)
    {
        await _gate.WaitAsync(ct).ConfigureAwait(false);
        try
        {
            using var cmd = _connection.CreateCommand();
            cmd.CommandText = """
                INSERT INTO subscriptions (provider_id, plan_name, monthly_amount, currency, billing_day, enabled)
                VALUES ($p,$pn,$ma,$cur,$bd,$en)
                ON CONFLICT(provider_id) DO UPDATE SET
                    plan_name=excluded.plan_name, monthly_amount=excluded.monthly_amount,
                    currency=excluded.currency, billing_day=excluded.billing_day, enabled=excluded.enabled;
                """;
            cmd.Parameters.AddWithValue("$p", sub.Provider.ToIdString());
            cmd.Parameters.AddWithValue("$pn", sub.PlanName);
            cmd.Parameters.AddWithValue("$ma", sub.MonthlyAmount);
            cmd.Parameters.AddWithValue("$cur", sub.Currency.ToString());
            cmd.Parameters.AddWithValue("$bd", Math.Clamp(sub.BillingDay, 1, 31));
            cmd.Parameters.AddWithValue("$en", sub.Enabled ? 1 : 0);
            cmd.ExecuteNonQuery();
            Interlocked.Increment(ref _usageRevision);
        }
        finally { _gate.Release(); }
    }

    // MARK: - Alert Dedup & Reset Baselines

    public async Task<bool> HasAlertFiredAsync(string dedupKey, CancellationToken ct = default)
    {
        await _gate.WaitAsync(ct).ConfigureAwait(false);
        try
        {
            using var cmd = _connection.CreateCommand();
            cmd.CommandText = "SELECT 1 FROM alert_dedup WHERE dedup_key=$k LIMIT 1;";
            cmd.Parameters.AddWithValue("$k", dedupKey);
            return cmd.ExecuteScalar() is not null;
        }
        finally { _gate.Release(); }
    }

    public async Task RecordAlertFiredAsync(
        string dedupKey, ProviderId provider, string accountHash, string poolId, string windowId,
        string thresholdKind, double? windowResetEpoch, DateTimeOffset triggeredAt, CancellationToken ct = default)
    {
        await _gate.WaitAsync(ct).ConfigureAwait(false);
        try
        {
            using var cmd = _connection.CreateCommand();
            cmd.CommandText = """
                INSERT OR REPLACE INTO alert_dedup (dedup_key, provider_id, account_hash, pool_id, window_id, threshold_kind, window_reset_epoch, triggered_at_epoch)
                VALUES ($k,$p,$a,$pl,$w,$tk,$wr,$ta);
                """;
            cmd.Parameters.AddWithValue("$k", dedupKey);
            cmd.Parameters.AddWithValue("$p", provider.ToIdString());
            cmd.Parameters.AddWithValue("$a", accountHash);
            cmd.Parameters.AddWithValue("$pl", poolId);
            cmd.Parameters.AddWithValue("$w", windowId);
            cmd.Parameters.AddWithValue("$tk", thresholdKind);
            cmd.Parameters.AddWithValue("$wr", windowResetEpoch.HasValue ? windowResetEpoch.Value : DBNull.Value);
            cmd.Parameters.AddWithValue("$ta", (double)triggeredAt.ToUnixTimeSeconds());
            cmd.ExecuteNonQuery();
        }
        finally { _gate.Release(); }
    }

    public async Task<bool> HasAlertCycleAsync(QuotaWindowSnapshot window, CancellationToken ct = default)
    {
        await _gate.WaitAsync(ct).ConfigureAwait(false);
        try
        {
            using var cmd = _connection.CreateCommand();
            cmd.CommandText = $"""
                SELECT 1 FROM alert_dedup
                WHERE provider_id=$p AND account_hash=$a AND pool_id=$pl AND window_id=$w
                  AND threshold_kind='{AlertCycleKind}' LIMIT 1;
                """;
            cmd.Parameters.AddWithValue("$p", window.Provider.ToIdString());
            cmd.Parameters.AddWithValue("$a", window.AccountHash);
            cmd.Parameters.AddWithValue("$pl", window.PoolId);
            cmd.Parameters.AddWithValue("$w", window.WindowId);
            return cmd.ExecuteScalar() is not null;
        }
        finally { _gate.Release(); }
    }

    public async Task<bool> WasAlertSentAsync(string kind, QuotaWindowSnapshot window, double resetWithinSeconds, CancellationToken ct = default)
    {
        if (!window.ResetsAt.HasValue) return false;
        await _gate.WaitAsync(ct).ConfigureAwait(false);
        try
        {
            using var cmd = _connection.CreateCommand();
            cmd.CommandText = $"""
                SELECT 1 FROM alert_dedup
                WHERE provider_id=$p AND account_hash=$a AND pool_id=$pl AND window_id=$w
                  AND threshold_kind=$tk
                  AND (ABS(window_reset_epoch - $rst) < $tol OR triggered_at_epoch >= (
                      SELECT triggered_at_epoch FROM alert_dedup
                      WHERE provider_id=$p AND account_hash=$a AND pool_id=$pl AND window_id=$w
                        AND threshold_kind='{AlertCycleKind}'))
                LIMIT 1;
                """;
            cmd.Parameters.AddWithValue("$p", window.Provider.ToIdString());
            cmd.Parameters.AddWithValue("$a", window.AccountHash);
            cmd.Parameters.AddWithValue("$pl", window.PoolId);
            cmd.Parameters.AddWithValue("$w", window.WindowId);
            cmd.Parameters.AddWithValue("$tk", kind);
            cmd.Parameters.AddWithValue("$rst", (double)window.ResetsAt.Value.ToUnixTimeSeconds());
            cmd.Parameters.AddWithValue("$tol", resetWithinSeconds);
            return cmd.ExecuteScalar() is not null;
        }
        finally { _gate.Release(); }
    }

    public async Task<DateTimeOffset?> LastQuotaReadingAsync(
        QuotaWindowSnapshot window, double resetEpoch, double withinSeconds, CancellationToken ct = default)
    {
        await _gate.WaitAsync(ct).ConfigureAwait(false);
        try
        {
            using var cmd = _connection.CreateCommand();
            cmd.CommandText = """
                SELECT MAX(captured_at_epoch) FROM quota_snapshots
                WHERE provider_id=$p AND account_hash=$a AND pool_id=$pl AND window_id=$w
                  AND captured_at_epoch < $cap AND ABS(resets_at_epoch - $rst) < $tol;
                """;
            cmd.Parameters.AddWithValue("$p", window.Provider.ToIdString());
            cmd.Parameters.AddWithValue("$a", window.AccountHash);
            cmd.Parameters.AddWithValue("$pl", window.PoolId);
            cmd.Parameters.AddWithValue("$w", window.WindowId);
            cmd.Parameters.AddWithValue("$cap", window.CapturedAt.ToUnixTimeMilliseconds() / 1000.0);
            cmd.Parameters.AddWithValue("$rst", resetEpoch);
            cmd.Parameters.AddWithValue("$tol", withinSeconds);
            var obj = cmd.ExecuteScalar();
            if (obj is null || obj is DBNull) return null;
            return DateTimeOffset.FromUnixTimeMilliseconds((long)Math.Round(Convert.ToDouble(obj, CultureInfo.InvariantCulture) * 1000.0));
        }
        finally { _gate.Release(); }
    }

    public async Task<IReadOnlyList<SentAlert>> FetchRecentAlertsAsync(int limit = 20, CancellationToken ct = default)
    {
        await _gate.WaitAsync(ct).ConfigureAwait(false);
        try
        {
            using var cmd = _connection.CreateCommand();
            cmd.CommandText = $"""
                SELECT dedup_key, provider_id, threshold_kind, triggered_at_epoch
                FROM alert_dedup
                WHERE threshold_kind <> '{AlertCycleKind}'
                ORDER BY triggered_at_epoch DESC LIMIT $lim;
                """;
            cmd.Parameters.AddWithValue("$lim", Math.Max(1, limit));
            var list = new List<SentAlert>();
            using var r = cmd.ExecuteReader();
            while (r.Read())
            {
                var pid = ProviderIdExtensions.Parse(r.GetString(1));
                var kind = AlertKindExtensions.Parse(r.GetString(2));
                if (!pid.HasValue || !kind.HasValue) continue;
                list.Add(new SentAlert(r.GetString(0), pid.Value, kind.Value, DateTimeOffset.FromUnixTimeSeconds((long)r.GetDouble(3))));
            }
            return list;
        }
        finally { _gate.Release(); }
    }

    public async Task<Dictionary<ProviderId, Dictionary<int, long>>> FetchRecentHoursAsync(
        DateTimeOffset before, int days = UnusualUsage.HistoryDays, CancellationToken ct = default)
    {
        await _gate.WaitAsync(ct).ConfigureAwait(false);
        try
        {
            using var cmd = _connection.CreateCommand();
            cmd.CommandText = """
                SELECT provider_id, CAST(($now - timestamp_epoch) / 3600 AS INTEGER) AS age, SUM(total_tokens)
                FROM usage_events
                WHERE timestamp_epoch > $now - $span AND timestamp_epoch <= $now
                GROUP BY provider_id, age;
                """;
            var nowSec = before.ToUnixTimeMilliseconds() / 1000.0;
            cmd.Parameters.AddWithValue("$now", nowSec);
            cmd.Parameters.AddWithValue("$span", days * 86_400.0);
            var outMap = new Dictionary<ProviderId, Dictionary<int, long>>();
            using var r = cmd.ExecuteReader();
            while (r.Read())
            {
                var pid = ProviderIdExtensions.Parse(r.GetString(0));
                if (!pid.HasValue) continue;
                if (!outMap.TryGetValue(pid.Value, out var hrs))
                    outMap[pid.Value] = hrs = [];
                hrs[r.GetInt32(1)] = r.GetInt64(2);
            }
            return outMap;
        }
        finally { _gate.Release(); }
    }

    public async Task<ResetBaselineRecord?> FetchResetBaselineAsync(string key, CancellationToken ct = default)
    {
        await _gate.WaitAsync(ct).ConfigureAwait(false);
        try
        {
            using var cmd = _connection.CreateCommand();
            cmd.CommandText = "SELECT baseline_key, provider_id, account_hash, pool_id, window_id, last_used_percent, last_reset_epoch, last_alert_epoch FROM reset_baselines WHERE baseline_key=$k LIMIT 1;";
            cmd.Parameters.AddWithValue("$k", key);
            using var r = cmd.ExecuteReader();
            if (!r.Read()) return null;
            return new ResetBaselineRecord(
                r.GetString(0),
                ProviderIdExtensions.Parse(r.GetString(1)) ?? ProviderId.Codex,
                r.GetString(2), r.GetString(3), r.GetString(4),
                r.IsDBNull(5) ? null : r.GetDouble(5),
                r.IsDBNull(6) ? null : r.GetDouble(6),
                r.IsDBNull(7) ? null : r.GetDouble(7));
        }
        finally { _gate.Release(); }
    }

    public async Task UpsertResetBaselineAsync(ResetBaselineRecord rec, CancellationToken ct = default)
    {
        await _gate.WaitAsync(ct).ConfigureAwait(false);
        try
        {
            using var cmd = _connection.CreateCommand();
            cmd.CommandText = """
                INSERT INTO reset_baselines (baseline_key, provider_id, account_hash, pool_id, window_id, last_used_percent, last_reset_epoch, last_alert_epoch)
                VALUES ($k,$p,$a,$pl,$w,$lu,$lr,$la)
                ON CONFLICT(baseline_key) DO UPDATE SET
                    last_used_percent=excluded.last_used_percent,
                    last_reset_epoch=excluded.last_reset_epoch,
                    last_alert_epoch=excluded.last_alert_epoch;
                """;
            cmd.Parameters.AddWithValue("$k", rec.BaselineKey);
            cmd.Parameters.AddWithValue("$p", rec.Provider.ToIdString());
            cmd.Parameters.AddWithValue("$a", rec.AccountHash);
            cmd.Parameters.AddWithValue("$pl", rec.PoolId);
            cmd.Parameters.AddWithValue("$w", rec.WindowId);
            cmd.Parameters.AddWithValue("$lu", rec.LastUsedPercent.HasValue ? rec.LastUsedPercent.Value : DBNull.Value);
            cmd.Parameters.AddWithValue("$lr", rec.LastResetEpoch.HasValue ? rec.LastResetEpoch.Value : DBNull.Value);
            cmd.Parameters.AddWithValue("$la", rec.LastAlertEpoch.HasValue ? rec.LastAlertEpoch.Value : DBNull.Value);
            cmd.ExecuteNonQuery();
        }
        finally { _gate.Release(); }
    }

    // MARK: - Export (Scoped & Formula-Safe) & Clear

    public async Task<byte[]> ExportJsonAsync(
        DateTimeOffset start, DateTimeOffset end, UsageSelection? selection = null,
        IReadOnlyList<ProjectGroup>? projectGroups = null, CancellationToken ct = default)
    {
        var groups = projectGroups ?? await FetchProjectGroupsAsync(ct).ConfigureAwait(false);
        var events = new List<UsageEvent>();
        await StreamUsageEventsAsync(start, end, selection?.Provider.HasValue == true ? new HashSet<ProviderId> { selection.Provider.Value } : null, ev =>
        {
            if (MatchesSelection(ev, selection, groups))
                events.Add(ev);
        }, ct).ConfigureAwait(false);

        var isFiltered = selection?.IsFiltered == true;
        var quotas = isFiltered ? [] : await FetchLatestQuotaSnapshotsAsync(ct: ct).ConfigureAwait(false);
        var payload = new
        {
            exportedAt = DateTimeOffset.UtcNow,
            usageEvents = events,
            latestQuotas = quotas,
            projectGroups = isFiltered ? [] : groups
        };
        return JsonSerializer.SerializeToUtf8Bytes(payload, new JsonSerializerOptions { WriteIndented = true });
    }

    public async Task<byte[]> ExportCsvAsync(
        DateTimeOffset start, DateTimeOffset end, UsageSelection? selection = null,
        IReadOnlyList<ProjectGroup>? projectGroups = null, CancellationToken ct = default)
    {
        var groups = projectGroups ?? await FetchProjectGroupsAsync(ct).ConfigureAwait(false);
        var sb = new StringBuilder();
        sb.AppendLine("event_id,provider,account_hash,local_day,local_hour,model,project_path,input_tokens,cached_input_tokens,output_tokens,reasoning_output_tokens,total_tokens,actual_cost_usd,session_id,cache_write_tokens");
        await StreamUsageEventsAsync(start, end, selection?.Provider.HasValue == true ? new HashSet<ProviderId> { selection.Provider.Value } : null, ev =>
        {
            if (!MatchesSelection(ev, selection, groups)) return;
            sb.Append(CsvCell(ev.EventId)).Append(',')
              .Append(CsvCell(ev.Provider.ToIdString())).Append(',')
              .Append(CsvCell(ev.AccountHash)).Append(',')
              .Append(CsvCell(ev.LocalDay)).Append(',')
              .Append(ev.LocalHour).Append(',')
              .Append(CsvCell(ev.ModelId)).Append(',')
              .Append(CsvCell(ev.ProjectPath ?? "")).Append(',')
              .Append(ev.InputTokens).Append(',')
              .Append(ev.CachedInputTokens).Append(',')
              .Append(ev.OutputTokens).Append(',')
              .Append(ev.ReasoningOutputTokens).Append(',')
              .Append(ev.TotalTokens).Append(',')
              .Append(ev.ActualCostUsd?.ToString("G", CultureInfo.InvariantCulture) ?? "").Append(',')
              .Append(CsvCell(ev.SessionId)).Append(',')
              .Append(ev.CacheWriteTokens)
              .AppendLine();
        }, ct).ConfigureAwait(false);
        return Encoding.UTF8.GetBytes(sb.ToString());
    }

    /// <summary>
    /// Computes real consumption pace from the last 60 minutes of SQLite samples strictly isolated
    /// by (provider, account, pool, window, source_kind, reset cycle). Port of macOS v3.0 quotaPace(for:).
    /// Requires >= 3 samples, >= 10m span, >= 2 monotonic rises, max gap 20m, and recent change within 15m.
    /// </summary>
    public async Task<QuotaPace?> ComputeQuotaPaceAsync(QuotaWindowSnapshot window, CancellationToken ct = default)
    {
        if (window.Provider == ProviderId.CustomCredits) return null;
        var used = window.EffectiveUsedPercent;
        if (!window.ResetsAt.HasValue || !used.HasValue || used.Value <= 0 || used.Value >= 100) return null;
        var start = window.StartsAt ?? (window.WindowMinutes is > 0 ? window.ResetsAt.Value.AddMinutes(-window.WindowMinutes.Value) : (DateTimeOffset?)null);
        if (!start.HasValue || start.Value >= window.CapturedAt || window.ResetsAt.Value <= window.CapturedAt) return null;

        await _gate.WaitAsync(ct).ConfigureAwait(false);
        try
        {
            using var cmd = _connection.CreateCommand();
            cmd.CommandText = """
                SELECT captured_at_epoch, used_percent, resets_at_epoch, source_kind
                FROM quota_snapshots
                WHERE provider_id = $p AND account_hash = $a AND pool_id = $pool AND window_id = $w
                  AND captured_at_epoch >= $from AND captured_at_epoch < $to
                ORDER BY captured_at_epoch DESC LIMIT 240;
                """;
            var last = window.CapturedAt.ToUnixTimeMilliseconds() / 1000.0;
            var fromSec = Math.Max(start.Value.ToUnixTimeMilliseconds() / 1000.0, last - 3600.0);
            var resetSec = window.ResetsAt.Value.ToUnixTimeMilliseconds() / 1000.0;
            cmd.Parameters.AddWithValue("$p", window.Provider.ToIdString());
            cmd.Parameters.AddWithValue("$a", window.AccountHash);
            cmd.Parameters.AddWithValue("$pool", window.PoolId);
            cmd.Parameters.AddWithValue("$w", window.WindowId);
            cmd.Parameters.AddWithValue("$from", fromSec);
            cmd.Parameters.AddWithValue("$to", last);

            using var r = cmd.ExecuteReader();
            var earliest = last;
            var low = used.Value;
            var changes = 0;
            var samples = 1;
            while (r.Read())
            {
                var at = r.GetDouble(0);
                if (r.IsDBNull(1) || r.IsDBNull(2) || r.IsDBNull(3)) break;
                var prev = r.GetDouble(1);
                var ep = r.GetDouble(2);
                var src = r.GetString(3);
                if (prev > low || prev < 0 || Math.Abs(ep - resetSec) > 60.0 || src != window.SourceKind || (earliest - at) > 1200.0)
                    break;
                if (prev < low)
                {
                    if (changes == 0 && (last - earliest) > 900.0) return null;
                    changes++;
                }
                earliest = at;
                low = prev;
                samples++;
            }

            var elapsed = last - earliest;
            if (changes < 2 || elapsed < 600.0) return null;
            return new QuotaPace(window, samples, elapsed, used.Value - low);
        }
        finally { _gate.Release(); }
    }

    public static bool MatchesSelection(UsageEvent ev, UsageSelection? selection, IReadOnlyList<ProjectGroup> groups)
    {
        if (selection is null) return true;
        if (selection.Provider.HasValue && ev.Provider != selection.Provider.Value) return false;
        if (selection.Company.HasValue && ModelCompanyExtensions.Classify(ev.ModelId, ev.Provider) != selection.Company.Value) return false;
        if (!string.IsNullOrEmpty(selection.ModelId) && !string.Equals(ev.ModelId, selection.ModelId, StringComparison.OrdinalIgnoreCase)) return false;
        if (!string.IsNullOrEmpty(selection.BucketId))
        {
            var expectedDay = ev.LocalDay;
            var expectedHour = $"{ev.LocalDay} {ev.LocalHour:D2}:00";
            if (selection.BucketId != expectedDay && selection.BucketId != expectedHour)
                return false;
        }
        if (selection.SessionIds is { Count: > 0 })
        {
            if (!selection.SessionIds.Contains($"{ev.Provider.ToIdString()}:{ev.SessionId}"))
                return false;
        }
        var (projKey, projName) = ResolveProjectIdentity(ev.ProjectPath, groups);
        if (!string.IsNullOrEmpty(selection.ProjectId) && projKey != selection.ProjectId)
            return false;
        if (!string.IsNullOrWhiteSpace(selection.Query))
        {
            var q = selection.Query.Trim();
            var haystack = $"{projName} {ev.ProjectPath ?? ""} {ev.ModelId}";
            if (!haystack.Contains(q, StringComparison.OrdinalIgnoreCase))
                return false;
        }
        return true;
    }

    public static (string Key, string DisplayName) ResolveProjectIdentity(string? projectPath, IReadOnlyList<ProjectGroup> groups)
    {
        if (string.IsNullOrWhiteSpace(projectPath))
            return ("__unclassified__", "未归类用量");
        var norm = projectPath.TrimEnd('/', '\\');
        foreach (var g in groups)
        {
            foreach (var p in g.Paths)
            {
                var gp = p.TrimEnd('/', '\\');
                if (string.Equals(norm, gp, StringComparison.OrdinalIgnoreCase)
                    || norm.StartsWith(gp + "\\", StringComparison.OrdinalIgnoreCase)
                    || norm.StartsWith(gp + "/", StringComparison.OrdinalIgnoreCase))
                {
                    return ($"group:{g.Id}", g.DisplayName);
                }
            }
        }
        var leaf = Path.GetFileName(norm.Replace('\\', '/'));
        return ($"path:{norm}", string.IsNullOrEmpty(leaf) ? norm : leaf);
    }

    public static string CsvCell(string raw)
    {
        var value = raw;
        if (value.Length > 0 && (value[0] == '=' || value[0] == '+' || value[0] == '-' || value[0] == '@'))
            value = "'" + value;
        if (value.Contains(',') || value.Contains('"') || value.Contains('\n') || value.Contains('\r'))
            return "\"" + value.Replace("\"", "\"\"") + "\"";
        return value;
    }

    public async Task ClearAllPulseDataAsync(CancellationToken ct = default)
    {
        await _gate.WaitAsync(ct).ConfigureAwait(false);
        try
        {
            using var tx = _connection.BeginTransaction();
            ExecUnlocked(tx, """
                DELETE FROM quota_snapshots;
                DELETE FROM provider_health;
                DELETE FROM usage_events;
                DELETE FROM file_cursors;
                DELETE FROM custom_pricing_rules;
                DELETE FROM project_group_paths;
                DELETE FROM project_groups;
                DELETE FROM subscriptions;
                DELETE FROM alert_dedup;
                DELETE FROM reset_baselines;
                DELETE FROM dsh_message_owners;
                """);
            tx.Commit();
            Interlocked.Increment(ref _usageRevision);
        }
        finally { _gate.Release(); }
    }

    public void Dispose()
    {
        _gate.Wait();
        try { _connection.Dispose(); }
        finally
        {
            _gate.Release();
            _gate.Dispose();
        }
    }
}
