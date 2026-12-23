import Darwin
import Foundation
import SQLite3

public struct AntigravityParsedBatch: Sendable {
    public let events: [UsageEvent]
    public let updatedCursor: FileCursor
    public let sessionId: String
}

/// Constant-RAM streaming scanner for Antigravity `transcript.jsonl` files.
///
/// Exact verified schema (from `codex-token-meter/Sources/CodexTokenMeter/GeminiTokenScanner.swift`):
/// - Timestamp: top-level `created_at` (ISO-8601)
/// - Step ID: top-level `step_index` (Int/Int64/String, fallback `"line-\(idx)"`)
/// - Model: top-level `model` (sticky across lines, fallback `"Gemini"`)
/// - Turns: `type == "USER_INPUT"`
/// - Token fields (ALL top-level, NOT nested under `usage`):
///   - `input_tokens` = fresh uncached input
///   - `cache_read_tokens` = cached input
///   - `output_tokens` = output tokens
///   - `thought_tokens` / `thinking_tokens` = reasoning output tokens
///   - Inclusive input = `input_tokens + cache_read_tokens`, total = `inclusiveInput + output`
/// - Deduplicates by `session|step` retaining the record with largest total tokens.
/// - Joins `~/.gemini/antigravity*/conversation_summaries.db` read-only for workspace/project attribution.
/// - NEVER retains prompts, responses, or raw conversation text.
public struct AntigravityScanner: Sendable {
    public let calendar: Calendar

    public init(calendar: Calendar = .current) {
        self.calendar = calendar
    }

    public static func defaultBrainRoots(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> [URL] {
        var roots: [URL] = [
            home.appendingPathComponent(".gemini/antigravity/brain"),
            home.appendingPathComponent(".gemini/antigravity-ide/brain"),
            home.appendingPathComponent(".gemini/antigravity-cli/brain")
        ]
        // External host discovery (T3 Code & Orca) if present
        let t3Base = home.appendingPathComponent(".t3/userdata/providers/antigravity")
        if let entries = try? FileManager.default.contentsOfDirectory(at: t3Base, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
            for e in entries {
                let candidate = e.appendingPathComponent("antigravity-acp/brain")
                if FileManager.default.fileExists(atPath: candidate.path) {
                    roots.append(candidate)
                }
            }
        }
        for sub in ["agy-sessions", "antigravity-chat"] {
            let orcaBase = home.appendingPathComponent("Library/Application Support/orca/\(sub)")
            if let entries = try? FileManager.default.contentsOfDirectory(at: orcaBase, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
                for e in entries {
                    let candidate = e.appendingPathComponent("brain")
                    if FileManager.default.fileExists(atPath: candidate.path) {
                        roots.append(candidate)
                    }
                }
            }
        }
        return roots
    }

    public static func discoverTranscripts(
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        extraRoots: [URL] = []
    ) -> [URL] {
        let fm = FileManager.default
        let roots = defaultBrainRoots(home: home) + extraRoots
        var seen = Set<String>()
        var files: [URL] = []
        for root in roots {
            guard fm.fileExists(atPath: root.path),
                  let entries = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else {
                continue
            }
            for entry in entries {
                let transcript = entry.appendingPathComponent(".system_generated/logs/transcript.jsonl")
                let std = transcript.standardizedFileURL.path
                if fm.fileExists(atPath: std), seen.insert(std).inserted {
                    files.append(transcript)
                }
            }
        }
        return files.sorted { $0.path < $1.path }
    }

    /// Loads `conversation_id -> normalized workspace path` read-only from `conversation_summaries.db`.
    public static func loadWorkspaceMap(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> [String: String] {
        let dbPaths = [
            home.appendingPathComponent(".gemini/antigravity/conversation_summaries.db"),
            home.appendingPathComponent(".gemini/antigravity-ide/conversation_summaries.db"),
            home.appendingPathComponent(".gemini/antigravity-cli/conversation_summaries.db")
        ]
        var result: [String: String] = [:]
        for url in dbPaths where FileManager.default.fileExists(atPath: url.path) {
            var db: OpaquePointer?
            guard sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let db else {
                if let db { sqlite3_close(db) }
                continue
            }
            defer { sqlite3_close(db) }
            sqlite3_busy_timeout(db, 1000)

            let sql = "SELECT conversation_id, workspace_uris FROM conversation_summaries WHERE workspace_uris IS NOT NULL AND workspace_uris != '';"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { continue }
            defer { sqlite3_finalize(stmt) }
            while sqlite3_step(stmt) == SQLITE_ROW {
                guard let cidPtr = sqlite3_column_text(stmt, 0),
                      let uriPtr = sqlite3_column_text(stmt, 1) else { continue }
                let cid = String(cString: cidPtr)
                let rawURIs = String(cString: uriPtr)
                if let resolved = Self.extractPrimaryWorkspace(from: rawURIs, home: home) {
                    result[cid] = resolved
                }
            }
        }
        return result
    }

    private static func extractPrimaryWorkspace(from raw: String, home: URL) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let candidate: String
        if trimmed.hasPrefix("["),
           let data = trimmed.data(using: .utf8),
           let arr = try? JSONSerialization.jsonObject(with: data) as? [String],
           let first = arr.first(where: { !$0.isEmpty }) {
            candidate = first
        } else {
            candidate = trimmed
        }
        var path = candidate
        if let u = URL(string: candidate), u.isFileURL {
            path = u.path
        } else if path.hasPrefix("file://") {
            path = String(path.dropFirst("file://".count)).removingPercentEncoding ?? path
        }
        // Normalize Antigravity git worktrees back to parent repo name
        let worktreePrefix = home.appendingPathComponent(".gemini/antigravity/worktrees/").path + "/"
        if path.hasPrefix(worktreePrefix) {
            let rel = String(path.dropFirst(worktreePrefix.count))
            if let repo = rel.split(separator: "/").first {
                return String(repo)
            }
        }
        return path.isEmpty ? nil : path
    }

    static func isUnchanged(_ url: URL, since cursor: FileCursor?) -> Bool {
        guard let cursor, let st = statFile(at: url.path) else { return false }
        return cursor.dev == st.dev && cursor.ino == st.ino && cursor.fileSize == st.size && cursor.mtimeNs == st.mtimeNs
    }

    public func parseFile(
        at url: URL,
        previousCursor: FileCursor?,
        workspaceMap: [String: String] = [:]
    ) throws -> AntigravityParsedBatch? {
        guard let st = Self.statFile(at: url.path) else { return nil }
        if Self.isUnchanged(url, since: previousCursor) { return nil }

        // .../brain/<conversation_id>/.system_generated/logs/transcript.jsonl
        let sessionId = url
            .deletingLastPathComponent() // logs
            .deletingLastPathComponent() // .system_generated
            .deletingLastPathComponent() // <conversation_id>
            .lastPathComponent
        let workspacePath = workspaceMap[sessionId]

        let fd = Darwin.open(url.path, O_RDONLY)
        guard fd >= 0 else {
            if errno == ENOENT { return nil }
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        defer { Darwin.close(fd) }

        var eventsByKey: [String: UsageEvent] = [:]
        var lastSeenModel: String?
        var pendingTurns = 0
        var lineIndex = 0
        var readBuf = [UInt8](repeating: 0, count: 65_536)
        var lineBuf: [UInt8] = []
        lineBuf.reserveCapacity(4096)

        func processLine(_ bytes: UnsafeRawBufferPointer) {
            lineIndex += 1
            guard let base = bytes.baseAddress, bytes.count > 2 else { return }
            let mayMatter = Self.lineMayMatter(bytes)
            guard mayMatter else { return }
            autoreleasepool {
                let data = Data(bytesNoCopy: UnsafeMutableRawPointer(mutating: base), count: bytes.count, deallocator: .none)
                guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }

                if let model = (obj["model"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !model.isEmpty {
                    lastSeenModel = model
                }

                let typeStr = (obj["type"] as? String) ?? ""
                if typeStr == "USER_INPUT" {
                    pendingTurns += 1
                    return
                }

                guard let ts = PulseDateHelpers.parseISO8601(obj["created_at"] as? String)
                        ?? PulseDateHelpers.parseISO8601(obj["timestamp"] as? String) else {
                    return
                }

                let stepID: String
                if let si = obj["step_index"] as? Int {
                    stepID = String(si)
                } else if let si64 = obj["step_index"] as? Int64 {
                    stepID = String(si64)
                } else if let ss = obj["step_index"] as? String, !ss.isEmpty {
                    stepID = ss
                } else if let n = obj["step_index"] as? NSNumber {
                    stepID = String(n.int64Value)
                } else if let legacy = obj["step_id"] as? String, !legacy.isEmpty {
                    stepID = legacy
                } else {
                    stepID = "line-\(lineIndex)"
                }

                // Support both real top-level Antigravity fields and legacy nested `usage` fallback.
                let usageDict = (obj["usage"] as? [String: Any]) ?? obj
                let freshInput = Self.int64(obj["input_tokens"] ?? usageDict["input_tokens"])
                let cacheRead = Self.int64(obj["cache_read_tokens"] ?? usageDict["cache_read_tokens"])
                let output = Self.int64(obj["output_tokens"] ?? usageDict["output_tokens"])
                let reasoning = Self.int64(obj["thought_tokens"] ?? obj["thinking_tokens"] ?? usageDict["thought_tokens"] ?? usageDict["thinking_tokens"])
                let totalInput = freshInput + cacheRead
                let total = totalInput + output
                guard total > 0 else { return }

                let trimmedModel = (obj["model"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                let model = (trimmedModel?.isEmpty == false ? trimmedModel : nil)
                    ?? lastSeenModel
                    ?? "Gemini"
                let turnsForEvent = pendingTurns
                pendingTurns = 0

                let dedupKey = "\(sessionId)|\(stepID)"
                let existing = eventsByKey[dedupKey]
                let mergedTurns = (existing?.turnCount ?? 0) + turnsForEvent
                let ev = UsageEvent(
                    eventId: "agy:\(sessionId):\(stepID)",
                    provider: .antigravity,
                    accountHash: "default",
                    sourceKind: "antigravity_transcript",
                    sessionId: sessionId,
                    turnId: stepID,
                    projectPath: workspacePath,
                    modelId: model,
                    timestamp: ts,
                    localDay: PulseDateHelpers.localDayString(from: ts, calendar: calendar),
                    localHour: PulseDateHelpers.localHour(from: ts, calendar: calendar),
                    inputTokens: totalInput,
                    cachedInputTokens: cacheRead,
                    cacheWriteTokens: 0,
                    outputTokens: output,
                    reasoningOutputTokens: reasoning,
                    totalTokens: total,
                    reasoningIncludedInOutput: true,
                    turnCount: mergedTurns
                )
                if let existing {
                    if ev.totalTokens >= existing.totalTokens {
                        eventsByKey[dedupKey] = ev
                    } else if turnsForEvent > 0 {
                        eventsByKey[dedupKey] = UsageEvent(
                            eventId: existing.eventId,
                            provider: existing.provider,
                            accountHash: existing.accountHash,
                            sourceKind: existing.sourceKind,
                            sessionId: existing.sessionId,
                            turnId: existing.turnId,
                            projectPath: existing.projectPath,
                            modelId: existing.modelId,
                            timestamp: existing.timestamp,
                            localDay: existing.localDay,
                            localHour: existing.localHour,
                            inputTokens: existing.inputTokens,
                            cachedInputTokens: existing.cachedInputTokens,
                            cacheWriteTokens: existing.cacheWriteTokens,
                            outputTokens: existing.outputTokens,
                            reasoningOutputTokens: existing.reasoningOutputTokens,
                            totalTokens: existing.totalTokens,
                            reasoningIncludedInOutput: existing.reasoningIncludedInOutput,
                            turnCount: mergedTurns
                        )
                    }
                } else {
                    eventsByKey[dedupKey] = ev
                }
            }
        }

        // Constant-RAM chunked reader skipping oversized lines without retaining conversation bodies.
        var skippingLine = false
        let maxLineBytes = 2 * 1024 * 1024
        readBuf.withUnsafeMutableBufferPointer { rawBuf in
            guard let base = rawBuf.baseAddress else { return }
            while true {
                let n = Darwin.read(fd, base, 65_536)
                if n <= 0 {
                    if n < 0 && errno == EINTR { continue }
                    break
                }
                var offset = 0
                while offset < n {
                    if let nlPtr = memchr(base + offset, 0x0A, n - offset) {
                        let nlIdx = base.distance(to: nlPtr.assumingMemoryBound(to: UInt8.self))
                        if !skippingLine {
                            let segLen = nlIdx - offset
                            if lineBuf.count + segLen <= maxLineBytes {
                                lineBuf.append(contentsOf: UnsafeBufferPointer(start: base + offset, count: segLen))
                                lineBuf.withUnsafeBytes { processLine($0) }
                            }
                            if lineBuf.capacity > 65_536 {
                                lineBuf.removeAll(keepingCapacity: false)
                            } else {
                                lineBuf.removeAll(keepingCapacity: true)
                            }
                        }
                        skippingLine = false
                        offset = nlIdx + 1
                    } else {
                        if !skippingLine {
                            let segLen = n - offset
                            if lineBuf.count + segLen <= maxLineBytes {
                                lineBuf.append(contentsOf: UnsafeBufferPointer(start: base + offset, count: segLen))
                            } else {
                                skippingLine = true
                                lineBuf.removeAll(keepingCapacity: false)
                            }
                        }
                        offset = n
                    }
                }
            }
        }
        if !skippingLine && !lineBuf.isEmpty {
            lineBuf.withUnsafeBytes { processLine($0) }
        }

        let sorted = eventsByKey.values.sorted { $0.timestamp < $1.timestamp }
        let cursor = FileCursor(
            filePath: url.path,
            provider: .antigravity,
            dev: st.dev,
            ino: st.ino,
            byteOffset: st.size,
            fileSize: st.size,
            mtimeNs: st.mtimeNs,
            hasTUR: false,
            lastModel: lastSeenModel,
            lastCwd: workspacePath,
            updatedAt: Date()
        )
        return AntigravityParsedBatch(events: sorted, updatedCursor: cursor, sessionId: sessionId)
    }

    private static let matchNeedles: [[UInt8]] = [
        Array("input_tokens".utf8),
        Array("output_tokens".utf8),
        Array("USER_INPUT".utf8),
        Array("\"model\"".utf8)
    ]

    private static func lineMayMatter(_ bytes: UnsafeRawBufferPointer) -> Bool {
        guard let base = bytes.bindMemory(to: UInt8.self).baseAddress else { return false }
        let len = bytes.count
        for needle in matchNeedles {
            let nlen = needle.count
            guard nlen <= len else { continue }
            let first = needle[0]
            var i = 0
            while i <= len - nlen {
                if base[i] == first {
                    var ok = true
                    var j = 1
                    while j < nlen {
                        if base[i + j] != needle[j] { ok = false; break }
                        j += 1
                    }
                    if ok { return true }
                }
                i += 1
            }
        }
        return false
    }

    private static func int64(_ any: Any?) -> Int64 {
        if let n = any as? NSNumber { return max(0, n.int64Value) }
        if let s = any as? String, let v = Int64(s) { return max(0, v) }
        return 0
    }

    private struct FileStat {
        let dev: Int64
        let ino: Int64
        let size: Int64
        let mtimeNs: Int64
    }

    private static func statFile(at path: String) -> FileStat? {
        var st = stat()
        guard stat(path, &st) == 0 else { return nil }
        let mtimeNs = Int64(st.st_mtimespec.tv_sec) * 1_000_000_000 + Int64(st.st_mtimespec.tv_nsec)
        return FileStat(dev: Int64(st.st_dev), ino: Int64(st.st_ino), size: Int64(st.st_size), mtimeNs: mtimeNs)
    }
}
