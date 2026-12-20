using System.Text.Json;
using Microsoft.Data.Sqlite;
using Pulse.Core.Abstractions;
using Pulse.Core.Domain;

namespace Pulse.Core.Parsing;

/// <summary>Claude Code, Gemini CLI, OpenCode, and Command Code parsers matching macOS AdditionalParsers.swift.</summary>
public static class ClaudeJsonlParser
{
    private static readonly byte[][] Needles = [StreamingLineScanner.Needle("\"assistant\"")];

    public static (IReadOnlyList<UsageEvent> Events, FileCursor NewCursor)? ParseFile(
        string filePath, FileCursor? previousCursor, IProviderPathResolver? resolver = null, TimeZoneInfo? tz = null)
    {
        var fi = new FileInfo(filePath);
        if (!fi.Exists) return null;
        var mtimeNs = fi.LastWriteTimeUtc.Ticks * 100L;
        if (previousCursor is not null && previousCursor.FileSize == fi.Length && previousCursor.MtimeNs == mtimeNs)
            return null;

        var sessionId = Path.GetFileNameWithoutExtension(filePath);
        var acctHash = PulseCrypto.AnonymousHash("claude-local");
        var dedup = new Dictionary<string, (UsageEvent Ev, bool IsSidechain)>(StringComparer.Ordinal);
        string? cwd = null;

        StreamingLineScanner.ScanPlainFile(filePath, 0, Needles, StreamingLineScanner.DefaultMaxLineBytes, (raw, lineNo) =>
        {
            JsonDocument doc;
            try { doc = JsonDocument.Parse(raw); }
            catch { return; }
            using (doc)
            {
                var root = doc.RootElement;
                if (CodexJsonlParser.GetString(root, "type") != "assistant") return;
                if (!root.TryGetProperty("message", out var msg) || msg.ValueKind != JsonValueKind.Object) return;
                if (!msg.TryGetProperty("usage", out var u) || u.ValueKind != JsonValueKind.Object) return;

                var rawCwd = CodexJsonlParser.GetString(root, "cwd");
                if (!string.IsNullOrEmpty(rawCwd))
                    cwd = resolver is not null ? resolver.NormalizeProjectPath(rawCwd, filePath) : rawCwd;

                var rawIn = CodexJsonlParser.GetLong(u, "input_tokens");
                var cacheRead = CodexJsonlParser.GetLong(u, "cache_read_input_tokens");
                var cwTotal = CodexJsonlParser.GetLong(u, "cache_creation_input_tokens");
                long cw5m = 0, cw1h = 0;
                if (u.TryGetProperty("cache_creation", out var cc) && cc.ValueKind == JsonValueKind.Object)
                {
                    cw5m = CodexJsonlParser.GetLong(cc, "ephemeral_5m_input_tokens");
                    cw1h = CodexJsonlParser.GetLong(cc, "ephemeral_1h_input_tokens");
                }
                var effectiveCw = Math.Max(cwTotal, cw5m + cw1h);
                var outTok = CodexJsonlParser.GetLong(u, "output_tokens");
                var inclusiveIn = rawIn + cacheRead + effectiveCw;
                var total = inclusiveIn + outTok;
                if (total <= 0) return;

                var model = CodexJsonlParser.GetString(msg, "model") ?? "claude-sonnet-5";
                var msgId = CodexJsonlParser.GetString(msg, "id") ?? $"line-{lineNo}";
                var reqId = CodexJsonlParser.GetString(root, "requestId");
                var dedupKey = string.IsNullOrEmpty(reqId) ? msgId : $"{msgId}|{reqId}";
                var isSidechain = root.TryGetProperty("isSidechain", out var sc) && sc.ValueKind == JsonValueKind.True;
                var ts = CodexJsonlParser.ParseTimestamp(root) ?? DateTimeOffset.UtcNow;

                var ev = new UsageEvent(
                    EventId: $"claude:msg:{dedupKey}",
                    Provider: ProviderId.Claude,
                    AccountHash: acctHash,
                    SourceKind: "claude_jsonl",
                    SessionId: sessionId,
                    TurnId: reqId,
                    ProjectPath: cwd,
                    ModelId: model,
                    Timestamp: ts,
                    LocalDay: PulseDateHelpers.ToLocalDay(ts, tz),
                    LocalHour: PulseDateHelpers.ToLocalHour(ts, tz),
                    InputTokens: inclusiveIn,
                    CachedInputTokens: cacheRead,
                    CacheWriteTokens: effectiveCw,
                    OutputTokens: outTok,
                    ReasoningOutputTokens: 0,
                    TotalTokens: total,
                    ReasoningIncludedInOutput: false,
                    CacheWrite1hTokens: cw1h);

                if (!dedup.TryGetValue(dedupKey, out var prev))
                    dedup[dedupKey] = (ev, isSidechain);
                else if (prev.IsSidechain && !isSidechain)
                    dedup[dedupKey] = (ev, false);
                else if (prev.IsSidechain == isSidechain && ev.TotalTokens >= prev.Ev.TotalTokens)
                    dedup[dedupKey] = (ev, isSidechain);
            }
        });

        var cursor = new FileCursor(filePath, ProviderId.Claude, 0, 0, fi.Length, fi.Length, mtimeNs, false, 0, 0, 0, 0, 0, null, cwd, acctHash, DateTimeOffset.UtcNow);
        return (dedup.Values.Select(v => v.Ev).ToList(), cursor);
    }
}

public static class GeminiCliSessionParser
{
    public static (IReadOnlyList<UsageEvent> Events, FileCursor NewCursor)? ParseFile(
        string filePath, FileCursor? previousCursor, IProviderPathResolver? resolver = null, TimeZoneInfo? tz = null)
    {
        var fi = new FileInfo(filePath);
        if (!fi.Exists) return null;
        var mtimeNs = fi.LastWriteTimeUtc.Ticks * 100L;
        if (previousCursor is not null && previousCursor.FileSize == fi.Length && previousCursor.MtimeNs == mtimeNs)
            return null;

        var projectRootFile = Path.Combine(Path.GetDirectoryName(Path.GetDirectoryName(filePath) ?? "") ?? "", ".project_root");
        string? projectPath = null;
        if (File.Exists(projectRootFile))
        {
            var raw = File.ReadAllText(projectRootFile).Trim();
            if (!string.IsNullOrEmpty(raw))
                projectPath = resolver is not null ? resolver.NormalizeProjectPath(raw, filePath) : raw;
        }

        var acctHash = PulseCrypto.AnonymousHash("geminicli-local");
        var sessionId = Path.GetFileNameWithoutExtension(filePath);
        var dedup = new Dictionary<string, UsageEvent>(StringComparer.Ordinal);

        void IngestMessage(JsonElement msg, int idx)
        {
            if (msg.ValueKind != JsonValueKind.Object) return;
            if (!msg.TryGetProperty("tokens", out var t) || t.ValueKind != JsonValueKind.Object) return;
            var rawIn = CodexJsonlParser.GetLong(t, "input");
            var cached = CodexJsonlParser.GetLong(t, "cached");
            var outTok = CodexJsonlParser.GetLong(t, "output");
            var thoughts = CodexJsonlParser.GetLong(t, "thoughts");
            var tool = CodexJsonlParser.GetLong(t, "tool");
            var totalIn = Math.Max(rawIn, cached);
            var totalOut = outTok + thoughts + tool;
            var total = totalIn + totalOut;
            if (total <= 0) return;

            var model = CodexJsonlParser.GetString(msg, "model") ?? "gemini-4-hydrogen";
            var mid = CodexJsonlParser.GetString(msg, "id") ?? $"msg-{idx}";
            var ts = CodexJsonlParser.ParseTimestamp(msg) ?? DateTimeOffset.UtcNow;
            var evId = $"geminicli:{sessionId}|{mid}";

            var ev = new UsageEvent(
                evId, ProviderId.Gemini, acctHash, "geminicli_session", sessionId, mid, projectPath,
                model, ts, PulseDateHelpers.ToLocalDay(ts, tz), PulseDateHelpers.ToLocalHour(ts, tz),
                totalIn, cached, 0, totalOut, thoughts, total, ReasoningIncludedInOutput: true);
            if (!dedup.TryGetValue(evId, out var prev) || ev.TotalTokens >= prev.TotalTokens)
                dedup[evId] = ev;
        }

        if (filePath.EndsWith(".json", StringComparison.OrdinalIgnoreCase))
        {
            try
            {
                using var doc = JsonDocument.Parse(File.ReadAllBytes(filePath));
                if (doc.RootElement.TryGetProperty("sessionId", out var sidEl) && sidEl.ValueKind == JsonValueKind.String)
                    sessionId = sidEl.GetString()!;
                if (doc.RootElement.TryGetProperty("messages", out var msgs) && msgs.ValueKind == JsonValueKind.Array)
                {
                    var i = 0;
                    foreach (var m in msgs.EnumerateArray()) IngestMessage(m, i++);
                }
            }
            catch { }
        }
        else
        {
            StreamingLineScanner.ScanPlainFile(filePath, 0, [StreamingLineScanner.Needle("tokens")], StreamingLineScanner.DefaultMaxLineBytes, (raw, lineNo) =>
            {
                try
                {
                    using var doc = JsonDocument.Parse(raw);
                    var r = doc.RootElement;
                    if (r.TryGetProperty("tokens", out _)) IngestMessage(r, (int)lineNo);
                    else if (r.TryGetProperty("$set", out var s) && s.TryGetProperty("messages", out var arr) && arr.ValueKind == JsonValueKind.Array)
                    {
                        var i = 0;
                        foreach (var m in arr.EnumerateArray()) IngestMessage(m, i++);
                    }
                }
                catch { }
            });
        }

        var cursor = new FileCursor(filePath, ProviderId.Gemini, 0, 0, fi.Length, fi.Length, mtimeNs, false, 0, 0, 0, 0, 0, null, projectPath, acctHash, DateTimeOffset.UtcNow);
        return (dedup.Values.ToList(), cursor);
    }
}

public static class OpenCodeSqliteScanner
{
    public static (IReadOnlyList<UsageEvent> Events, FileCursor NewCursor)? ScanDatabase(
        string dbPath, FileCursor? previousCursor, IProviderPathResolver pathResolver, TimeZoneInfo? tz = null)
    {
        var fi = new FileInfo(dbPath);
        if (!fi.Exists) return null;
        var wal = new FileInfo(dbPath + "-wal");
        var fingerprintSize = fi.Length + (wal.Exists ? wal.Length : 0);
        var mtimeNs = Math.Max(fi.LastWriteTimeUtc.Ticks, wal.Exists ? wal.LastWriteTimeUtc.Ticks : 0) * 100L;

        if (previousCursor is not null && previousCursor.FileSize == fingerprintSize && previousCursor.MtimeNs == mtimeNs)
            return null;

        var acctHash = PulseCrypto.AnonymousHash("opencode-local");
        var events = new List<UsageEvent>();
        try
        {
            using var lease = pathResolver.OpenSafeLocalSqliteCopy(dbPath, out var localDb);
            var csb = new SqliteConnectionStringBuilder { DataSource = localDb, Mode = SqliteOpenMode.ReadOnly, Pooling = false };
            using var conn = new SqliteConnection(csb.ToString());
            conn.Open();
            using var cmd = conn.CreateCommand();
            cmd.CommandText = """
                SELECT m.id, m.session_id, s.directory,
                       json_extract(m.data, '$.modelID'),
                       json_extract(m.data, '$.time.created'),
                       json_extract(m.data, '$.tokens.input'),
                       json_extract(m.data, '$.tokens.output'),
                       json_extract(m.data, '$.tokens.reasoning'),
                       json_extract(m.data, '$.tokens.cache.read'),
                       json_extract(m.data, '$.tokens.cache.write')
                FROM message m
                LEFT JOIN session s ON s.id = m.session_id;
                """;
            using var r = cmd.ExecuteReader();
            while (r.Read())
            {
                var msgId = r.IsDBNull(0) ? null : r.GetString(0);
                if (string.IsNullOrEmpty(msgId)) continue;
                var rawIn = r.IsDBNull(5) ? 0L : r.GetInt64(5);
                var outTok = r.IsDBNull(6) ? 0L : r.GetInt64(6);
                var reason = r.IsDBNull(7) ? 0L : r.GetInt64(7);
                var cRead = r.IsDBNull(8) ? 0L : r.GetInt64(8);
                var cWrite = r.IsDBNull(9) ? 0L : r.GetInt64(9);
                var inclusiveIn = rawIn + cRead + cWrite;
                var total = inclusiveIn + outTok + reason;
                if (total <= 0) continue;

                var sid = r.IsDBNull(1) ? "default" : r.GetString(1);
                var dir = r.IsDBNull(2) ? null : pathResolver.NormalizeProjectPath(r.GetString(2), dbPath);
                var model = r.IsDBNull(3) ? "opencode-unknown" : r.GetString(3);
                var createdMs = r.IsDBNull(4) ? DateTimeOffset.UtcNow.ToUnixTimeMilliseconds() : r.GetInt64(4);
                var ts = DateTimeOffset.FromUnixTimeMilliseconds(createdMs);

                events.Add(new UsageEvent(
                    $"opencode:{msgId}", ProviderId.OpenCode, acctHash, "opencode_sqlite", sid, msgId, dir,
                    model, ts, PulseDateHelpers.ToLocalDay(ts, tz), PulseDateHelpers.ToLocalHour(ts, tz),
                    inclusiveIn, cRead, cWrite, outTok, reason, total, ReasoningIncludedInOutput: false));
            }
        }
        catch
        {
            return null;
        }

        var cursor = new FileCursor(dbPath, ProviderId.OpenCode, 0, 0, fingerprintSize, fingerprintSize, mtimeNs, false, 0, 0, 0, 0, 0, null, null, acctHash, DateTimeOffset.UtcNow);
        return (events, cursor);
    }
}

public static class CommandCodeJsonlParser
{
    public static (IReadOnlyList<UsageEvent> Events, FileCursor NewCursor)? ParseFile(
        string filePath, FileCursor? previousCursor, IProviderPathResolver? resolver = null, TimeZoneInfo? tz = null)
    {
        var fi = new FileInfo(filePath);
        if (!fi.Exists) return null;
        var mtimeNs = fi.LastWriteTimeUtc.Ticks * 100L;
        if (previousCursor is not null && previousCursor.FileSize == fi.Length && previousCursor.MtimeNs == mtimeNs)
            return null;

        var sessionId = Path.GetFileNameWithoutExtension(filePath);
        var acctHash = PulseCrypto.AnonymousHash("commandcode-local");
        var events = new List<UsageEvent>();
        StreamingLineScanner.ScanPlainFile(filePath, 0, [StreamingLineScanner.Needle("usage")], StreamingLineScanner.DefaultMaxLineBytes, (raw, lineNo) =>
        {
            try
            {
                using var doc = JsonDocument.Parse(raw);
                var r = doc.RootElement;
                if (!r.TryGetProperty("usage", out var u) || u.ValueKind != JsonValueKind.Object) return;
                var rawIn = CodexJsonlParser.GetLong(u, "inputTokens");
                var cRead = CodexJsonlParser.GetLong(u, "cacheReadTokens");
                var cWrite = CodexJsonlParser.GetLong(u, "cacheWriteTokens");
                var outTok = CodexJsonlParser.GetLong(u, "outputTokens");
                var inclusiveIn = rawIn + cRead + cWrite;
                var total = inclusiveIn + outTok;
                if (total <= 0) return;

                var model = CodexJsonlParser.GetString(r, "model") ?? "command-code";
                var rawCwd = CodexJsonlParser.GetString(r, "cwd");
                var cwd = resolver is not null ? resolver.NormalizeProjectPath(rawCwd, filePath) : rawCwd;
                var ts = CodexJsonlParser.ParseTimestamp(r) ?? DateTimeOffset.UtcNow;
                events.Add(new UsageEvent(
                    $"cmd:{sessionId}:{lineNo}", ProviderId.CommandCode, acctHash, "commandcode_jsonl", sessionId, null, cwd,
                    model, ts, PulseDateHelpers.ToLocalDay(ts, tz), PulseDateHelpers.ToLocalHour(ts, tz),
                    inclusiveIn, cRead, cWrite, outTok, 0, total, ReasoningIncludedInOutput: false));
            }
            catch { }
        });

        var cursor = new FileCursor(filePath, ProviderId.CommandCode, 0, 0, fi.Length, fi.Length, mtimeNs, false, 0, 0, 0, 0, 0, null, null, acctHash, DateTimeOffset.UtcNow);
        return (events, cursor);
    }
}
