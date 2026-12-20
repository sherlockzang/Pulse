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
        StreamingLineScanner.Needle("session/end-seed"),
        StreamingLineScanner.Needle("seedLength"),
        StreamingLineScanner.Needle("assistant/message"),
        StreamingLineScanner.Needle("user/message"),
        StreamingLineScanner.Needle("step/start"),
        StreamingLineScanner.Needle("usage")
    ];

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
        var byMsgKey = new Dictionary<string, UsageEvent>(StringComparer.Ordinal);
        var pendingTurns = 0;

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
                var tsMs = root.TryGetProperty("timestamp", out var tsEl) && tsEl.ValueKind == JsonValueKind.Number
                    ? tsEl.GetInt64()
                    : (long?)null;
                var ts = tsMs.HasValue
                    ? DateTimeOffset.FromUnixTimeMilliseconds(tsMs.Value)
                    : (CodexJsonlParser.ParseTimestamp(root) ?? DateTimeOffset.UtcNow);

                var data = root.TryGetProperty("data", out var dObj) && dObj.ValueKind == JsonValueKind.Object ? dObj : root;

                if (type == "session/end-seed")
                {
                    if (data.TryGetProperty("inherited", out var inh) && inh.ValueKind == JsonValueKind.True)
                        inheritedThroughLine = lineIndex;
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
                if (type == "step/start")
                {
                    if (tsMs.HasValue) lastStepStartMs = tsMs.Value;
                    return;
                }

                // Enforce replay guards
                if (inheritedThroughLine >= 0 && lineIndex <= inheritedThroughLine) return;
                var seq = CodexJsonlParser.GetLong(root, "seq");
                if (seedLength > 0 && seq > 0 && seq < seedLength) return;

                if (type == "user/message")
                {
                    pendingTurns++;
                    return;
                }
                if (type != "assistant/message") return;

                var role = CodexJsonlParser.GetString(data, "role");
                if (!string.IsNullOrEmpty(role) && !string.Equals(role, "assistant", StringComparison.OrdinalIgnoreCase))
                    return;

                if (!data.TryGetProperty("usage", out var usage) || usage.ValueKind != JsonValueKind.Object) return;
                var rawIn = CodexJsonlParser.GetLong(usage, "inputTokens");
                var cacheRead = CodexJsonlParser.GetLong(usage, "cacheReadTokens");
                var cacheWrite = CodexJsonlParser.GetLong(usage, "cacheWriteTokens");
                var rawOut = CodexJsonlParser.GetLong(usage, "outputTokens");
                var reasoning = CodexJsonlParser.GetLong(usage, "reasoningTokens");
                var inclusiveIn = rawIn + cacheRead + cacheWrite;
                var total = inclusiveIn + rawOut + reasoning;
                if (total <= 0) return;

                var model = CodexJsonlParser.GetString(data, "model") ?? CodexJsonlParser.GetString(usage, "model") ?? stickyModel;
                stickyModel = model;
                var msgId = CodexJsonlParser.GetString(data, "id") ?? CodexJsonlParser.GetString(root, "id") ?? $"line-{lineIndex}";
                var msgKey = $"a:{msgId}";

                long? ttftMs = null;
                long? genMs = null;
                var firstTokMs = CodexJsonlParser.GetLong(data, "firstStreamTokenTimeMs");
                var interrupted = data.TryGetProperty("interrupted", out var intr) && intr.ValueKind == JsonValueKind.True;
                if (firstTokMs > 0 && lastStepStartMs.HasValue)
                {
                    var d = firstTokMs - lastStepStartMs.Value;
                    if (d >= 0 && d <= 300_000) ttftMs = d;
                    if (!interrupted && (rawOut + reasoning) >= 200 && tsMs.HasValue)
                    {
                        var g = tsMs.Value - firstTokMs;
                        if (g >= 1_000 && g <= 3_600_000) genMs = g;
                    }
                }

                var ev = new UsageEvent(
                    EventId: $"dsh:{sessionId}:{msgId}",
                    Provider: ProviderId.DeepSeek,
                    AccountHash: acctHash,
                    SourceKind: "dsh_session",
                    SessionId: sessionId,
                    TurnId: msgId,
                    ProjectPath: cwd,
                    ModelId: model,
                    Timestamp: ts,
                    LocalDay: PulseDateHelpers.ToLocalDay(ts, tz),
                    LocalHour: PulseDateHelpers.ToLocalHour(ts, tz),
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

                if (!byMsgKey.TryGetValue(msgKey, out var prev) || ev.TotalTokens >= prev.TotalTokens)
                    byMsgKey[msgKey] = ev;
            }
        }

        if (isZst)
            StreamingLineScanner.ScanZstdFile(filePath, Needles, StreamingLineScanner.DefaultMaxLineBytes, ProcessLine);
        else
            StreamingLineScanner.ScanPlainFile(filePath, 0, Needles, StreamingLineScanner.DefaultMaxLineBytes, ProcessLine);

        // Layer 3: Cross-fork message ownership ledger
        var owned = new List<UsageEvent>(byMsgKey.Count);
        foreach (var (msgKey, ev) in byMsgKey)
        {
            ct.ThrowIfCancellationRequested();
            var owner = await store.ClaimDshMessageOwnerAsync(msgKey, sessionId, ct).ConfigureAwait(false);
            if (owner == sessionId) owned.Add(ev);
        }

        var cursor = new FileCursor(
            filePath, ProviderId.DeepSeek, 0, 0, fileSize, fileSize, mtimeNs, false,
            0, 0, 0, 0, 0, stickyModel, cwd, acctHash, DateTimeOffset.UtcNow);
        return (owned, cursor);
    }
}
