import Foundation

public enum StorageCleanupRisk: String, Sendable {
    case safeToClear
    case reviewFirst
    case doNotClean

    public var localizedLabel: String {
        switch self {
        case .safeToClear: L("可安全清理")
        case .reviewFirst: L("需确认")
        case .doNotClean: L("请勿删除")
        }
    }
}

public struct DiskStorageCategory: Equatable, Identifiable, Sendable {
    public var id: String { path }
    public let toolName: String
    public let categoryName: String
    public let path: String
    public let bytes: Int64
    public let fileCount: Int
    public let risk: StorageCleanupRisk
}

public struct DiskStorageSnapshot: Equatable, Sendable {
    public let scannedAt: Date
    public let totalBytes: Int64
    public let totalFiles: Int
    public let categories: [DiskStorageCategory]

    public static let empty = DiskStorageSnapshot(scannedAt: Date(), totalBytes: 0, totalFiles: 0, categories: [])

    public func markdownReport() -> String {
        var lines = [
            L("# Pulse 本地 AI 存储报告"),
            "",
            L("- 扫描时间：\(PulseDateHelpers.formatLocalClock(scannedAt))"),
            L("- 总占用：\(ByteCountFormatter.string(fromByteCount: totalBytes, countStyle: .file))"),
            L("- 总文件数：\(totalFiles)"),
            "",
            L("| 工具 | 分类 | 路径 | 占用空间 | 文件数 | 清理建议 |"),
            "| --- | --- | --- | ---: | ---: | --- |"
        ]
        for c in categories {
            let sizeStr = ByteCountFormatter.string(fromByteCount: c.bytes, countStyle: .file)
            lines.append("| \(c.toolName) | \(c.categoryName) | `\(c.path)` | \(sizeStr) | \(c.fileCount) | \(c.risk.localizedLabel) |")
        }
        return lines.joined(separator: "\n")
    }
}

public enum LocalDiskStorageScanner {
    public static func scan(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> DiskStorageSnapshot {
        let targets: [(tool: String, cat: String, rel: String, risk: StorageCleanupRisk)] = [
            ("Codex", L("活跃会话日志"), ".codex/sessions", .reviewFirst),
            ("Codex", L("归档会话日志"), ".codex/archived_sessions", .reviewFirst),
            ("Codex", L("认证与配置"), ".codex/auth.json", .doNotClean),
            ("Codex", L("缓存与临时文件"), ".codex/cache", .safeToClear),
            ("Antigravity", L("对话脑图与转录"), ".gemini/antigravity/brain", .reviewFirst),
            ("Antigravity", L("历史会话库"), ".gemini/antigravity/conversations", .reviewFirst),
            ("Antigravity", L("工作区摘要库"), ".gemini/antigravity/conversation_summaries.db", .doNotClean),
            ("DeepSeek (dsh)", L("DSH 会话日志"), ".dsh/sessions", .reviewFirst),
            ("Claude Code", L("项目会话日志"), ".claude/projects", .reviewFirst),
            ("Gemini CLI", L("会话记录与临时文件"), ".gemini/tmp", .reviewFirst),
            ("OpenCode", L("本地 SQLite 数据库"), ".local/share/opencode", .reviewFirst)
        ]

        let fm = FileManager.default
        var categories: [DiskStorageCategory] = []
        var totalBytes: Int64 = 0
        var totalFiles = 0

        for t in targets {
            let url = home.appendingPathComponent(t.rel)
            guard fm.fileExists(atPath: url.path) else { continue }
            let (bytes, count) = measure(url: url, fm: fm)
            totalBytes += bytes
            totalFiles += count
            categories.append(DiskStorageCategory(
                toolName: t.tool,
                categoryName: t.cat,
                path: url.path,
                bytes: bytes,
                fileCount: count,
                risk: t.risk
            ))
        }

        categories.sort { $0.bytes > $1.bytes }
        return DiskStorageSnapshot(scannedAt: Date(), totalBytes: totalBytes, totalFiles: totalFiles, categories: categories)
    }

    private static func measure(url: URL, fm: FileManager) -> (Int64, Int) {
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else { return (0, 0) }
        if !isDir.boolValue {
            let attrs = try? fm.attributesOfItem(atPath: url.path)
            let size = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
            return (size, 1)
        }
        guard let enumerator = fm.enumerator(
            at: url,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
            options: []
        ) else { return (0, 0) }
        var bytes: Int64 = 0
        var count = 0
        for case let fileURL as URL in enumerator {
            guard let vals = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                  vals.isRegularFile == true else { continue }
            bytes += Int64(vals.fileSize ?? 0)
            count += 1
        }
        return (bytes, count)
    }
}
