using System.Text;
using ZstdSharp;

namespace Pulse.Core.Parsing;

/// <summary>
/// Constant-RAM streaming line scanner (64 KB read buffer, 512-byte prefix needle prefilter,
/// 4 MB matched-line cap). Supports plain files (with incremental byte offset and partial
/// trailing-line preservation) and streamed multi-frame .zst/.zstd decompression via ZstdSharp.
/// </summary>
public static class StreamingLineScanner
{
    public const int ChunkSize = 64 * 1024;
    public const int PrefilterPrefixBytes = 512;
    public const int DefaultMaxLineBytes = 4 * 1024 * 1024;

    public static long ScanPlainFile(
        string path,
        long startOffset,
        IReadOnlyList<byte[]> needles,
        int maxLineBytes,
        Action<ReadOnlyMemory<byte>, long> onLine)
    {
        using var fs = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete, ChunkSize);
        if (startOffset > 0 && startOffset <= fs.Length)
            fs.Seek(startOffset, SeekOrigin.Begin);
        else
            startOffset = 0;

        var chunk = new byte[ChunkSize];
        var lineBuf = new List<byte>(4096);
        var discarding = false;
        long lineNumber = 0;
        long consumedBytes = startOffset;
        long currentLineStartBytes = 0;

        while (true)
        {
            var read = fs.Read(chunk, 0, chunk.Length);
            if (read <= 0) break;

            var pos = 0;
            while (pos < read)
            {
                var nlIdx = Array.IndexOf(chunk, (byte)'\n', pos, read - pos);
                var segEnd = nlIdx >= 0 ? nlIdx : read;
                var segLen = segEnd - pos;

                if (!discarding && segLen > 0)
                {
                    if (lineBuf.Count + segLen > maxLineBytes)
                    {
                        discarding = true;
                        lineBuf.Clear();
                    }
                    else
                    {
                        lineBuf.AddRange(new ArraySegment<byte>(chunk, pos, segLen));
                    }
                }

                if (nlIdx >= 0)
                {
                    lineNumber++;
                    var totalLenWithNl = currentLineStartBytes + segLen + 1;
                    consumedBytes += totalLenWithNl;
                    currentLineStartBytes = 0;

                    if (!discarding && lineBuf.Count > 0)
                    {
                        // Strip trailing \r
                        var len = lineBuf.Count;
                        if (lineBuf[len - 1] == (byte)'\r') len--;
                        if (len > 0)
                        {
                            var arr = System.Runtime.InteropServices.CollectionsMarshal.AsSpan(lineBuf)[..len];
                            if (MatchesAnyNeedle(arr, needles))
                                onLine(lineBuf.ToArray().AsMemory(0, len), lineNumber);
                        }
                    }

                    lineBuf.Clear();
                    if (lineBuf.Capacity > 64 * 1024) lineBuf.Capacity = 4096;
                    discarding = false;
                    pos = nlIdx + 1;
                }
                else
                {
                    currentLineStartBytes += segLen;
                    pos = read;
                }
            }
        }

        // Plain live files intentionally do NOT consume an incomplete trailing line without '\n'.
        return consumedBytes;
    }

    public static void ScanZstdFile(
        string path,
        IReadOnlyList<byte[]> needles,
        int maxLineBytes,
        Action<ReadOnlyMemory<byte>, long> onLine)
    {
        using var fs = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete, ChunkSize);
        using var zstd = new DecompressionStream(fs);

        var chunk = new byte[ChunkSize];
        var lineBuf = new List<byte>(4096);
        var discarding = false;
        long lineNumber = 0;

        while (true)
        {
            var read = zstd.Read(chunk, 0, chunk.Length);
            if (read <= 0) break;

            var pos = 0;
            while (pos < read)
            {
                var nlIdx = Array.IndexOf(chunk, (byte)'\n', pos, read - pos);
                var segEnd = nlIdx >= 0 ? nlIdx : read;
                var segLen = segEnd - pos;

                if (!discarding && segLen > 0)
                {
                    if (lineBuf.Count + segLen > maxLineBytes)
                    {
                        discarding = true;
                        lineBuf.Clear();
                    }
                    else
                    {
                        lineBuf.AddRange(new ArraySegment<byte>(chunk, pos, segLen));
                    }
                }

                if (nlIdx >= 0)
                {
                    lineNumber++;
                    if (!discarding && lineBuf.Count > 0)
                    {
                        var len = lineBuf.Count;
                        if (lineBuf[len - 1] == (byte)'\r') len--;
                        if (len > 0)
                        {
                            var span = System.Runtime.InteropServices.CollectionsMarshal.AsSpan(lineBuf)[..len];
                            if (MatchesAnyNeedle(span, needles))
                                onLine(lineBuf.ToArray().AsMemory(0, len), lineNumber);
                        }
                    }
                    lineBuf.Clear();
                    if (lineBuf.Capacity > 64 * 1024) lineBuf.Capacity = 4096;
                    discarding = false;
                    pos = nlIdx + 1;
                }
                else
                {
                    pos = read;
                }
            }
        }

        // Compressed archives are immutable: flush final line even if missing trailing newline.
        if (!discarding && lineBuf.Count > 0)
        {
            lineNumber++;
            var len = lineBuf.Count;
            if (lineBuf[len - 1] == (byte)'\r') len--;
            if (len > 0)
            {
                var span = System.Runtime.InteropServices.CollectionsMarshal.AsSpan(lineBuf)[..len];
                if (MatchesAnyNeedle(span, needles))
                    onLine(lineBuf.ToArray().AsMemory(0, len), lineNumber);
            }
        }
    }

    public static bool MatchesAnyNeedle(ReadOnlySpan<byte> line, IReadOnlyList<byte[]> needles)
    {
        if (needles.Count == 0) return true;
        var prefix = line.Length > PrefilterPrefixBytes ? line[..PrefilterPrefixBytes] : line;
        foreach (var n in needles)
        {
            if (prefix.IndexOf(n) >= 0) return true;
        }
        // Fallback for rare JSON lines where key appears past 512 bytes (e.g. long metadata prefix)
        if (line.Length > PrefilterPrefixBytes)
        {
            foreach (var n in needles)
            {
                if (line.IndexOf(n) >= 0) return true;
            }
        }
        return false;
    }

    public static byte[] Needle(string ascii) => Encoding.UTF8.GetBytes(ascii);
}
