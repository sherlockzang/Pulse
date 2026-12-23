import Darwin
import Foundation

public struct DshParsedBatch: Sendable {
    public let events: [UsageEvent]
    public let claimedMessageOwners: [String: String]
    public let updatedCursor: FileCursor
    public let sessionId: String
}

/// Constant-RAM streaming scanner for DeepSeek Harness (`dsh`) sessions.
///
/// Verified against `TokenTracker/src/lib/rollout.js` (L26014–27465) & `dsh-session.js`:
/// - Paths: `<dshHome>/sessions/<project-key>/<session-id>/session[.vN].jsonl[.zstd]`
/// - Multi-artifact canonical pick per session dir: newest `mtimeMs` -> highest `.vN` -> `.zstd` over `.jsonl`
/// - Concatenated multi-frame `.zstd` streamed via `SystemZstdDecompressor.streamChunks` (constant 64 KB RAM)
/// - CRITICAL disjoint token semantics:
///   - `inputTokens` is fresh uncached ONLY (excludes `cacheReadTokens` & `cacheWriteTokens`)
///   - `reasoningTokens` is separate from `outputTokens`
///   - Pulse `UsageEvent`: `inputTokens = rawIn + cacheRead + cacheWrite`, `reasoningIncludedInOutput = false`,
///     `totalTokens = rawIn + cacheRead + cacheWrite + output + reasoning`
/// - Deduplicates forks via `session/end-seed` (`inherited: true`), legacy `seedLength`, and `messageOwners` ledger.
public struct DeepSeekHarnessParser: Sendable {
    public let calendar: Calendar
    public let zstd: (any ZstdDecompressing)?

    public init(calendar: Calendar = .current, zstd: (any ZstdDecompressing)? = nil) {
        self.calendar = calendar
        self.zstd = zstd
    }

    private static let minTimestampMs: Double = 1_577_836_800_000 // 2020-01-01T00:00:00Z
    private static let maxLineBytes = 4 * 1024 * 1024

    public static func defaultDshHome(
        env: [String: String] = ProcessInfo.processInfo.environment,
        home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> URL {
        if let override = env["TOKENTRACKER_DSH_HOME"], !override.isEmpty {
            return URL(fileURLWithPath: override)
        }
        if let dsh = env["DSH_HOME"], !dsh.isEmpty {
            return URL(fileURLWithPath: dsh)
        }
        return home.appendingPathComponent(".dsh")
    }

    /// Selects one canonical transcript per session directory: highest mtimeMs -> highest `.vN` -> `.zstd` over `.jsonl`.
    public static func discoverSessionFiles(dshHome: URL = defaultDshHome()) -> [URL] {
        let fm = FileManager.default
        let sessionsRoot = dshHome.appendingPathComponent("sessions")
        guard fm.fileExists(atPath: sessionsRoot.path) else { return [] }

        var bySessionDir: [String: [(url: URL, mtime: TimeInterval, version: Int, isZstd: Bool)]] = [:]
        guard let enumerator = fm.enumerator(
            at: sessionsRoot,
            includingPropertiesForKeys: [.isRegularFileKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }

        for case let url as URL in enumerator {
            let name = url.lastPathComponent
            guard let parsed = parseArtifactName(name) else { continue }
            let attrs = try? url.resourceValues(forKeys: [.contentModificationDateKey])
            let mtime = attrs?.contentModificationDate?.timeIntervalSince1970 ?? 0
            let dir = url.deletingLastPathComponent().standardizedFileURL.path
            bySessionDir[dir, default: []].append((url, mtime, parsed.version, parsed.isZstd))
        }

        return bySessionDir.values.compactMap { candidates in
            candidates.sorted { a, b in
                if a.mtime != b.mtime { return a.mtime > b.mtime }
                if a.version != b.version { return a.version > b.version }
                if a.isZstd != b.isZstd { return a.isZstd }
                return a.url.path > b.url.path
            }.first?.url
        }.sorted { $0.path < $1.path }
    }

    private static func parseArtifactName(_ name: String) -> (version: Int, isZstd: Bool)? {
        // Matches ^session(?:\.v\d+)?\.jsonl(?:\.zstd)?$
        guard name.hasPrefix("session") else { return nil }
        let isZstd: Bool
        let withoutExt: String
        if name.hasSuffix(".jsonl.zstd") {
            isZstd = true
            withoutExt = String(name.dropLast(".jsonl.zstd".count))
        } else if name.hasSuffix(".jsonl") {
            isZstd = false
            withoutExt = String(name.dropLast(".jsonl".count))
        } else {
            return nil
        }
        let remainder = String(withoutExt.dropFirst("session".count))
        if remainder.isEmpty {
            return (0, isZstd)
        }
        if remainder.hasPrefix(".v"), let v = Int(remainder.dropFirst(2)), v >= 0 {
            return (v, isZstd)
        }
        return nil
    }

    static func isUnchanged(_ url: URL, since cursor: FileCursor?) -> Bool {
        guard let cursor, let st = statFile(at: url.path) else { return false }
        return cursor.dev == st.dev && cursor.ino == st.ino && cursor.fileSize == st.size && cursor.mtimeNs == st.mtimeNs
    }

    public func parseFile(
        at url: URL,
        previousCursor: FileCursor?,
        existingMessageOwners: [String: String] = [:]
    ) throws -> DshParsedBatch? {
        guard let st = Self.statFile(at: url.path) else { return nil }
        if Self.isUnchanged(url, since: previousCursor) { return nil }

        let isZstd = url.lastPathComponent.hasSuffix(".zstd")
        if isZstd && zstd == nil { throw CodexLogError.decompressorUnavailable }

        let fallbackSessionId = Self.stripSessionPrefix(url.deletingLastPathComponent().lastPathComponent)
        var sessionId = fallbackSessionId
        var cwd: String?
        var seedLength: Int64?
        var inheritedThroughLine = 0
        var lastHeaderModel: String?
        var lastStepStartMs: Double?
        var pendingTurns = 0
        var lineIndex = 0

        struct PendingMessage {
            let lineIndex: Int
            let seq: Int64
            let messageKey: String
            let event: UsageEvent
        }
        var candidatesByMsgKey: [String: PendingMessage] = [:]
        var claimedOwners: [String: String] = [:]

        func processLine(_ bytes: UnsafeRawBufferPointer) {
            lineIndex += 1
            guard let base = bytes.baseAddress, bytes.count > 2 else { return }
            guard Self.lineMayMatter(bytes) else { return }
            let currentLine = lineIndex
            autoreleasepool {
                let data = Data(bytesNoCopy: UnsafeMutableRawPointer(mutating: base), count: bytes.count, deallocator: .none)
                guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let type = obj["type"] as? String else { return }
                let payload = (obj["data"] as? [String: Any]) ?? obj
                let seq = Self.int64(obj["seq"])

                switch type {
                case "session", "session/start":
                    if let rawId = (obj["id"] as? String) ?? (payload["id"] as? String) ?? (payload["sessionId"] as? String),
                       !rawId.isEmpty {
                        sessionId = Self.stripSessionPrefix(rawId)
                    }
                    if let rawCwd = (obj["cwd"] as? String) ?? (payload["cwd"] as? String) {
                        let t = rawCwd.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !t.isEmpty { cwd = t }
                    }
                    if let sl = payload["seedLength"] as? NSNumber {
                        seedLength = sl.int64Value
                    } else if let sl = obj["seedLength"] as? NSNumber {
                        seedLength = sl.int64Value
                    }

                case "session/end-seed":
                    if (payload["inherited"] as? Bool) == true || (obj["inherited"] as? Bool) == true {
                        inheritedThroughLine = currentLine
                    }

                case "request/header":
                    if let header = payload["header"] as? [String: Any],
                       let config = header["config"] as? [String: Any],
                       let m = config["model"] as? String {
                        let norm = Self.normalizeModelName(m)
                        if !norm.isEmpty { lastHeaderModel = norm }
                    }

                case "step/start":
                    lastStepStartMs = Self.timestampMs(obj, payload: payload)

                case "user/message":
                    if currentLine <= inheritedThroughLine { return }
                    if let sl = seedLength, seq > 0 && seq < sl { return }
                    let role = payload["role"] as? String
                    let source = payload["source"] as? [String: Any]
                    let sourceKind = source?["kind"] as? String
                    if (role == nil || role == "user") && (sourceKind == nil || sourceKind == "user") {
                        pendingTurns += 1
                    }

                case "assistant/message", "message/assistant":
                    if currentLine <= inheritedThroughLine { return }
                    if let sl = seedLength, seq > 0 && seq < sl { return }
                    guard let tsMs = Self.timestampMs(obj, payload: payload), tsMs >= Self.minTimestampMs else { return }
                    let usage = (payload["usage"] as? [String: Any]) ?? (obj["usage"] as? [String: Any])
                    guard let usage else { return }

                    let rawIn = Self.int64(usage["inputTokens"] ?? usage["input_tokens"])
                    let rawOut = Self.int64(usage["outputTokens"] ?? usage["output_tokens"])
                    let cacheRead = Self.int64(usage["cacheReadTokens"] ?? usage["cache_read_tokens"])
                    let cacheWrite = Self.int64(usage["cacheWriteTokens"] ?? usage["cache_write_tokens"])
                    let reasoning = Self.int64(usage["reasoningTokens"] ?? usage["reasoning_tokens"])
                    let total = rawIn + cacheRead + cacheWrite + rawOut + reasoning
                    guard total > 0 else { return }

                    let messageObj = payload["message"] as? [String: Any]
                    let sourceObj = messageObj?["source"] as? [String: Any]
                    let rawModel = (sourceObj?["model"] as? String)
                        ?? (payload["model"] as? String)
                        ?? lastHeaderModel
                        ?? "deepseek-chat"
                    let model = Self.normalizeModelName(rawModel)
                    let msgId = (messageObj?["id"] as? String) ?? (payload["id"] as? String) ?? "\(sessionId):\(currentLine)"
                    let msgKey = "a:\(msgId)"

                    // Timing metrics from stream chunks (only on non-interrupted, >=200 output+reasoning tokens, 1s..1h)
                    var ttftMs: Int?
                    var genMs: Int?
                    let interrupted = (payload["interrupted"] as? Bool) ?? false
                    if !interrupted, let stream = payload["stream"] as? [[String: Any]], let stepStart = lastStepStartMs {
                        if let firstTok = Self.firstStreamTokenTimeMs(stream) {
                            let ttft = firstTok - stepStart
                            if ttft >= 0 && ttft <= 300_000 {
                                ttftMs = Int(ttft.rounded())
                            }
                            let span = tsMs - firstTok
                            if (rawOut + reasoning) >= 200 && span >= 1_000 && span <= 3_600_000 {
                                genMs = Int(span.rounded())
                            }
                        }
                    }

                    let ts = Date(timeIntervalSince1970: tsMs / 1000.0)
                    let turns = pendingTurns
                    pendingTurns = 0
                    let ev = UsageEvent(
                        eventId: "dsh:\(msgId)",
                        provider: .deepseek,
                        accountHash: "default",
                        sourceKind: "dsh_session",
                        sessionId: sessionId,
                        turnId: msgId,
                        projectPath: cwd,
                        modelId: model.isEmpty ? "deepseek-chat" : model,
                        timestamp: ts,
                        localDay: PulseDateHelpers.localDayString(from: ts, calendar: calendar),
                        localHour: PulseDateHelpers.localHour(from: ts, calendar: calendar),
                        // Maintain Pulse invariant: inputTokens = fresh + cacheRead + cacheWrite
                        inputTokens: rawIn + cacheRead + cacheWrite,
                        cachedInputTokens: cacheRead,
                        cacheWriteTokens: cacheWrite,
                        outputTokens: rawOut,
                        reasoningOutputTokens: reasoning,
                        totalTokens: total,
                        reasoningIncludedInOutput: false,
                        turnCount: turns,
                        ttftMs: ttftMs,
                        generationMs: genMs
                    )
                    let pending = PendingMessage(lineIndex: currentLine, seq: seq, messageKey: msgKey, event: ev)
                    if let existing = candidatesByMsgKey[msgKey] {
                        if ev.totalTokens >= existing.event.totalTokens {
                            candidatesByMsgKey[msgKey] = pending
                        }
                    } else {
                        candidatesByMsgKey[msgKey] = pending
                    }

                default:
                    break
                }
            }
        }

        // Stream chunks in constant 64 KB RAM
        var lineBuf: [UInt8] = []
        lineBuf.reserveCapacity(4096)
        var skippingLine = false

        func feedChunk(_ chunk: UnsafeBufferPointer<UInt8>) {
            guard let base = chunk.baseAddress else { return }
            let n = chunk.count
            var offset = 0
            while offset < n {
                if let nlPtr = memchr(base + offset, 0x0A, n - offset) {
                    let nlIdx = base.distance(to: nlPtr.assumingMemoryBound(to: UInt8.self))
                    if !skippingLine {
                        let segLen = nlIdx - offset
                        if lineBuf.count + segLen <= Self.maxLineBytes {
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
                        if lineBuf.count + segLen <= Self.maxLineBytes {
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

        if isZstd, let zstd {
            try zstd.streamChunks(url: url, onChunk: feedChunk)
        } else {
            let fd = Darwin.open(url.path, O_RDONLY)
            guard fd >= 0 else {
                if errno == ENOENT { return nil }
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            defer { Darwin.close(fd) }
            var readBuf = [UInt8](repeating: 0, count: 65_536)
            readBuf.withUnsafeMutableBufferPointer { rawBuf in
                guard let base = rawBuf.baseAddress else { return }
                while true {
                    let n = Darwin.read(fd, base, 65_536)
                    if n <= 0 {
                        if n < 0 && errno == EINTR { continue }
                        break
                    }
                    feedChunk(UnsafeBufferPointer(start: base, count: n))
                }
            }
        }
        if !skippingLine && !lineBuf.isEmpty {
            lineBuf.withUnsafeBytes { processLine($0) }
        }

        // Filter out replayed parent events (inheritedThroughLine, seedLength, global messageOwners ledger)
        var finalEvents: [UsageEvent] = []
        finalEvents.reserveCapacity(candidatesByMsgKey.count)
        for pending in candidatesByMsgKey.values {
            if pending.lineIndex <= inheritedThroughLine { continue }
            if let sl = seedLength, pending.seq > 0 && pending.seq < sl { continue }
            if let owner = existingMessageOwners[pending.messageKey], owner != sessionId {
                continue
            }
            claimedOwners[pending.messageKey] = sessionId
            finalEvents.append(pending.event)
        }
        finalEvents.sort { $0.timestamp < $1.timestamp }

        let cursor = FileCursor(
            filePath: url.path,
            provider: .deepseek,
            dev: st.dev,
            ino: st.ino,
            byteOffset: st.size,
            fileSize: st.size,
            mtimeNs: st.mtimeNs,
            hasTUR: false,
            lastModel: lastHeaderModel,
            lastCwd: cwd,
            updatedAt: Date()
        )
        return DshParsedBatch(
            events: finalEvents,
            claimedMessageOwners: claimedOwners,
            updatedCursor: cursor,
            sessionId: sessionId
        )
    }

    public static func normalizeModelName(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let slash = trimmed.lastIndex(of: "/") {
            return String(trimmed[trimmed.index(after: slash)...])
        }
        return trimmed
    }

    private static func stripSessionPrefix(_ raw: String) -> String {
        raw.hasPrefix("session-") ? String(raw.dropFirst("session-".count)) : raw
    }

    private static func timestampMs(_ obj: [String: Any], payload: [String: Any]) -> Double? {
        for candidate in [obj["time"], obj["timestamp"], payload["time"], payload["timestamp"]] {
            if let n = candidate as? NSNumber {
                let d = n.doubleValue
                if d.isFinite && d > 0 { return d }
            }
            if let s = candidate as? String {
                if let d = Double(s), d.isFinite && d > 0 { return d }
                if let date = PulseDateHelpers.parseISO8601(s) {
                    return date.timeIntervalSince1970 * 1000.0
                }
            }
        }
        return nil
    }

    private static func firstStreamTokenTimeMs(_ stream: [[String: Any]]) -> Double? {
        for item in stream {
            let t = item["type"] as? String
            if t == "chunk", let chunk = item["chunk"] as? [String: Any],
               let ct = chunk["type"] as? String,
               ct == "text-delta" || ct == "reasoning-delta" || ct == "tool-call-delta" {
                if let ms = (item["time"] as? NSNumber)?.doubleValue, ms.isFinite {
                    return ms
                }
            } else if t == "text-chunks" || t == "reasoning-chunks" || t == "tool-call-chunks" {
                if let ms = (item["time0"] as? NSNumber)?.doubleValue, ms.isFinite {
                    return ms
                }
            }
        }
        return nil
    }

    private static let matchNeedles: [[UInt8]] = [
        Array("\"session\"".utf8),
        Array("session/start".utf8),
        Array("session/end-seed".utf8),
        Array("request/header".utf8),
        Array("assistant/message".utf8),
        Array("message/assistant".utf8),
        Array("user/message".utf8),
        Array("step/start".utf8)
    ]

    private static func lineMayMatter(_ bytes: UnsafeRawBufferPointer) -> Bool {
        guard let base = bytes.bindMemory(to: UInt8.self).baseAddress else { return false }
        let len = min(bytes.count, 512)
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
