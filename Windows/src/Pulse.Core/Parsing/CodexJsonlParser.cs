using System.Text.Json;
using Pulse.Core.Abstractions;
using Pulse.Core.Domain;
using Pulse.Core.Quota;

namespace Pulse.Core.Parsing;

public sealed record CodexParseResult(
    string SessionId,
    bool DidResetFile,
    IReadOnlyList<UsageEvent> Events,
    IReadOnlyList<QuotaWindowSnapshot> Quotas,
    FileCursor NewCursor);

/// <summary>
/// Full port of macOS CodexJSONLParser.swift:
/// - TUR primary (`token_usage_record`) + mixed pre-TUR (`event_msg:token_count`) preservation
/// - Subagent session_id isolation (never lets subagent `payload.session_id` collide with parent)
/// - Duplicate heartbeat skip (`ttuTotal == lastTotalAll`)
/// - Rollout rate_limits + rate_limit_reset_credits extraction
/// - Prefers plain .jsonl over .jsonl.zst when both exist for the same logical stem.
/// </summary>
public static class CodexJsonlParser
{
    private static readonly byte[][] Needles =
    [
        StreamingLineScanner.Needle("token_usage_record"),
        StreamingLineScanner.Needle("token_count"),
        StreamingLineScanner.Needle("session_meta"),
        StreamingLineScanner.Needle("turn_context"),
        StreamingLineScanner.Needle("context_compacted")
    ];

    public static IReadOnlyList<string> DiscoverSessionFiles(IReadOnlyList<string> roots)
    {
        var chosen = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
        var opts = new EnumerationOptions { RecurseSubdirectories = true, IgnoreInaccessible = true };
        foreach (var root in roots)
        {
            if (!Directory.Exists(root)) continue;
            foreach (var file in Directory.EnumerateFiles(root, "rollout-*", opts))
            {
                var isJsonl = file.EndsWith(".jsonl", StringComparison.OrdinalIgnoreCase);
                var isZst = file.EndsWith(".jsonl.zst", StringComparison.OrdinalIgnoreCase)
                            || file.EndsWith(".jsonl.zstd", StringComparison.OrdinalIgnoreCase);
                if (!isJsonl && !isZst) continue;

                var stem = isJsonl
                    ? file[..^".jsonl".Length]
                    : file.EndsWith(".jsonl.zst", StringComparison.OrdinalIgnoreCase)
                        ? file[..^".jsonl.zst".Length]
                        : file[..^".jsonl.zstd".Length];

                if (!chosen.TryGetValue(stem, out var existing))
                {
                    chosen[stem] = file;
                }
                else if (isJsonl && !existing.EndsWith(".jsonl", StringComparison.OrdinalIgnoreCase))
                {
                    chosen[stem] = file; // Plain .jsonl wins over compressed copy
                }
            }
        }
        return chosen.Values.OrderBy(p => p, StringComparer.OrdinalIgnoreCase).ToList();
    }

    public static string SessionIdFromFilename(string path)
    {
        var name = Path.GetFileName(path);
        foreach (var ext in new[] { ".jsonl.zstd", ".jsonl.zst", ".jsonl" })
        {
            if (name.EndsWith(ext, StringComparison.OrdinalIgnoreCase))
                name = name[..^ext.Length];
        }
        if (name.Length >= 36)
        {
            var tail = name[^36..];
            if (Guid.TryParse(tail, out _)) return tail;
        }
        return name;
    }

    public static CodexParseResult? ParseFile(
        string filePath,
        FileCursor? previousCursor,
        IProviderPathResolver? pathResolver = null,
        TimeZoneInfo? tz = null)
    {
        var fi = new FileInfo(filePath);
        if (!fi.Exists) return null;

        var fileSize = fi.Length;
        var mtimeNs = fi.LastWriteTimeUtc.Ticks * 100L;
        var isZst = filePath.EndsWith(".zst", StringComparison.OrdinalIgnoreCase)
                    || filePath.EndsWith(".zstd", StringComparison.OrdinalIgnoreCase);

        if (previousCursor is not null
            && previousCursor.FileSize == fileSize
            && previousCursor.MtimeNs == mtimeNs
            && previousCursor.ByteOffset >= (isZst ? 0 : fileSize))
        {
            return null; // Unchanged fast-path
        }

        var didReset = false;
        long startOffset = 0;
        var hasTur = false;
        long lastIn = 0, lastCached = 0, lastOut = 0, lastReason = 0, lastAll = 0;
        string? model = null;
        string? cwd = null;
        string? accountHash = null;

        if (!isZst && previousCursor is not null)
        {
            if (fileSize >= previousCursor.ByteOffset && fileSize > 0)
            {
                startOffset = previousCursor.ByteOffset;
                hasTur = previousCursor.HasTur;
                lastIn = previousCursor.LastTotalIn;
                lastCached = previousCursor.LastTotalCached;
                lastOut = previousCursor.LastTotalOut;
                lastReason = previousCursor.LastTotalReasoning;
                lastAll = previousCursor.LastTotalAll;
                model = previousCursor.LastModel;
                cwd = previousCursor.LastCwd;
                accountHash = previousCursor.LastAccountHash;
            }
            else
            {
                didReset = true;
            }
        }
        else if (isZst && previousCursor is not null)
        {
            didReset = true;
        }

        var sessionId = SessionIdFromFilename(filePath);
        var defaultAccountHash = accountHash ?? PulseCrypto.AnonymousHash("codex-local");
        var turEvents = new Dictionary<string, UsageEvent>(StringComparer.Ordinal);
        var fallbackTcEvents = new List<UsageEvent>();
        var latestQuotas = new Dictionary<string, QuotaWindowSnapshot>(StringComparer.Ordinal);
        string? effort = null;
        string? serviceTier = null;
        var pendingTurns = 0;
        var pendingCompactions = 0;
        var ordinalCounter = 0;

        void ProcessLine(ReadOnlyMemory<byte> rawLine, long lineNo)
        {
            JsonDocument doc;
            try { doc = JsonDocument.Parse(rawLine); }
            catch { return; }

            using (doc)
            {
                var root = doc.RootElement;
                if (root.ValueKind != JsonValueKind.Object) return;
                var type = GetString(root, "type");
                var ts = ParseTimestamp(root) ?? DateTimeOffset.UtcNow;
                if (!root.TryGetProperty("payload", out var payload) || payload.ValueKind != JsonValueKind.Object)
                    return;

                if (type == "session_meta")
                {
                    var idField = GetString(payload, "id");
                    if (!string.IsNullOrEmpty(idField))
                    {
                        sessionId = idField;
                    }
                    else
                    {
                        var hasParent = !string.IsNullOrEmpty(GetString(payload, "parent_thread_id"));
                        var isSubagentObj = payload.TryGetProperty("source", out var src)
                                            && src.ValueKind == JsonValueKind.Object
                                            && src.TryGetProperty("subagent", out var sa)
                                            && sa.ValueKind != JsonValueKind.Null;
                        if (!hasParent && !isSubagentObj)
                        {
                            var sidField = GetString(payload, "session_id");
                            if (!string.IsNullOrEmpty(sidField)) sessionId = sidField;
                        }
                    }

                    var metaCwd = GetString(payload, "cwd");
                    if (!string.IsNullOrEmpty(metaCwd))
                        cwd = pathResolver is not null ? pathResolver.NormalizeProjectPath(metaCwd, filePath) : metaCwd;

                    var creator = GetString(payload, "creator_account_id");
                    if (!string.IsNullOrEmpty(creator))
                        defaultAccountHash = PulseCrypto.AnonymousHash(creator);
                    return;
                }

                if (type == "turn_context")
                {
                    var m = GetString(payload, "model");
                    if (!string.IsNullOrEmpty(m)) model = m;
                    var tcCwd = GetString(payload, "cwd");
                    if (!string.IsNullOrEmpty(tcCwd))
                        cwd = pathResolver is not null ? pathResolver.NormalizeProjectPath(tcCwd, filePath) : tcCwd;
                    var ef = GetString(payload, "reasoning_effort") ?? GetString(payload, "effort");
                    if (!string.IsNullOrEmpty(ef)) effort = ef;
                    var st = GetString(payload, "service_tier");
                    if (!string.IsNullOrEmpty(st)) serviceTier = st;
                    pendingTurns++;
                    return;
                }

                if (type == "token_usage_record")
                {
                    hasTur = true;
                    ordinalCounter++;
                    var u = payload.TryGetProperty("usage", out var uObj) && uObj.ValueKind == JsonValueKind.Object ? uObj : payload;
                    var inp = GetLong(u, "input_tokens");
                    var cached = Math.Clamp(GetLong(u, "cached_input_tokens"), 0, inp);
                    var cWrite = GetLong(u, "cache_write_input_tokens");
                    var outTok = GetLong(u, "output_tokens");
                    var reason = GetLong(u, "reasoning_output_tokens");
                    var tot = GetLong(u, "total_tokens");
                    if (tot <= 0) tot = inp + outTok;
                    if (tot <= 0) return;

                    var recModel = GetString(payload, "model") ?? model ?? "gpt-6.3-astra";
                    model = recModel;
                    var respId = GetString(payload, "response_id");
                    var ord = root.TryGetProperty("ordinal", out var ordEl) && ordEl.TryGetInt64(out var o) ? o : ordinalCounter;
                    var evId = !string.IsNullOrEmpty(respId)
                        ? $"codex:resp:{respId}"
                        : $"codex:tur:{sessionId}:{ord}:{ts.ToUnixTimeMilliseconds()}";

                    var ev = new UsageEvent(
                        EventId: evId,
                        Provider: ProviderId.Codex,
                        AccountHash: defaultAccountHash,
                        SourceKind: "codex_tur",
                        SessionId: sessionId,
                        TurnId: GetString(payload, "turn_id"),
                        ProjectPath: cwd,
                        ModelId: recModel,
                        Timestamp: ts,
                        LocalDay: PulseDateHelpers.ToLocalDay(ts, tz),
                        LocalHour: PulseDateHelpers.ToLocalHour(ts, tz),
                        InputTokens: inp,
                        CachedInputTokens: cached,
                        CacheWriteTokens: cWrite,
                        OutputTokens: outTok,
                        ReasoningOutputTokens: reason,
                        TotalTokens: tot,
                        ReasoningIncludedInOutput: true,
                        ReasoningEffort: effort,
                        ServiceTier: serviceTier,
                        CompactionCount: pendingCompactions,
                        TurnCount: pendingTurns);

                    pendingTurns = 0;
                    pendingCompactions = 0;

                    if (!turEvents.TryGetValue(evId, out var prev) || ev.TotalTokens >= prev.TotalTokens)
                        turEvents[evId] = ev;
                    return;
                }

                if (type == "event_msg")
                {
                    var evType = GetString(payload, "type");
                    if (evType == "context_compacted")
                    {
                        pendingCompactions++;
                        return;
                    }
                    if (evType != "token_count") return;

                    // Extract rollout rate_limits regardless of TUR mode
                    if (payload.TryGetProperty("rate_limits", out var rl) && rl.ValueKind == JsonValueKind.Object)
                    {
                        foreach (var qw in CodexQuotaMapper.FromRolloutRateLimits(rl, defaultAccountHash, ts))
                        {
                            var qk = $"{qw.AccountHash}:{qw.PoolId}:{qw.WindowId}";
                            if (!latestQuotas.TryGetValue(qk, out var prevQ) || qw.CapturedAt >= prevQ.CapturedAt)
                                latestQuotas[qk] = qw;
                        }
                    }

                    // Pre-TUR fallback only while !hasTur
                    if (hasTur) return;
                    if (!payload.TryGetProperty("info", out var info) || info.ValueKind != JsonValueKind.Object) return;

                    long ttuIn = 0, ttuCached = 0, ttuOut = 0, ttuReason = 0, ttuTotal = 0;
                    var hasTtu = info.TryGetProperty("total_token_usage", out var ttu) && ttu.ValueKind == JsonValueKind.Object;
                    if (hasTtu)
                    {
                        ttuIn = GetLong(ttu, "input_tokens");
                        ttuCached = GetLong(ttu, "cached_input_tokens");
                        ttuOut = GetLong(ttu, "output_tokens");
                        ttuReason = GetLong(ttu, "reasoning_output_tokens");
                        ttuTotal = GetLong(ttu, "total_tokens");
                        if (ttuTotal <= 0) ttuTotal = ttuIn + ttuOut;
                        if (ttuTotal == lastAll && lastAll > 0) return; // Skip duplicate heartbeat
                    }

                    long deltaIn = 0, deltaCached = 0, deltaOut = 0, deltaReason = 0, deltaTotal = 0;
                    if (info.TryGetProperty("last_token_usage", out var ltu) && ltu.ValueKind == JsonValueKind.Object)
                    {
                        deltaIn = GetLong(ltu, "input_tokens");
                        deltaCached = Math.Clamp(GetLong(ltu, "cached_input_tokens"), 0, deltaIn);
                        deltaOut = GetLong(ltu, "output_tokens");
                        deltaReason = GetLong(ltu, "reasoning_output_tokens");
                        deltaTotal = GetLong(ltu, "total_tokens");
                        if (deltaTotal <= 0) deltaTotal = deltaIn + deltaOut;
                    }
                    else if (hasTtu && ttuTotal > lastAll)
                    {
                        deltaIn = Math.Max(0, ttuIn - lastIn);
                        deltaCached = Math.Clamp(Math.Max(0, ttuCached - lastCached), 0, deltaIn);
                        deltaOut = Math.Max(0, ttuOut - lastOut);
                        deltaReason = Math.Max(0, ttuReason - lastReason);
                        deltaTotal = ttuTotal - lastAll;
                    }

                    if (hasTtu)
                    {
                        lastIn = ttuIn;
                        lastCached = ttuCached;
                        lastOut = ttuOut;
                        lastReason = ttuReason;
                        lastAll = ttuTotal;
                    }

                    if (deltaTotal <= 0) return;
                    var evModel = model ?? "gpt-6.3-astra";
                    fallbackTcEvents.Add(new UsageEvent(
                        EventId: $"codex:tc:{sessionId}:{lineNo}:{ts.ToUnixTimeMilliseconds()}",
                        Provider: ProviderId.Codex,
                        AccountHash: defaultAccountHash,
                        SourceKind: "codex_token_count",
                        SessionId: sessionId,
                        TurnId: null,
                        ProjectPath: cwd,
                        ModelId: evModel,
                        Timestamp: ts,
                        LocalDay: PulseDateHelpers.ToLocalDay(ts, tz),
                        LocalHour: PulseDateHelpers.ToLocalHour(ts, tz),
                        InputTokens: deltaIn,
                        CachedInputTokens: deltaCached,
                        CacheWriteTokens: 0,
                        OutputTokens: deltaOut,
                        ReasoningOutputTokens: deltaReason,
                        TotalTokens: deltaTotal,
                        ReasoningIncludedInOutput: true,
                        ReasoningEffort: effort,
                        ServiceTier: serviceTier,
                        CompactionCount: pendingCompactions,
                        TurnCount: pendingTurns));
                    pendingTurns = 0;
                    pendingCompactions = 0;
                }
            }
        }

        long finalOffset;
        if (isZst)
        {
            StreamingLineScanner.ScanZstdFile(filePath, Needles, StreamingLineScanner.DefaultMaxLineBytes, ProcessLine);
            finalOffset = fileSize;
        }
        else
        {
            finalOffset = StreamingLineScanner.ScanPlainFile(filePath, startOffset, Needles, StreamingLineScanner.DefaultMaxLineBytes, ProcessLine);
        }

        var combined = new List<UsageEvent>(fallbackTcEvents.Count + turEvents.Count);
        combined.AddRange(fallbackTcEvents);
        combined.AddRange(turEvents.Values);

        var newCursor = new FileCursor(
            filePath, ProviderId.Codex, 0, 0, finalOffset, fileSize, mtimeNs, hasTur,
            lastIn, lastCached, lastOut, lastReason, lastAll, model, cwd, defaultAccountHash, DateTimeOffset.UtcNow);

        return new CodexParseResult(sessionId, didReset, combined, latestQuotas.Values.ToList(), newCursor);
    }

    internal static string? GetString(JsonElement obj, string prop) =>
        obj.TryGetProperty(prop, out var el) && el.ValueKind == JsonValueKind.String ? el.GetString() : null;

    internal static long GetLong(JsonElement obj, string prop)
    {
        if (!obj.TryGetProperty(prop, out var el)) return 0;
        if (el.ValueKind == JsonValueKind.Number && el.TryGetInt64(out var l)) return l;
        if (el.ValueKind == JsonValueKind.Number && el.TryGetDouble(out var d)) return (long)d;
        return 0;
    }

    internal static DateTimeOffset? ParseTimestamp(JsonElement root)
    {
        var raw = GetString(root, "timestamp");
        if (!string.IsNullOrEmpty(raw)) return PulseDateHelpers.ParseIso8601(raw);
        return null;
    }
}
