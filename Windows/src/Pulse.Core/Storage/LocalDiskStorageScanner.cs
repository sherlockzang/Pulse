using System.Text;
using Pulse.Core.Abstractions;
using Pulse.Core.Domain;

namespace Pulse.Core.Storage;

public enum StorageCleanupRisk
{
    SafeToClear,
    ReviewFirst,
    DoNotClean
}

public sealed record DiskStorageItem(
    string ToolName,
    string Category,
    string Path,
    long Bytes,
    int FileCount,
    StorageCleanupRisk Risk,
    string Note);

public sealed record DiskStorageSnapshot(
    DateTimeOffset ScannedAt,
    IReadOnlyList<DiskStorageItem> Items)
{
    public long TotalBytes => Items.Sum(i => i.Bytes);
    public int TotalFiles => Items.Sum(i => i.FileCount);

    public static string FormatBytes(long bytes)
    {
        if (bytes >= 1_073_741_824) return $"{bytes / 1_073_741_824.0:F2} GB";
        if (bytes >= 1_048_576) return $"{bytes / 1_048_576.0:F1} MB";
        if (bytes >= 1024) return $"{bytes / 1024.0:F1} KB";
        return $"{bytes} B";
    }

    public string MarkdownReport()
    {
        var sb = new StringBuilder();
        sb.AppendLine("# Pulse 本地 AI 数据存储报告");
        sb.AppendLine();
        sb.AppendLine($"- 扫描时间：{ScannedAt.ToLocalTime():yyyy-MM-dd HH:mm:ss}");
        sb.AppendLine($"- 总占用：{FormatBytes(TotalBytes)}（{TotalFiles:N0} 个文件，{Items.Count} 个位置）");
        sb.AppendLine();
        sb.AppendLine("| 工具 | 分类 | 路径 | 文件数 | 大小 | 清理建议 |");
        sb.AppendLine("| --- | --- | --- | ---: | ---: | --- |");
        foreach (var i in Items.OrderByDescending(x => x.Bytes))
        {
            var risk = i.Risk switch
            {
                StorageCleanupRisk.SafeToClear => "可安全清理",
                StorageCleanupRisk.ReviewFirst => "请先确认",
                _ => "请勿清理"
            };
            sb.AppendLine($"| {i.ToolName} | {i.Category} | `{i.Path}` | {i.FileCount} | {FormatBytes(i.Bytes)} | {risk} |");
        }
        return sb.ToString();
    }
}

public static class LocalDiskStorageScanner
{
    public static DiskStorageSnapshot Scan(IProviderPathResolver resolver)
    {
        var items = new List<DiskStorageItem>();

        foreach (var root in resolver.GetCodexSessionRoots())
        {
            var isArchive = root.Contains("archived_sessions", StringComparison.OrdinalIgnoreCase);
            TryAdd(items, "Codex", isArchive ? "归档会话" : "活跃会话", root,
                StorageCleanupRisk.ReviewFirst,
                isArchive ? "归档历史会话，删除后无法重新索引或回溯" : "包含当前会话日志，建议定期归档后再清理");
            if (!isArchive)
            {
                var codexHome = Path.GetDirectoryName(root);
                if (!string.IsNullOrEmpty(codexHome))
                {
                    var cacheDir = Path.Combine(codexHome, "cache");
                    if (Directory.Exists(cacheDir))
                        TryAdd(items, "Codex", "Codex 缓存", cacheDir, StorageCleanupRisk.SafeToClear, "临时缓存文件，可安全清理");
                }
            }
        }
        foreach (var auth in resolver.GetCodexAuthFiles())
            TryAdd(items, "Codex", "登录凭据", auth, StorageCleanupRisk.DoNotClean, "删除会导致 Codex 退出登录");

        foreach (var brain in resolver.GetAntigravityBrainRoots())
            TryAdd(items, "Antigravity", "对话记录 (brain)", brain, StorageCleanupRisk.ReviewFirst, "含 transcript.jsonl 用量与上下文");
        foreach (var db in resolver.GetAntigravitySummaryDbs())
            TryAdd(items, "Antigravity", "会话索引库", db, StorageCleanupRisk.DoNotClean, "用于工作区路径归属，请勿删除");

        foreach (var dsh in resolver.GetDeepSeekSessionRoots())
            TryAdd(items, "DeepSeek", "DSH 会话日志", dsh, StorageCleanupRisk.ReviewFirst, "删除后无法重算历史用量");

        foreach (var claude in resolver.GetClaudeProjectRoots())
            TryAdd(items, "Claude Code", "项目会话", claude, StorageCleanupRisk.ReviewFirst, "包含项目 JSONL 历史记录");

        foreach (var gem in resolver.GetGeminiCliRoots())
            TryAdd(items, "Gemini CLI", "临时会话", gem, StorageCleanupRisk.ReviewFirst, "包含 Gemini CLI 对话记录与临时文件，删除前请确认");

        foreach (var oc in resolver.GetOpenCodeDatabaseFiles())
            TryAdd(items, "OpenCode", "本地数据库", oc, StorageCleanupRisk.ReviewFirst, "包含 OpenCode 对话与 Token 记录");

        TryAdd(items, "Pulse", "统计数据库", PulseDataPaths.DefaultDatabasePath(), StorageCleanupRisk.DoNotClean, "Pulse 自身历史统计数据库");

        return new DiskStorageSnapshot(DateTimeOffset.Now, items);
    }

    private static void TryAdd(List<DiskStorageItem> items, string tool, string cat, string path, StorageCleanupRisk risk, string note)
    {
        if (string.IsNullOrWhiteSpace(path)) return;
        try
        {
            if (File.Exists(path))
            {
                var fi = new FileInfo(path);
                items.Add(new DiskStorageItem(tool, cat, path, fi.Length, 1, risk, note));
                return;
            }
            if (!Directory.Exists(path)) return;
            long total = 0;
            int count = 0;
            var opts = new EnumerationOptions { RecurseSubdirectories = true, IgnoreInaccessible = true };
            foreach (var f in new DirectoryInfo(path).EnumerateFiles("*", opts))
            {
                total += f.Length;
                count++;
            }
            if (count > 0 || Directory.Exists(path))
                items.Add(new DiskStorageItem(tool, cat, path, total, count, risk, note));
        }
        catch
        {
            // Strictly read-only, skip inaccessible paths.
        }
    }
}
