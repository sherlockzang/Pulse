import Foundation

/// What one pass over a tool's local logs did, including the files it could not read.
public struct UsageLogSummary: Sendable {
    public var files = 0
    public var parsed = 0
    public var events = 0
    public var errors: [String] = []

    /// Nil when everything was read. Usage that is missing must never look like usage that is zero.
    public static func issue(tool: String, errors: [String]) -> String? {
        errors.first.map { "\(errors.count) 个 \(tool) 日志未能读取，用量可能偏低（\($0)）。" }
    }
}

/// Reads logs that are parsed as a whole, skipping every file whose size and date have not changed.
enum UsageLogSync {
    static func read(_ files: [URL], provider: ProviderID, store: PulseSQLiteStore,
                     parse: @escaping @Sendable (URL) throws -> [UsageEvent]) async -> UsageLogSummary {
        var summary = UsageLogSummary(files: files.count)
        guard !files.isEmpty else { return summary }
        let known: [String: FileCursor]
        do {
            known = try await store.fetchCursors(for: provider)
        } catch {
            summary.errors.append(error.localizedDescription)
            return summary
        }
        let changed = await Task.detached(priority: .utility) {
            files.compactMap { url -> FileCursor? in
                guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path) else { return nil }
                let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
                let mtimeNs = Int64(((attrs[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0) * 1_000_000_000)
                if let last = known[url.path], last.fileSize == size, last.mtimeNs == mtimeNs { return nil }
                return FileCursor(filePath: url.path, provider: provider, dev: 0, ino: 0, byteOffset: size,
                                  fileSize: size, mtimeNs: mtimeNs, hasTUR: false)
            }
        }.value
        for cursor in changed {
            let url = URL(fileURLWithPath: cursor.filePath)
            do {
                let events = try await Task.detached(priority: .utility) { try parse(url) }.value
                try await store.ingest(events: events, quotas: [], cursor: cursor, restated: false)
                summary.parsed += 1
                summary.events += events.count
            } catch {
                summary.errors.append("\(url.lastPathComponent)：\(error.localizedDescription)")
            }
        }
        return summary
    }
}

extension Data {
    /// Calls `body` for each non-empty line that contains `needle`, with its position among non-empty lines.
    /// Logs are mostly message text; skipping other lines avoids decoding megabytes of JSON for nothing.
    func forEachLine(containing needle: String, _ body: (Int, Data) -> Void) {
        let needle = Array(needle.utf8)
        withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            guard let base = raw.baseAddress else { return }
            var start = 0, index = 0
            while start < raw.count {
                let end = memchr(base + start, 0x0A, raw.count - start).map { base.distance(to: UnsafeRawPointer($0)) } ?? raw.count
                if end > start {
                    index += 1
                    if memmem(base + start, end - start, needle, needle.count) != nil {
                        autoreleasepool {
                            body(index, Data(bytesNoCopy: UnsafeMutableRawPointer(mutating: base + start), count: end - start, deallocator: .none))
                        }
                    }
                }
                start = end + 1
            }
        }
    }
}
