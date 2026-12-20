using System.Text.Json;
using Microsoft.Data.Sqlite;
using Pulse.Core.Abstractions;
using Pulse.Core.Domain;

namespace Pulse.Core.Parsing;

/// <summary>
/// Full port of macOS AntigravityScanner.swift:
/// - Reads brain/&lt;conv_id&gt;/.system_generated/logs/transcript.jsonl in constant RAM (64 KB buffer)
/// - Queries conversation_summaries.db read-only (via safe local snapshot for WSL/WAL safety)
/// - Inclusive input invariant: InputTokens = freshInput + cacheRead
/// - Dedups by sessionId|stepID keeping max TotalTokens while preserving merged TurnCount.
/// </summary>
public static class AntigravityScanner
{
    private static readonly byte[][] Needles =
    [
        StreamingLineScanner.Needle("input_tokens"),
        StreamingLineScanner.Needle("output_tokens"),
        StreamingLineScanner.Needle("USER_INPUT"),
        StreamingLineScanner.Needle("\"model\"")
    ];

    public static IReadOnlyDictionary<string, string> LoadWorkspaceMap(
        IReadOnlyList<string> summaryDbPaths,
        IProviderPathResolver pathResolver)
    {
        var map = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
        foreach (var dbPath in summaryDbPaths)
        {
            if (!File.Exists(dbPath)) continue;
            try
            {
                using var lease = pathResolver.OpenSafeLocalSqliteCopy(dbPath, out var localDb);
                var csb = new SqliteConnectionStringBuilder { DataSource = localDb, Mode = SqliteOpenMode.ReadOnly, Pooling = false };
                using var conn = new SqliteConnection(csb.ToString());
                conn.Open();
                using var cmd = conn.CreateCommand();
                cmd.CommandText = "SELECT conversation_id, workspace_uris FROM conversation_summaries;";
                using var r = cmd.ExecuteReader();
                while (r.Read())
                {
                    if (r.IsDBNull(0) || r.IsDBNull(1)) continue;
                    var cid = r.GetString(0);
                    var rawUris = r.GetString(1);
                    var path = ParseFirstWorkspaceUri(rawUris);
                    if (!string.IsNullOrEmpty(path))
                    {
                        var normalized = pathResolver.NormalizeProjectPath(NormalizeWorktreePath(path), dbPath);
                        if (!string.IsNullOrEmpty(normalized))
                            map.TryAdd(cid, normalized);
                    }
                }
            }
            catch
            {
                // Best-effort read-only attribution.
            }
        }
        return map;
    }

    private static string? ParseFirstWorkspaceUri(string raw)
    {
        if (string.IsNullOrWhiteSpace(raw)) return null;
        try
        {
            using var doc = JsonDocument.Parse(raw);
            if (doc.RootElement.ValueKind == JsonValueKind.Array && doc.RootElement.GetArrayLength() > 0)
            {
                var first = doc.RootElement[0].GetString();
                return FileUriToPath(first);
            }
        }
        catch { }
        return FileUriToPath(raw.Trim());
    }

    private static string? FileUriToPath(string? uriOrPath)
    {
        if (string.IsNullOrWhiteSpace(uriOrPath)) return null;
        if (uriOrPath.StartsWith("file://", StringComparison.OrdinalIgnoreCase) && Uri.TryCreate(uriOrPath, UriKind.Absolute, out var u))
            return u.LocalPath;
        return uriOrPath;
    }

    private static string NormalizeWorktreePath(string path)
    {
        var norm = path.Replace('\\', '/');
        var idx = norm.IndexOf("/.gemini/antigravity/worktrees/", StringComparison.OrdinalIgnoreCase);
        if (idx < 0) return path;
        var tail = norm[(idx + "/.gemini/antigravity/worktrees/".Length)..];
        var slash = tail.IndexOf('/');
        return slash > 0 ? tail[..slash] : path;
    }

    public static IReadOnlyList<(string SessionId, string TranscriptPath)> DiscoverTranscripts(IReadOnlyList<string> brainRoots)
    {
        var results = new List<(string, string)>();
        foreach (var root in brainRoots)
        {
            if (!Directory.Exists(root)) continue;
            try
            {
                foreach (var dir in Directory.EnumerateDirectories(root))
                {
                    var convId = Path.GetFileName(dir);
                    var transcript = Path.Combine(dir, ".system_generated", "logs", "transcript.jsonl");
                    if (File.Exists(transcript))
                        results.Add((convId, transcript));
                }
            }
            catch { }
        }
        return results;
    }

    public static (IReadOnlyList<UsageEvent> Events, FileCursor NewCursor)? ParseTranscript(
        string sessionId,
        string filePath,
        string? workspacePath,
        FileCursor? previousCursor,
        TimeZoneInfo? tz = null)
    {
        var fi = new FileInfo(filePath);
        if (!fi.Exists) return null;
        var fileSize = fi.Length;
        var mtimeNs = fi.LastWriteTimeUtc.Ticks * 100L;

        if (previousCursor is not null
            && previousCursor.FileSize == fileSize
            && previousCursor.MtimeNs == mtimeNs
            && previousCursor.ByteOffset >= fileSize)
        {
            return null;
        }

        var acctHash = PulseCrypto.AnonymousHash("antigravity-local");
        var stickyModel = "Gemini";
        var pendingTurns = 0;
        var dedup = new Dictionary<string, UsageEvent>(StringComparer.Ordinal);

        StreamingLineScanner.ScanPlainFile(filePath, 0, Needles, 2 * 1024 * 1024, (rawLine, lineNo) =>
        {
            JsonDocument doc;
            try { doc = JsonDocument.Parse(rawLine); }
            catch { return; }

            using (doc)
            {
                var root = doc.RootElement;
                if (root.ValueKind != JsonValueKind.Object) return;
                var type = CodexJsonlParser.GetString(root, "type");
                if (type == "USER_INPUT")
                {
                    pendingTurns++;
                    return;
                }
                var m = CodexJsonlParser.GetString(root, "model");
                if (!string.IsNullOrEmpty(m)) stickyModel = m;

                var usage = root.TryGetProperty("usage", out var uObj) && uObj.ValueKind == JsonValueKind.Object ? uObj : root;
                var freshIn = CodexJsonlParser.GetLong(usage, "input_tokens");
                var cacheRead = CodexJsonlParser.GetLong(usage, "cache_read_tokens");
                var outTok = CodexJsonlParser.GetLong(usage, "output_tokens");
                var reason = usage.TryGetProperty("thought_tokens", out _)
                    ? CodexJsonlParser.GetLong(usage, "thought_tokens")
                    : CodexJsonlParser.GetLong(usage, "thinking_tokens");
                var inclusiveIn = freshIn + cacheRead;
                var total = inclusiveIn + outTok;
                if (total <= 0) return;

                var parsedTs = PulseDateHelpers.ParseIso8601(CodexJsonlParser.GetString(root, "created_at") ?? CodexJsonlParser.GetString(root, "timestamp"));
                if (!parsedTs.HasValue) return;
                var ts = parsedTs.Value;
                var stepId = root.TryGetProperty("step_index", out var si)
                    ? si.ToString()
                    : CodexJsonlParser.GetString(root, "step_id") ?? $"line-{lineNo}";
                var evId = $"agy:{sessionId}:{stepId}";

                var ev = new UsageEvent(
                    EventId: evId,
                    Provider: ProviderId.Antigravity,
                    AccountHash: acctHash,
                    SourceKind: "antigravity_transcript",
                    SessionId: sessionId,
                    TurnId: stepId,
                    ProjectPath: workspacePath,
                    ModelId: stickyModel,
                    Timestamp: ts,
                    LocalDay: PulseDateHelpers.ToLocalDay(ts, tz),
                    LocalHour: PulseDateHelpers.ToLocalHour(ts, tz),
                    InputTokens: inclusiveIn,
                    CachedInputTokens: cacheRead,
                    CacheWriteTokens: 0,
                    OutputTokens: outTok,
                    ReasoningOutputTokens: reason,
                    TotalTokens: total,
                    ReasoningIncludedInOutput: true,
                    TurnCount: pendingTurns);
                pendingTurns = 0;

                if (dedup.TryGetValue(evId, out var prev))
                {
                    var mergedTurns = prev.TurnCount + ev.TurnCount;
                    var winner = ev.TotalTokens >= prev.TotalTokens ? ev : prev;
                    dedup[evId] = winner with { TurnCount = mergedTurns };
                }
                else
                {
                    dedup[evId] = ev;
                }
            }
        });

        var cursor = new FileCursor(
            filePath, ProviderId.Antigravity, 0, 0, fileSize, fileSize, mtimeNs, false,
            0, 0, 0, 0, 0, stickyModel, workspacePath, acctHash, DateTimeOffset.UtcNow);
        return (dedup.Values.ToList(), cursor);
    }
}
