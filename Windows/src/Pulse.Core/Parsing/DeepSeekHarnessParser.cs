using System.Text.Json;
using Pulse.Core.Abstractions;
using Pulse.Core.Domain;
using Pulse.Core.Storage;

namespace Pulse.Core.Parsing;

/// <summary>
/// Full port of macOS DeepSeekHarnessParser.swift:
/// - Canonical session file picker per dir (highest mtime -> highest .vN -> .zstd over .jsonl)
/// - Disjoint token semantics (ReasoningIncludedInOutput = false)
/// - 3-layer replay/fork dedup: end-seed inheritedThroughLine, legacy seedLength, dsh_message_owners
/// - Extracts TTFT and generation throughput (tok/s) timings.
/// </summary>
public static class DeepSeekHarnessParser
{
    private static readonly byte[][] Needles =
    [
        StreamingLineScanner.Needle("\"session\""),
        StreamingLineScanner.Needle("session/start"),
        StreamingLineScanner.Needle("session/end-seed"),
        StreamingLineScanner.Needle("request/header"),
        StreamingLineScanner.Needle("seedLength"),
        StreamingLineScanner.Needle("assistant/message"),
        StreamingLineScanner.Needle("message/assistant"),
        StreamingLineScanner.Needle("user/message"),
        StreamingLineScanner.Needle("step/start"),
        StreamingLineScanner.Needle("usage")
    ];

    private sealed record PendingMessage(long LineIndex, long Seq, string MessageKey, UsageEvent Event);

    public static IReadOnlyList<(string SessionDir, string CanonicalFile)> DiscoverCanonicalSessions(IReadOnlyList<string> roots)
    {
        var list = new List<(string, string)>();
        foreach (var root in roots)
        {
            if (!Directory.Exists(root)) continue;
            try
            {
                foreach (var projDir in Directory.EnumerateDirectories(root))
                {
                    foreach (var sessDir in Directory.EnumerateDirectories(projDir))
                    {
                        var best = PickCanonicalFile(sessDir);
                        if (best is not null) list.Add((sessDir, best));
                    }
                }
            }
            catch { }
        }
        return list;
    }

    private static string? PickCanonicalFile(string sessDir)
    {
        var candidates = Directory.EnumerateFiles(sessDir, "session*")
            .Where(f => f.EndsWith(".jsonl", StringComparison.OrdinalIgnoreCase)
                        || f.EndsWith(".jsonl.zstd", StringComparison.OrdinalIgnoreCase)
                        || f.EndsWith(".jsonl.zst", StringComparison.OrdinalIgnoreCase))
            .Select(f =>
            {
                var fi = new FileInfo(f);
                var name = fi.Name;
                var isZst = name.EndsWith(".zstd", StringComparison.OrdinalIgnoreCase) || name.EndsWith(".zst", StringComparison.OrdinalIgnoreCase);
                var ver = 0;
                var vIdx = name.IndexOf(".v", StringComparison.OrdinalIgnoreCase);
                if (vIdx > 0)
                {
                    var end = name.IndexOf('.', vIdx + 2);
                    if (end > vIdx + 2 && int.TryParse(name[(vIdx + 2)..end], out var parsed)) ver = parsed;
                }
                return (Path: f, Mtime: fi.LastWriteTimeUtc.Ticks, Ver: ver, IsZst: isZst);
            })
            .OrderByDescending(c => c.Mtime)
            .ThenByDescending(c => c.Ver)
            .ThenByDescending(c => c.IsZst)
            .FirstOrDefault();
        return candidates.Path;
    }

    public static async Task<(IReadOnlyList<UsageEvent> Events, FileCursor NewCursor)?> ParseSessionFileAsync(
        string filePath,
        string sessionId,
        FileCursor? previousCursor,
        PulseSqliteStore store,
        IProviderPathResolver? pathResolver = null,
        TimeZoneInfo? tz = null,
        CancellationToken ct = default)
    {
        var fi = new FileInfo(filePath);
        if (!fi.Exists) return null;
        var fileSize = fi.Length;
        var mtimeNs = fi.LastWriteTimeUtc.Ticks * 100L;
        if (previousCursor is not null && previousCursor.FileSize == fileSize && previousCursor.MtimeNs == mtimeNs)
            return null;

        var isZst = filePath.EndsWith(".zstd", StringComparison.OrdinalIgnoreCase)
                    || filePath.EndsWith(".zst", StringComparison.OrdinalIgnoreCase);
        var acctHash = PulseCrypto.AnonymousHash("deepseek-dsh-local");

        long inheritedThroughLine = -1;
        long seedLength = 0;
        long? lastStepStartMs = null;
        string? cwd = null;
        string stickyModel = "deepseek-flash";
        var byMsgKey = new Dictionary<string, PendingMessage>(StringComparer.Ordinal);
        var pendingTurns = 0;

        static long? ReadTimestampMs(JsonElement root, JsonElement data)
        {
            foreach (var key in new[] { "time", "timestamp" })
            {
                if (root.TryGetProperty(key, out var el))
                {
                    if (el.ValueKind == JsonValueKind.Number && el.TryGetDouble(out var d) && double.IsFinite(d))
                        return d >= 1e11 ? (long)Math.Round(d) : (long)Math.Round(d * 1000.0);
                    if (el.ValueKind == JsonValueKind.String && PulseDateHelpers.ParseIso8601(el.GetString()) is DateTimeOffset dt)
                        return dt.ToUnixTimeMilliseconds();
                }
                if (data.TryGetProperty(key, out var del))
                {
                    if (del.ValueKind == JsonValueKind.Number && del.TryGetDouble(out var d2) && double.IsFinite(d2))
                        return d2 >= 1e11 ? (long)Math.Round(d2) : (long)Math.Round(d2 * 1000.0);
                    if (del.ValueKind == JsonValueKind.String && PulseDateHelpers.ParseIso8601(del.GetString()) is DateTimeOffset dt2)
                        return dt2.ToUnixTimeMilliseconds();
                }
            }
            return null;
        }

        static long? FirstStreamTokenTimeMs(JsonElement data)
        {
            var direct = CodexJsonlParser.GetLong(data, "firstStreamTokenTimeMs");
            if (direct > 0) return direct;
            if (!data.TryGetProperty("stream", out var stream) || stream.ValueKind != JsonValueKind.Array)
                return null;
            foreach (var chunk in stream.EnumerateArray())
            {
                if (chunk.ValueKind != JsonValueKind.Object) continue;
                var ctVal = chunk.TryGetProperty("time", out var tEl) && tEl.ValueKind == JsonValueKind.Number && tEl.TryGetDouble(out var td)
                    ? (td >= 1e11 ? (long)Math.Round(td) : (long)Math.Round(td * 1000.0))
                    : (chunk.TryGetProperty("timestamp", out var tsEl2) && tsEl2.ValueKind == JsonValueKind.Number && tsEl2.TryGetDouble(out var tsd)
                        ? (tsd >= 1e11 ? (long)Math.Round(tsd) : (long)Math.Round(tsd * 1000.0))
                        : 0L);
                if (ctVal > 0) return ctVal;
            }
            return null;
        }

        void ProcessLine(ReadOnlyMemory<byte> raw, long lineIndex)
        {
            JsonDocument doc;
            try { doc = JsonDocument.Parse(raw); }
            catch { return; }

            using (doc)
            {
                var root = doc.RootElement;
                if (root.ValueKind != JsonValueKind.Object) return;
                var type = CodexJsonlParser.GetString(root, "type") ?? "";
                var data = root.TryGetProperty("data", out var dObj) && dObj.ValueKind == JsonValueKind.Object
                    ? dObj
                    : root.TryGetProperty("payload", out var pObj) && pObj.ValueKind == JsonValueKind.Object ? pObj : root;

                var tsMs = ReadTimestampMs(root, data);
                var ts = tsMs.HasValue
                    ? DateTimeOffset.FromUnixTimeMilliseconds(tsMs.Value)
                    : CodexJsonlParser.ParseTimestamp(root);

                if (type == "session/end-seed")
                {
                    // Treat session/end-seed as inherited replay boundary unless explicitly marked false
                    if (!data.TryGetProperty("inherited", out var inh) || inh.ValueKind != JsonValueKind.False)
                        inheritedThroughLine = Math.Max(inheritedThroughLine, lineIndex);
                    return;
                }
                if (type is "session" or "session/start")
                {
                    var sl = CodexJsonlParser.GetLong(data, "seedLength");
                    if (sl > 0) seedLength = Math.Max(seedLength, sl);
                    var scwd = CodexJsonlParser.GetString(data, "cwd") ?? CodexJsonlParser.GetString(data, "projectPath");
                    if (!string.IsNullOrEmpty(scwd))
                        cwd = pathResolver is not null ? pathResolver.NormalizeProjectPath(scwd, filePath) : scwd;
                    return;
                }
                if (type == "request/header")
                {
                    var hm = CodexJsonlParser.GetString(data, "model");
                    if (!string.IsNullOrWhiteSpace(hm)) stickyModel = hm;
                    return;
                }
                if (type == "step/start")
                {
                    if (tsMs.HasValue) lastStepStartMs = tsMs.Value;
                    return;
                }

                // Inline replay guard (post-scan filter also handles session/end-seed that appears AFTER seed lines!)
                var seq = CodexJsonlParser.GetLong(root, "seq");
                if (inheritedThroughLine >= 0 && lineIndex <= inheritedThroughLine) return;
                if (seedLength > 0 && seq > 0 && seq < seedLength) return;

                if (type == "user/message")
                {
                    pendingTurns++;
                    return;
                }
                if (type is not ("assistant/message" or "message/assistant")) return;
                if (!ts.HasValue) return;

                var role = CodexJsonlParser.GetString(data, "role");
                if (!string.IsNullOrEmpty(role) && !string.Equals(role, "assistant", StringComparison.OrdinalIgnoreCase))
                    return;

                JsonElement usage;
                if (data.TryGetProperty("usage", out var u1) && u1.ValueKind == JsonValueKind.Object)
                    usage = u1;
                else if (root.TryGetProperty("usage", out var u2) && u2.ValueKind == JsonValueKind.Object)
                    usage = u2;
                else
                    return;

                var rawIn = usage.TryGetProperty("inputTokens", out _) ? CodexJsonlParser.GetLong(usage, "inputTokens") : CodexJsonlParser.GetLong(usage, "input_tokens");
                var cacheRead = usage.TryGetProperty("cacheReadTokens", out _) ? CodexJsonlParser.GetLong(usage, "cacheReadTokens") : CodexJsonlParser.GetLong(usage, "cache_read_tokens");
                var cacheWrite = usage.TryGetProperty("cacheWriteTokens", out _) ? CodexJsonlParser.GetLong(usage, "cacheWriteTokens") : CodexJsonlParser.GetLong(usage, "cache_write_tokens");
                var rawOut = usage.TryGetProperty("outputTokens", out _) ? CodexJsonlParser.GetLong(usage, "outputTokens") : CodexJsonlParser.GetLong(usage, "output_tokens");
                var reasoning = usage.TryGetProperty("reasoningTokens", out _) ? CodexJsonlParser.GetLong(usage, "reasoningTokens") : CodexJsonlParser.GetLong(usage, "reasoning_tokens");
                var inclusiveIn = rawIn + cacheRead + cacheWrite;
                var total = inclusiveIn + rawOut + reasoning;
                if (total <= 0) return;

                JsonElement messageObj = default;
                var hasMsgObj = data.TryGetProperty("message", out messageObj) && messageObj.ValueKind == JsonValueKind.Object;
                string? nestedModel = null;
                if (hasMsgObj && messageObj.TryGetProperty("source", out var srcObj) && srcObj.ValueKind == JsonValueKind.Object)
                    nestedModel = CodexJsonlParser.GetString(srcObj, "model");

                var model = nestedModel
                    ?? CodexJsonlParser.GetString(data, "model")
                    ?? CodexJsonlParser.GetString(usage, "model")
                    ?? stickyModel;
                stickyModel = model;

                var msgId = (hasMsgObj ? CodexJsonlParser.GetString(messageObj, "id") : null)
                    ?? CodexJsonlParser.GetString(data, "id")
                    ?? CodexJsonlParser.GetString(root, "id")
                    ?? $"{sessionId}:{lineIndex}";
                var msgKey = $"a:{msgId}";

                long? ttftMs = null;
                long? genMs = null;
                var firstTokMs = FirstStreamTokenTimeMs(data);
                var interrupted = data.TryGetProperty("interrupted", out var intr) && intr.ValueKind == JsonValueKind.True;
                if (!interrupted && firstTokMs.HasValue && lastStepStartMs.HasValue)
                {
                    var d = firstTokMs.Value - lastStepStartMs.Value;
                    if (d >= 0 && d <= 300_000) ttftMs = d;
                    if ((rawOut + reasoning) >= 200 && tsMs.HasValue)
                    {
                        var g = tsMs.Value - firstTokMs.Value;
                        if (g >= 1_000 && g <= 3_600_000) genMs = g;
                    }
                }

                var ev = new UsageEvent(
                    EventId: $"dsh:{msgId}",
                    Provider: ProviderId.DeepSeek,
                    AccountHash: acctHash,
                    SourceKind: "dsh_session",
                    SessionId: sessionId,
                    TurnId: msgId,
                    ProjectPath: cwd,
                    ModelId: model,
                    Timestamp: ts.Value,
                    LocalDay: PulseDateHelpers.ToLocalDay(ts.Value, tz),
                    LocalHour: PulseDateHelpers.ToLocalHour(ts.Value, tz),
                    InputTokens: inclusiveIn,
                    CachedInputTokens: cacheRead,
                    CacheWriteTokens: cacheWrite,
                    OutputTokens: rawOut,
                    ReasoningOutputTokens: reasoning,
                    TotalTokens: total,
                    ReasoningIncludedInOutput: false,
                    TurnCount: pendingTurns,
                    TtftMs: ttftMs,
                    GenerationMs: genMs);
                pendingTurns = 0;

                if (!byMsgKey.TryGetValue(msgKey, out var prev) || ev.TotalTokens >= prev.Event.TotalTokens)
                    byMsgKey[msgKey] = new PendingMessage(lineIndex, seq, msgKey, ev);
            }
        }

        if (isZst)
            StreamingLineScanner.ScanZstdFile(filePath, Needles, StreamingLineScanner.DefaultMaxLineBytes, ProcessLine);
        else
            StreamingLineScanner.ScanPlainFile(filePath, 0, Needles, StreamingLineScanner.DefaultMaxLineBytes, ProcessLine);

        // Layer 1 + Layer 2 post-scan replay guard + Layer 3 cross-fork message ownership ledger
        var owned = new List<UsageEvent>(byMsgKey.Count);
        foreach (var (msgKey, pending) in byMsgKey)
        {
            ct.ThrowIfCancellationRequested();
            if (inheritedThroughLine >= 0 && pending.LineIndex <= inheritedThroughLine) continue;
            if (seedLength > 0 && pending.Seq > 0 && pending.Seq < seedLength) continue;
            var owner = await store.ClaimDshMessageOwnerAsync(msgKey, sessionId, ct).ConfigureAwait(false);
            if (owner == sessionId) owned.Add(pending.Event);
        }

        var cursor = new FileCursor(
            filePath, ProviderId.DeepSeek, 0, 0, fileSize, fileSize, mtimeNs, false,
            0, 0, 0, 0, 0, stickyModel, cwd, acctHash, DateTimeOffset.UtcNow);
        return (owned, cursor);
    }
}
