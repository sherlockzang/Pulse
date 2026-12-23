using Pulse.Core.Domain;
using Pulse.Core.Storage;

namespace Pulse.Core.Providers;

public sealed class UsageLogSummary
{
    public int Files { get; set; }
    public int Parsed { get; set; }
    public int Events { get; set; }
    public List<string> Errors { get; } = [];

    /// <summary>Null when every file was read cleanly. Missing usage must never look like zero usage.</summary>
    public static string? Issue(string tool, IReadOnlyList<string> errors) =>
        errors.Count > 0 ? $"{errors.Count} 个 {tool} 日志未能读取，用量可能偏低（{errors[0]}）。" : null;
}

/// <summary>Reads logs parsed as a whole, batch-loading cursors and skipping unchanged files.</summary>
public static class UsageLogSync
{
    public static async Task<UsageLogSummary> ReadAsync(
        IReadOnlyList<string> files,
        ProviderId provider,
        PulseSqliteStore store,
        Func<string, IReadOnlyList<UsageEvent>> parse,
        CancellationToken ct = default)
    {
        var summary = new UsageLogSummary { Files = files.Count };
        if (files.Count == 0) return summary;

        Dictionary<string, FileCursor> known;
        try
        {
            known = await store.FetchCursorsAsync(provider, ct).ConfigureAwait(false);
        }
        catch (Exception ex)
        {
            summary.Errors.Add(ex.Message);
            return summary;
        }

        var changed = new List<FileCursor>();
        foreach (var path in files)
        {
            ct.ThrowIfCancellationRequested();
            try
            {
                var fi = new FileInfo(path);
                if (!fi.Exists) continue;
                var size = fi.Length;
                var mtimeNs = fi.LastWriteTimeUtc.Ticks * 100L;
                if (known.TryGetValue(path, out var last) && last.FileSize == size && last.MtimeNs == mtimeNs)
                    continue;
                changed.Add(new FileCursor(
                    path, provider, 0, 0, size, size, mtimeNs, false,
                    0, 0, 0, 0, 0, null, null, null, DateTimeOffset.UtcNow));
            }
            catch (Exception ex)
            {
                summary.Errors.Add($"{Path.GetFileName(path)}：{ex.Message}");
            }
        }

        foreach (var cursor in changed)
        {
            ct.ThrowIfCancellationRequested();
            try
            {
                var events = parse(cursor.FilePath);
                await store.IngestAsync(events, [], cursor, ct: ct).ConfigureAwait(false);
                summary.Parsed++;
                summary.Events += events.Count;
            }
            catch (Exception ex)
            {
                summary.Errors.Add($"{Path.GetFileName(cursor.FilePath)}：{ex.Message}");
            }
        }
        return summary;
    }
}
