import Foundation
import Darwin

public protocol ZstdDecompressing: Sendable {
    func streamChunks(url: URL, onChunk: (UnsafeBufferPointer<UInt8>) -> Void) throws
}

public struct CodexParsedBatch: Sendable {
    public let events: [UsageEvent]
    public let quotaSnapshots: [QuotaWindowSnapshot]
    public let updatedCursor: FileCursor
    /// A known file was replaced or truncated and read again from its first byte.
    public let didResetFile: Bool
    /// The batch covers the file from its first byte, so it may restate rows stored earlier.
    public let readFromStart: Bool
    public let foundTUR: Bool
    public let sessionId: String
    /// Every session the file names: its own, the one in its file name and those it was forked from.
    public let namedSessions: Set<String>
}

/// Constant-RAM streaming prefix-filtered scanner for both plain `.jsonl` and `.jsonl.zst`.
///
/// Memory guarantee:
/// - Reads fixed 64 KB chunks.
/// - Inspects only the first 512 bytes of each line. If none of the target event tokens
///   appear in that prefix (~95% of lines, including multi-MB `response_item`/base64 payloads),
///   transitions to `.skippingToNewline` and skips forward via `memchr` with zero copying.
/// - Only matching lines are collected into a single reusable `[UInt8]` buffer (hard-capped at 4 MB;
///   capacity shrunk back when a line exceeds 64 KB).
private struct StreamingLineScanner {
    static let prefixLimit = 512
    static let maxMatchedLineBytes = 4 * 1024 * 1024
    static let shrinkThresholdBytes = 65_536

    enum Mode {
        case collectingPrefix
        case collectingMatched
        case skippingToNewline
    }

    var mode: Mode = .collectingPrefix
    var lineBuffer: [UInt8] = []
    var currentLineByteLength: Int64 = 0
    var consumedBytes: Int64 = 0
    var lineIndex: Int = 0

    init(firstLineIndex: Int = 0) {
        lineIndex = firstLineIndex
        lineBuffer.reserveCapacity(4096)
    }

    mutating func feed(
        _ chunk: UnsafeBufferPointer<UInt8>,
        onMatchedLine: (_ bytes: UnsafeMutableRawPointer, _ length: Int, _ lineIndex: Int) -> Void
    ) {
        guard let base = chunk.baseAddress, chunk.count > 0 else { return }
        let total = chunk.count
        var pos = 0

        while pos < total {
            let remaining = total - pos
            let nlPtr = memchr(base.advanced(by: pos), 0x0A, remaining)
            let hasNewline = nlPtr != nil
            let segLen: Int
            if let nlPtr {
                segLen = base.advanced(by: pos).distance(to: nlPtr.assumingMemoryBound(to: UInt8.self))
            } else {
                segLen = remaining
            }

            switch mode {
            case .skippingToNewline:
                currentLineByteLength += Int64(segLen)
                if hasNewline {
                    consumedBytes += currentLineByteLength + 1
                    currentLineByteLength = 0
                    lineIndex += 1
                    mode = .collectingPrefix
                    lineBuffer.removeAll(keepingCapacity: true)
                    pos += segLen + 1
                } else {
                    pos = total
                }

            case .collectingPrefix:
                let neededForPrefix = max(0, Self.prefixLimit - lineBuffer.count)
                let copyCount = min(segLen, neededForPrefix)
                if copyCount > 0 {
                    lineBuffer.append(contentsOf: UnsafeBufferPointer(start: base.advanced(by: pos), count: copyCount))
                    currentLineByteLength += Int64(copyCount)
                    pos += copyCount
                }

                if hasNewline && copyCount == segLen {
                    // Entire short line fit inside prefix window
                    consumedBytes += currentLineByteLength + 1
                    currentLineByteLength = 0
                    lineIndex += 1
                    emitIfMatches(onMatchedLine: onMatchedLine)
                    pos += 1
                    continue
                }

                if lineBuffer.count >= Self.prefixLimit {
                    let matches = lineBuffer.withUnsafeBytes { CodexJSONLParser.rawSliceMayMatter($0) }
                    if matches {
                        mode = .collectingMatched
                        // Continue loop without skipping remaining bytes on this line
                    } else {
                        lineBuffer.removeAll(keepingCapacity: true)
                        mode = .skippingToNewline
                    }
                } else {
                    // End of chunk without newline and prefix not yet full
                    break
                }

            case .collectingMatched:
                if lineBuffer.count + segLen <= Self.maxMatchedLineBytes {
                    lineBuffer.append(contentsOf: UnsafeBufferPointer(start: base.advanced(by: pos), count: segLen))
                    currentLineByteLength += Int64(segLen)
                } else {
                    // Oversized matched line safety valve: drop to prevent OOM
                    lineBuffer.removeAll(keepingCapacity: false)
                    currentLineByteLength += Int64(segLen)
                    mode = .skippingToNewline
                    if hasNewline {
                        consumedBytes += currentLineByteLength + 1
                        currentLineByteLength = 0
                        lineIndex += 1
                        mode = .collectingPrefix
                        pos += segLen + 1
                    } else {
                        pos = total
                    }
                    continue
                }

                if hasNewline {
                    consumedBytes += currentLineByteLength + 1
                    currentLineByteLength = 0
                    lineIndex += 1
                    emitLineBuffer(onMatchedLine: onMatchedLine)
                    mode = .collectingPrefix
                    pos += segLen + 1
                } else {
                    pos = total
                }
            }
        }
    }

    mutating func finishEOF(
        allowPartialTrailingLine: Bool,
        onMatchedLine: (_ bytes: UnsafeMutableRawPointer, _ length: Int, _ lineIndex: Int) -> Void
    ) {
        guard allowPartialTrailingLine else { return }
        if (mode == .collectingPrefix || mode == .collectingMatched) && !lineBuffer.isEmpty {
            consumedBytes += currentLineByteLength
            currentLineByteLength = 0
            lineIndex += 1
            emitIfMatches(onMatchedLine: onMatchedLine)
        }
    }

    private mutating func emitIfMatches(
        onMatchedLine: (_ bytes: UnsafeMutableRawPointer, _ length: Int, _ lineIndex: Int) -> Void
    ) {
        let shouldParse = lineBuffer.withUnsafeBytes { raw in
            let prefixLen = min(raw.count, Self.prefixLimit)
            return CodexJSONLParser.rawSliceMayMatter(UnsafeRawBufferPointer(start: raw.baseAddress, count: prefixLen))
        }
        if shouldParse {
            emitLineBuffer(onMatchedLine: onMatchedLine)
        } else {
            resetBuffer()
        }
    }

    private mutating func emitLineBuffer(
        onMatchedLine: (_ bytes: UnsafeMutableRawPointer, _ length: Int, _ lineIndex: Int) -> Void
    ) {
        var trimLen = lineBuffer.count
        while trimLen > 0 && (lineBuffer[trimLen - 1] == 0x0A || lineBuffer[trimLen - 1] == 0x0D) {
            trimLen -= 1
        }
        if trimLen > 0 {
            let currentIdx = lineIndex
            lineBuffer.withUnsafeMutableBytes { raw in
                guard let base = raw.baseAddress else { return }
                onMatchedLine(base, trimLen, currentIdx)
            }
        }
        resetBuffer()
    }

    private mutating func resetBuffer() {
        let hadSpike = lineBuffer.capacity > Self.shrinkThresholdBytes
        lineBuffer.removeAll(keepingCapacity: !hadSpike)
    }
}

public enum CodexLogError: Error, LocalizedError, Sendable {
    case decompressorUnavailable
    public var errorDescription: String? { "没有可用的 zstd，无法读取归档日志" }
}

/// Parser context at the end of a read. An appended log continues exactly where it stopped.
struct CodexResumeState: Codable, Equatable, Sendable {
    var sessionId: String?
    var effort: String?
    var serviceTier: String?
    var pendingTurns = 0
    var pendingCompactions = 0
    var pendingCompactionNotices: Int?
    var lineIndex = 0

    init() {}
    init?(_ text: String?) {
        guard let data = text?.data(using: .utf8),
              let state = try? JSONDecoder().decode(Self.self, from: data) else { return nil }
        self = state
    }
    var text: String? { (try? JSONEncoder().encode(self)).flatMap { String(data: $0, encoding: .utf8) } }
}

/// Incremental, zero-double-counting, constant-RAM parser for Codex CLI / Desktop rollout JSONL (and .jsonl.zst).
///
/// Key verified invariants (2026-12-19):
/// - Primary source: `token_usage_record` (per-request, globally unique `response_id`).
/// - Fallback source: `event_msg:token_count` ONLY when the file has ZERO `token_usage_record` rows.
///   Uses `last_token_usage` first (immune to interleaved multi-stream `total_token_usage` counter jumps!).
/// - `cached_input_tokens` is nested INSIDE `input_tokens` (`freshInput = max(0, input - cached)`).
/// - `reasoning_output_tokens` is nested INSIDE `output_tokens` (never double-counted).
/// - `rate_limits` inside `event_msg:token_count` is parsed independently into `QuotaWindowSnapshot` rows.
public struct CodexJSONLParser: Sendable {
    public let calendar: Calendar
    public let zstd: (any ZstdDecompressing)?

    public init(calendar: Calendar = .current, zstd: (any ZstdDecompressing)? = nil) {
        self.calendar = calendar
        self.zstd = zstd
    }

    public static func defaultSessionRoots(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> [URL] {
        let codexHome: URL
        if let env = ProcessInfo.processInfo.environment["CODEX_HOME"], !env.isEmpty {
            codexHome = URL(fileURLWithPath: env)
        } else {
            codexHome = home.appendingPathComponent(".codex")
        }
        var roots = [
            codexHome.appendingPathComponent("sessions"),
            codexHome.appendingPathComponent("archived_sessions")
        ]
        let apiHome = home.appendingPathComponent(".codex-api")
        if FileManager.default.fileExists(atPath: apiHome.path) {
            roots.append(apiHome.appendingPathComponent("sessions"))
            roots.append(apiHome.appendingPathComponent("archived_sessions"))
        }
        return roots.map { $0.resolvingSymlinksInPath().standardizedFileURL }
    }

    /// Discovers rollout `.jsonl` and `.jsonl.zst` files, preferring plain `.jsonl` when both exist at the same logical path.
    public static func discoverRolloutFiles(in roots: [URL]) -> [URL] {
        let fm = FileManager.default
        var byLogicalPath: [String: URL] = [:]
        var seen = Set<String>()
        for candidate in roots {
            let root = candidate.resolvingSymlinksInPath().standardizedFileURL
            guard seen.insert(root.path).inserted, fm.fileExists(atPath: root.path) else { continue }
            guard let enumerator = fm.enumerator(
                at: root,
                includingPropertiesForKeys: [.isRegularFileKey],
                options: [.skipsHiddenFiles]
            ) else { continue }
            for case let url as URL in enumerator {
                let name = url.lastPathComponent
                guard name.hasPrefix("rollout-"),
                      url.pathExtension == "jsonl" || name.hasSuffix(".jsonl.zst") else { continue }
                let logical = (url.pathExtension == "zst" ? url.deletingPathExtension() : url).standardizedFileURL.path
                if let existing = byLogicalPath[logical] {
                    if existing.pathExtension == "zst" && url.pathExtension == "jsonl" {
                        byLogicalPath[logical] = url
                    }
                } else {
                    byLogicalPath[logical] = url
                }
            }
        }
        return byLogicalPath.values.sorted { $0.path < $1.path }
    }

    /// Cheap check on file metadata only. Nothing is opened or decompressed.
    public static func isUnchanged(_ url: URL, since cursor: FileCursor?) -> Bool {
        guard let cursor, let stat = statFile(at: url.path) else { return false }
        return cursor.dev == stat.dev && cursor.ino == stat.ino
            && cursor.fileSize == stat.size && cursor.mtimeNs == stat.mtimeNs
    }

    public func parseFile(at url: URL, previousCursor: FileCursor?) throws -> CodexParsedBatch? {
        if url.pathExtension == "zst" {
            return try parseCompressedFile(at: url, previousCursor: previousCursor)
        }
        return try parsePlainFile(at: url, previousCursor: previousCursor)
    }

    private func parseCompressedFile(at url: URL, previousCursor: FileCursor?) throws -> CodexParsedBatch? {
        guard let stat = Self.statFile(at: url.path) else { return nil }
        if let prev = previousCursor,
           prev.dev == stat.dev, prev.ino == stat.ino,
           prev.fileSize == stat.size, prev.mtimeNs == stat.mtimeNs {
            return nil // unchanged
        }
        guard let zstd else { throw CodexLogError.decompressorUnavailable }

        let sessionIdFallback = Self.sessionIdFromFilename(url)
        var state = ParserState.empty
        state.sessionId = sessionIdFallback
        var turEvents: [UsageEvent] = []
        var fallbackTCEvents: [UsageEvent] = []
        var quotas: [QuotaWindowSnapshot] = []
        var sawTURInChunk = false
        var scanner = StreamingLineScanner()

        try zstd.streamChunks(url: url) { chunk in
            scanner.feed(chunk) { bytes, length, idx in
                autoreleasepool {
                    self.processJSONLine(
                        bytes: bytes,
                        length: length,
                        sessionId: sessionIdFallback,
                        lineIndex: idx,
                        state: &state,
                        turEvents: &turEvents,
                        fallbackTCEvents: &fallbackTCEvents,
                        quotas: &quotas,
                        sawTURInChunk: &sawTURInChunk
                    )
                }
            }
        }
        scanner.finishEOF(allowPartialTrailingLine: true) { bytes, length, idx in
            autoreleasepool {
                self.processJSONLine(
                    bytes: bytes,
                    length: length,
                    sessionId: sessionIdFallback,
                    lineIndex: idx,
                    state: &state,
                    turEvents: &turEvents,
                    fallbackTCEvents: &fallbackTCEvents,
                    quotas: &quotas,
                    sawTURInChunk: &sawTURInChunk
                )
            }
        }

        let finalHasTUR = state.hasTUR || sawTURInChunk
        let events = fallbackTCEvents + turEvents
        let cursor = FileCursor(
            filePath: url.path,
            provider: .codex,
            dev: stat.dev,
            ino: stat.ino,
            byteOffset: stat.size,
            fileSize: stat.size,
            mtimeNs: stat.mtimeNs,
            hasTUR: finalHasTUR,
            lastTotalIn: state.lastTotalIn,
            lastTotalCached: state.lastTotalCached,
            lastTotalOut: state.lastTotalOut,
            lastTotalReasoning: state.lastTotalReasoning,
            lastTotalAll: state.lastTotalAll,
            lastModel: state.currentModel,
            lastCwd: state.currentCwd,
            lastAccountHash: state.accountHash,
            resumeState: state.resume(lineIndex: scanner.lineIndex).text,
            updatedAt: Date()
        )
        return CodexParsedBatch(
            events: events,
            quotaSnapshots: Self.deduplicateQuotasPerFile(quotas),
            updatedCursor: cursor,
            didResetFile: previousCursor != nil,
            readFromStart: true,
            foundTUR: finalHasTUR,
            sessionId: state.sessionId ?? sessionIdFallback,
            namedSessions: state.namedSessions.union([sessionIdFallback])
        )
    }

    private func parsePlainFile(at url: URL, previousCursor: FileCursor?) throws -> CodexParsedBatch? {
        let fd = Darwin.open(url.path, O_RDONLY)
        guard fd >= 0 else { return nil }
        defer { Darwin.close(fd) }

        var st = stat()
        guard fstat(fd, &st) == 0 else { return nil }
        let stat = FileStat(
            dev: Int64(st.st_dev),
            ino: Int64(st.st_ino),
            size: Int64(st.st_size),
            mtimeNs: Int64(st.st_mtimespec.tv_sec) * 1_000_000_000 + Int64(st.st_mtimespec.tv_nsec)
        )

        let didRotateOrTruncate: Bool
        let startOffset: Int64
        var firstLineIndex = 0
        var state: ParserState

        if let prev = previousCursor {
            let sameIdentity = prev.dev == stat.dev && prev.ino == stat.ino
            if sameIdentity && stat.size == prev.byteOffset && stat.mtimeNs == prev.mtimeNs {
                return nil // fast-path skip: zero disk read!
            }
            if sameIdentity && stat.size >= prev.byteOffset {
                if stat.size == prev.byteOffset {
                    return nil // only metadata touched with no new bytes
                }
                didRotateOrTruncate = false
                startOffset = prev.byteOffset
                let resume = CodexResumeState(prev.resumeState) ?? CodexResumeState()
                firstLineIndex = resume.lineIndex
                state = ParserState(
                    sessionId: resume.sessionId ?? Self.sessionIdFromFilename(url),
                    ownsSession: startOffset > 0,
                    accountHash: prev.lastAccountHash ?? "default",
                    currentModel: prev.lastModel ?? "unknown",
                    currentCwd: prev.lastCwd,
                    currentEffort: resume.effort,
                    currentServiceTier: resume.serviceTier,
                    pendingCompactions: resume.pendingCompactions,
                    pendingCompactionNotices: resume.pendingCompactionNotices ?? 0,
                    pendingTurns: resume.pendingTurns,
                    hasTUR: prev.hasTUR,
                    lastTotalIn: prev.lastTotalIn,
                    lastTotalCached: prev.lastTotalCached,
                    lastTotalOut: prev.lastTotalOut,
                    lastTotalReasoning: prev.lastTotalReasoning,
                    lastTotalAll: prev.lastTotalAll
                )
            } else {
                didRotateOrTruncate = true
                startOffset = 0
                state = .empty
            }
        } else {
            didRotateOrTruncate = false
            startOffset = 0
            state = .empty
        }

        if stat.size == 0 || startOffset >= stat.size { return nil }
        if startOffset > 0 {
            guard lseek(fd, off_t(startOffset), SEEK_SET) >= 0 else { return nil }
        }

        let sessionIdFallback = Self.sessionIdFromFilename(url)
        if state.sessionId == nil { state.sessionId = sessionIdFallback }

        var turEvents: [UsageEvent] = []
        var fallbackTCEvents: [UsageEvent] = []
        var quotas: [QuotaWindowSnapshot] = []
        var sawTURInChunk = false
        var scanner = StreamingLineScanner(firstLineIndex: firstLineIndex)

        var readBuf = [UInt8](repeating: 0, count: 65_536)
        readBuf.withUnsafeMutableBufferPointer { rawBuf in
            guard let base = rawBuf.baseAddress else { return }
            while true {
                let bytesRead = Darwin.read(fd, base, 65_536)
                if bytesRead > 0 {
                    let slice = UnsafeBufferPointer(start: base, count: bytesRead)
                    scanner.feed(slice) { bytes, length, idx in
                        autoreleasepool {
                            self.processJSONLine(
                                bytes: bytes,
                                length: length,
                                sessionId: sessionIdFallback,
                                lineIndex: idx,
                                state: &state,
                                turEvents: &turEvents,
                                fallbackTCEvents: &fallbackTCEvents,
                                quotas: &quotas,
                                sawTURInChunk: &sawTURInChunk
                            )
                        }
                    }
                } else if bytesRead == 0 {
                    break
                } else if errno == EINTR {
                    continue
                } else {
                    break
                }
            }
        }

        let finalHasTUR = state.hasTUR || sawTURInChunk
        let events = fallbackTCEvents + turEvents
        let cursor = FileCursor(
            filePath: url.path,
            provider: .codex,
            dev: stat.dev,
            ino: stat.ino,
            byteOffset: startOffset + scanner.consumedBytes,
            fileSize: stat.size,
            mtimeNs: stat.mtimeNs,
            hasTUR: finalHasTUR,
            lastTotalIn: state.lastTotalIn,
            lastTotalCached: state.lastTotalCached,
            lastTotalOut: state.lastTotalOut,
            lastTotalReasoning: state.lastTotalReasoning,
            lastTotalAll: state.lastTotalAll,
            lastModel: state.currentModel,
            lastCwd: state.currentCwd,
            lastAccountHash: state.accountHash,
            resumeState: state.resume(lineIndex: scanner.lineIndex).text,
            updatedAt: Date()
        )
        return CodexParsedBatch(
            events: events,
            quotaSnapshots: Self.deduplicateQuotasPerFile(quotas),
            updatedCursor: cursor,
            didResetFile: didRotateOrTruncate,
            readFromStart: startOffset == 0,
            foundTUR: finalHasTUR,
            sessionId: state.sessionId ?? sessionIdFallback,
            namedSessions: state.namedSessions.union([sessionIdFallback])
        )
    }

    private struct ParserState {
        var sessionId: String?
        /// The first session_meta names the file's own session. Forked logs replay their parent's afterwards.
        var ownsSession: Bool
        var namedSessions: Set<String> = []
        var accountHash: String
        var currentModel: String
        var currentCwd: String?
        var currentEffort: String?
        var currentServiceTier: String?
        /// `compacted` records, and the `context_compacted` notices some versions write for the same compaction.
        var pendingCompactions: Int
        var pendingCompactionNotices: Int
        var pendingTurns: Int
        var hasTUR: Bool
        var lastTotalIn: Int64
        var lastTotalCached: Int64
        var lastTotalOut: Int64
        var lastTotalReasoning: Int64
        var lastTotalAll: Int64

        /// What happened since the last recorded request, handed over to the next one.
        mutating func takePending() -> (turns: Int, compactions: Int) {
            defer { pendingTurns = 0; pendingCompactions = 0; pendingCompactionNotices = 0 }
            return (pendingTurns, max(pendingCompactions, pendingCompactionNotices))
        }

        func resume(lineIndex: Int) -> CodexResumeState {
            var out = CodexResumeState()
            out.sessionId = sessionId
            out.effort = currentEffort
            out.serviceTier = currentServiceTier
            out.pendingTurns = pendingTurns
            out.pendingCompactions = pendingCompactions
            out.pendingCompactionNotices = pendingCompactionNotices
            out.lineIndex = lineIndex
            return out
        }

        static let empty = ParserState(
            sessionId: nil,
            ownsSession: false,
            accountHash: "default",
            currentModel: "unknown",
            currentCwd: nil,
            currentEffort: nil,
            currentServiceTier: nil,
            pendingCompactions: 0,
            pendingCompactionNotices: 0,
            pendingTurns: 0,
            hasTUR: false,
            lastTotalIn: 0,
            lastTotalCached: 0,
            lastTotalOut: 0,
            lastTotalReasoning: 0,
            lastTotalAll: 0
        )
    }

    private func processJSONLine(
        bytes: UnsafeMutableRawPointer,
        length: Int,
        sessionId: String,
        lineIndex: Int,
        state: inout ParserState,
        turEvents: inout [UsageEvent],
        fallbackTCEvents: inout [UsageEvent],
        quotas: inout [QuotaWindowSnapshot],
        sawTURInChunk: inout Bool
    ) {
        // A compaction carries the whole rewritten conversation. That it happened is all that counts, so leave it unread.
        if Self.contains(Self.compactedType, in: UnsafeRawBufferPointer(start: bytes, count: min(length, 200))) {
            state.pendingCompactions += 1
            return
        }
        let lineData = Data(bytesNoCopy: bytes, count: length, deallocator: .none)
        guard let obj = try? JSONSerialization.jsonObject(with: lineData) as? [String: Any],
              let type = obj["type"] as? String,
              let payload = obj["payload"] as? [String: Any] else { return }

        let ts = PulseDateHelpers.parseISO8601(obj["timestamp"] as? String)
        let ordinal = (obj["ordinal"] as? NSNumber)?.intValue ?? lineIndex

        switch type {
        case "session_meta":
            let isSubagent = (payload["parent_thread_id"] as? String)?.isEmpty == false
                || (payload["source"] as? [String: Any])?["subagent"] != nil
            let claimed = Self.text(payload["id"]) ?? (isSubagent ? nil : Self.text(payload["session_id"]))
            let account = Self.text(payload["creator_account_id"]).map(PulseCrypto.anonymousHash)
            state.namedSessions.formUnion(["id", "session_id"].compactMap { Self.text(payload[$0]) })
            if state.ownsSession, let claimed, claimed != state.sessionId {
                // The parent's record inside a fork: not this session, but the same sign-in.
                if state.accountHash == "default", let account { state.accountHash = account }
                return
            }
            if let claimed {
                state.sessionId = claimed
                state.ownsSession = true
            }
            if let cwd = Self.text(payload["cwd"]) { state.currentCwd = cwd }
            if let account { state.accountHash = account }

        case "turn_context":
            if let model = payload["model"] as? String, !model.isEmpty {
                state.currentModel = model
            }
            if let cwd = payload["cwd"] as? String, !cwd.isEmpty {
                state.currentCwd = cwd
            }
            if let eff = (payload["effort"] as? String) ?? (payload["reasoning_effort"] as? String), !eff.isEmpty {
                state.currentEffort = eff.lowercased()
            }
            if let tier = payload["service_tier"] as? String, !tier.isEmpty {
                state.currentServiceTier = tier.lowercased()
            }
            state.pendingTurns += 1

        case "compacted":
            state.pendingCompactions += 1

        case "context_compacted":
            state.pendingCompactionNotices += 1

        case "token_usage_record":
            guard let usage = payload["usage"] as? [String: Any], let ts else { return }
            sawTURInChunk = true
            state.hasTUR = true
            let sid = state.sessionId ?? sessionId
            let turnId = payload["turn_id"] as? String
            let responseId = (payload["response_id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let eventId: String
            if let responseId, !responseId.isEmpty {
                eventId = "codex:resp:\(responseId)"
            } else {
                eventId = "codex:tur:\(sid):\(ordinal):\(Int64(ts.timeIntervalSince1970 * 1000))"
            }
            let model = (payload["model"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? state.currentModel
            let inp = Self.int64(usage["input_tokens"])
            let cac = Self.int64(usage["cached_input_tokens"])
            let cwr = Self.int64(usage["cache_write_input_tokens"])
            let out = Self.int64(usage["output_tokens"])
            let rsn = Self.int64(usage["reasoning_output_tokens"])
            let tot = Self.int64(usage["total_tokens"]) > 0 ? Self.int64(usage["total_tokens"]) : (inp + out)

            let pending = state.takePending()

            turEvents.append(UsageEvent(
                eventId: eventId,
                provider: .codex,
                accountHash: state.accountHash,
                sourceKind: "codex_tur",
                sessionId: sid,
                turnId: turnId,
                projectPath: state.currentCwd,
                modelId: model,
                timestamp: ts,
                localDay: PulseDateHelpers.localDayString(from: ts, calendar: calendar),
                localHour: PulseDateHelpers.localHour(from: ts, calendar: calendar),
                inputTokens: inp,
                cachedInputTokens: min(cac, inp),
                cacheWriteTokens: cwr,
                outputTokens: out,
                reasoningOutputTokens: rsn,
                totalTokens: tot,
                reasoningIncludedInOutput: true,
                actualCostUSD: nil,
                isAPIBilled: false,
                reasoningEffort: state.currentEffort,
                serviceTier: state.currentServiceTier,
                compactionCount: pending.compactions,
                turnCount: pending.turns
            ))

        case "event_msg":
            let msgType = payload["type"] as? String
            if msgType == "context_compacted" {
                state.pendingCompactionNotices += 1
                return
            }
            guard msgType == "token_count" else { return }
            if let rl = payload["rate_limits"] as? [String: Any], let ts {
                quotas.append(contentsOf: CodexQuotaMapper.fromRolloutRateLimits(
                    rl,
                    accountHash: state.accountHash,
                    capturedAt: ts
                ))
            }
            if !state.hasTUR, let info = payload["info"] as? [String: Any], let ts {
                let sid = state.sessionId ?? sessionId
                let ltu = info["last_token_usage"] as? [String: Any]
                let ttu = info["total_token_usage"] as? [String: Any]
                let ttuTotal: Int64? = ttu.map { dict in
                    let tot = Self.int64(dict["total_tokens"])
                    return tot > 0 ? tot : (Self.int64(dict["input_tokens"]) + Self.int64(dict["output_tokens"]))
                }
                let isDuplicateHeartbeat = (ttuTotal != nil && ttuTotal! > 0 && ttuTotal! == state.lastTotalAll)
                var chosen: (inp: Int64, cac: Int64, out: Int64, rsn: Int64, tot: Int64)?

                if !isDuplicateHeartbeat {
                    if let ltu {
                        let inp = Self.int64(ltu["input_tokens"])
                        let cac = Self.int64(ltu["cached_input_tokens"])
                        let out = Self.int64(ltu["output_tokens"])
                        let rsn = Self.int64(ltu["reasoning_output_tokens"])
                        let tot = Self.int64(ltu["total_tokens"]) > 0 ? Self.int64(ltu["total_tokens"]) : (inp + out)
                        if tot > 0 {
                            chosen = (inp, min(cac, inp), out, rsn, tot)
                        }
                    } else if let ttu, let ttuTotal, ttuTotal > state.lastTotalAll {
                        let inp = Self.int64(ttu["input_tokens"])
                        let cac = Self.int64(ttu["cached_input_tokens"])
                        let out = Self.int64(ttu["output_tokens"])
                        let rsn = Self.int64(ttu["reasoning_output_tokens"])
                        let dIn = max(0, inp - state.lastTotalIn)
                        let dCac = max(0, cac - state.lastTotalCached)
                        let dOut = max(0, out - state.lastTotalOut)
                        let dRsn = max(0, rsn - state.lastTotalReasoning)
                        let dTot = max(0, ttuTotal - state.lastTotalAll)
                        if dTot > 0 {
                            chosen = (dIn, min(dCac, dIn), dOut, dRsn, dTot)
                        }
                    }
                }

                if let ttu, let ttuTotal, ttuTotal > 0 {
                    state.lastTotalIn = Self.int64(ttu["input_tokens"])
                    state.lastTotalCached = Self.int64(ttu["cached_input_tokens"])
                    state.lastTotalOut = Self.int64(ttu["output_tokens"])
                    state.lastTotalReasoning = Self.int64(ttu["reasoning_output_tokens"])
                    state.lastTotalAll = ttuTotal
                }

                if let chosen {
                    let pending = state.takePending()
                    let eventId = "codex:tc:\(sid):\(ordinal):\(Int64(ts.timeIntervalSince1970 * 1000))"
                    fallbackTCEvents.append(UsageEvent(
                        eventId: eventId,
                        provider: .codex,
                        accountHash: state.accountHash,
                        sourceKind: "codex_token_count",
                        sessionId: sid,
                        turnId: nil,
                        projectPath: state.currentCwd,
                        modelId: state.currentModel,
                        timestamp: ts,
                        localDay: PulseDateHelpers.localDayString(from: ts, calendar: calendar),
                        localHour: PulseDateHelpers.localHour(from: ts, calendar: calendar),
                        inputTokens: chosen.inp,
                        cachedInputTokens: chosen.cac,
                        cacheWriteTokens: 0,
                        outputTokens: chosen.out,
                        reasoningOutputTokens: chosen.rsn,
                        totalTokens: chosen.tot,
                        reasoningIncludedInOutput: true,
                        actualCostUSD: nil,
                        isAPIBilled: false,
                        reasoningEffort: state.currentEffort,
                        serviceTier: state.currentServiceTier,
                        compactionCount: pending.compactions,
                        turnCount: pending.turns
                    ))
                }
            }

        default:
            break
        }
    }

    private static func text(_ value: Any?) -> String? {
        guard let value = value as? String, !value.isEmpty else { return nil }
        return value
    }

    private static func deduplicateQuotasPerFile(_ quotas: [QuotaWindowSnapshot]) -> [QuotaWindowSnapshot] {
        guard quotas.count > 1 else { return quotas }
        var latestByKey: [String: QuotaWindowSnapshot] = [:]
        for q in quotas {
            let key = "\(q.accountHash)|\(q.poolId)|\(q.windowId)"
            if let existing = latestByKey[key] {
                if q.capturedAt >= existing.capturedAt {
                    latestByKey[key] = q
                }
            } else {
                latestByKey[key] = q
            }
        }
        return latestByKey.values.sorted {
            if $0.capturedAt != $1.capturedAt { return $0.capturedAt > $1.capturedAt }
            if $0.poolId != $1.poolId { return $0.poolId < $1.poolId }
            return $0.windowId < $1.windowId
        }
    }

    private static let matchPatterns: [[UInt8]] = [
        Array("token_usage_record".utf8),
        Array("token_count".utf8),
        Array("session_meta".utf8),
        Array("turn_context".utf8),
        Array("context_compacted".utf8),
        Array("\"compacted\"".utf8)
    ]

    private static let compactedType = Array("\"type\":\"compacted\"".utf8)

    private static func contains(_ pattern: [UInt8], in slice: UnsafeRawBufferPointer) -> Bool {
        guard slice.count >= pattern.count else { return false }
        return (0...(slice.count - pattern.count)).contains { start in
            pattern.indices.allSatisfy { slice[start + $0] == pattern[$0] }
        }
    }

    fileprivate static func rawSliceMayMatter(_ slice: UnsafeRawBufferPointer) -> Bool {
        guard let base = slice.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return false }
        let len = slice.count
        for pat in matchPatterns {
            let plen = pat.count
            guard plen <= len else { continue }
            let first = pat[0]
            var i = 0
            while i <= len - plen {
                if base[i] == first {
                    var matched = true
                    var j = 1
                    while j < plen {
                        if base[i + j] != pat[j] { matched = false; break }
                        j += 1
                    }
                    if matched { return true }
                }
                i += 1
            }
        }
        return false
    }

    private static func int64(_ value: Any?) -> Int64 {
        if let n = value as? NSNumber { return max(0, n.int64Value) }
        if let s = value as? String, let v = Int64(s) { return max(0, v) }
        return 0
    }

    public static func sessionIdFromFilename(_ url: URL) -> String {
        var name = url.lastPathComponent
        if name.hasSuffix(".jsonl.zst") {
            name = String(name.dropLast(".jsonl.zst".count))
        } else if name.hasSuffix(".jsonl") {
            name = String(name.dropLast(".jsonl".count))
        }
        if name.hasPrefix("rollout-") && name.count > 36 {
            return String(name.suffix(36))
        }
        return name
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
