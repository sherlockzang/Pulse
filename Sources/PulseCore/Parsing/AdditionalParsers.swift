import Darwin
import Foundation
import SQLite3

// MARK: - Legacy Antigravity Transcript Wrapper (delegates to AntigravityScanner)

public struct AntigravityTranscriptParser: Sendable {
    public let calendar: Calendar

    public init(calendar: Calendar = .current) {
        self.calendar = calendar
    }

    public static func discoverTranscripts(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> (files: [URL], permissionDenied: Bool) {
        (AntigravityScanner.discoverTranscripts(home: home), false)
    }

    public func parseTranscript(data: Data, sessionId: String, projectPath: String? = nil) -> [UsageEvent] {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("pulse-ag-\(UUID().uuidString).jsonl")
        defer { try? FileManager.default.removeItem(at: tmp) }
        guard (try? data.write(to: tmp)) != nil else { return [] }
        let scanner = AntigravityScanner(calendar: calendar)
        guard let batch = try? scanner.parseFile(at: tmp, previousCursor: nil, workspaceMap: projectPath.map { [sessionId: $0] } ?? [:]) else {
            return []
        }
        return batch.events.map { ev in
            UsageEvent(
                eventId: "agy:\(sessionId):\(ev.turnId ?? "0")",
                provider: .antigravity,
                accountHash: ev.accountHash,
                sourceKind: ev.sourceKind,
                sessionId: sessionId,
                turnId: ev.turnId,
                projectPath: projectPath,
                modelId: ev.modelId,
                timestamp: ev.timestamp,
                localDay: ev.localDay,
                localHour: ev.localHour,
                inputTokens: ev.inputTokens,
                cachedInputTokens: ev.cachedInputTokens,
                cacheWriteTokens: ev.cacheWriteTokens,
                outputTokens: ev.outputTokens,
                reasoningOutputTokens: ev.reasoningOutputTokens,
                totalTokens: ev.totalTokens,
                reasoningIncludedInOutput: ev.reasoningIncludedInOutput,
                turnCount: ev.turnCount
            )
        }
    }
}

// MARK: - Claude Code JSONL Parser (5m/1h cache write + requestId & isSidechain dedup)

public struct ClaudeJSONLParser: Sendable {
    public let calendar: Calendar

    public init(calendar: Calendar = .current) {
        self.calendar = calendar
    }

    public static func defaultProjectRoots(
        env: [String: String] = ProcessInfo.processInfo.environment,
        home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> [URL] {
        var roots: [URL] = [home.appendingPathComponent(".claude/projects")]
        if let xdg = env["XDG_CONFIG_HOME"], !xdg.isEmpty {
            roots.append(URL(fileURLWithPath: xdg).appendingPathComponent("claude/projects"))
        } else {
            roots.append(home.appendingPathComponent(".config/claude/projects"))
        }
        if let custom = env["CLAUDE_CONFIG_DIR"], !custom.isEmpty {
            for part in custom.split(separator: ",") {
                let trimmed = part.trimmingCharacters(in: .whitespaces)
                if !trimmed.isEmpty {
                    roots.append(URL(fileURLWithPath: trimmed).appendingPathComponent("projects"))
                }
            }
        }
        return roots
    }

    public static func discoverJSONLFiles(in roots: [URL] = defaultProjectRoots()) -> [URL] {
        let fm = FileManager.default
        var seen = Set<String>()
        var files: [URL] = []
        for root in roots where fm.fileExists(atPath: root.path) {
            guard let enumerator = fm.enumerator(
                at: root,
                includingPropertiesForKeys: [.isRegularFileKey],
                options: [.skipsHiddenFiles]
            ) else { continue }
            for case let url as URL in enumerator where url.pathExtension == "jsonl" {
                let std = url.standardizedFileURL.path
                if seen.insert(std).inserted {
                    files.append(url)
                }
            }
        }
        return files.sorted { $0.path < $1.path }
    }

    public func parse(data: Data, sessionId: String, projectPath: String? = nil) -> [UsageEvent] {
        struct Record {
            let isSidechain: Bool
            let event: UsageEvent
        }
        var bestByKey: [String: Record] = [:]
        var idx = 0
        for line in data.split(separator: 0x0A) {
            idx += 1
            guard let obj = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
                  (obj["type"] as? String) == "assistant",
                  let msg = obj["message"] as? [String: Any],
                  let usage = msg["usage"] as? [String: Any],
                  let ts = PulseDateHelpers.parseISO8601(obj["timestamp"] as? String) else { continue }

            let msgId = (msg["id"] as? String) ?? "\(sessionId):\(idx)"
            let reqId = (obj["requestId"] as? String) ?? ""
            let dedupKey = reqId.isEmpty ? msgId : "\(msgId)|\(reqId)"
            let isSidechain = (obj["isSidechain"] as? Bool) ?? false

            let model = (msg["model"] as? String) ?? "claude-unknown"
            let rawIn = Self.int64(usage["input_tokens"])
            let cacheRead = Self.int64(usage["cache_read_input_tokens"])
            let cacheWriteTotal = Self.int64(usage["cache_creation_input_tokens"])
            let creationObj = usage["cache_creation"] as? [String: Any]
            let cacheWrite5m = Self.int64(creationObj?["ephemeral_5m_input_tokens"])
            let cacheWrite1h = Self.int64(creationObj?["ephemeral_1h_input_tokens"])
            let effectiveCacheWrite = max(cacheWriteTotal, cacheWrite5m + cacheWrite1h)
            let out = Self.int64(usage["output_tokens"])
            let inclusiveIn = rawIn + cacheRead + effectiveCacheWrite
            let total = inclusiveIn + out
            guard total > 0 else { continue }

            let cwd = (obj["cwd"] as? String) ?? projectPath
            let ev = UsageEvent(
                eventId: "claude:msg:\(dedupKey)",
                provider: .claude,
                accountHash: "default",
                sourceKind: "claude_jsonl",
                sessionId: (obj["sessionId"] as? String) ?? sessionId,
                turnId: msgId,
                projectPath: cwd,
                modelId: model,
                timestamp: ts,
                localDay: PulseDateHelpers.localDayString(from: ts, calendar: calendar),
                localHour: PulseDateHelpers.localHour(from: ts, calendar: calendar),
                inputTokens: inclusiveIn,
                cachedInputTokens: cacheRead,
                cacheWriteTokens: effectiveCacheWrite,
                outputTokens: out,
                reasoningOutputTokens: 0,
                totalTokens: total,
                reasoningIncludedInOutput: false,
                cacheWrite1hTokens: cacheWrite1h
            )
            if let existing = bestByKey[dedupKey] {
                // Non-sidechain beats sidechain; among equals keep largest total.
                if (existing.isSidechain && !isSidechain) ||
                    (existing.isSidechain == isSidechain && ev.totalTokens >= existing.event.totalTokens) {
                    bestByKey[dedupKey] = Record(isSidechain: isSidechain, event: ev)
                }
            } else {
                bestByKey[dedupKey] = Record(isSidechain: isSidechain, event: ev)
            }
        }
        return bestByKey.values.map(\.event).sorted { $0.timestamp < $1.timestamp }
    }

    private static func int64(_ value: Any?) -> Int64 {
        (value as? NSNumber).map { max(0, $0.int64Value) } ?? 0
    }
}

// MARK: - Gemini CLI Session Parser (`~/.gemini/tmp/<project>/chats/session-*.{json,jsonl}`)

public struct GeminiCLISessionParser: Sendable {
    public let calendar: Calendar

    public init(calendar: Calendar = .current) {
        self.calendar = calendar
    }

    public static func discoverSessionFiles(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> [URL] {
        let tmpRoot = home.appendingPathComponent(".gemini/tmp")
        let fm = FileManager.default
        guard fm.fileExists(atPath: tmpRoot.path),
              let projects = try? fm.contentsOfDirectory(at: tmpRoot, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else {
            return []
        }
        var files: [URL] = []
        for proj in projects {
            let chats = proj.appendingPathComponent("chats")
            guard let items = try? fm.contentsOfDirectory(at: chats, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else {
                continue
            }
            for item in items {
                let name = item.lastPathComponent
                if name.hasPrefix("session-") && (name.hasSuffix(".json") || name.hasSuffix(".jsonl")) {
                    files.append(item)
                }
            }
        }
        return files.sorted { $0.path < $1.path }
    }

    public func parseFile(at url: URL) -> [UsageEvent] {
        guard let data = try? Data(contentsOf: url, options: [.mappedIfSafe]) else { return [] }
        let projectDir = url.deletingLastPathComponent().deletingLastPathComponent()
        let projectRootFile = projectDir.appendingPathComponent(".project_root")
        let projectPath = (try? String(contentsOf: projectRootFile, encoding: .utf8))?
            .trimmingCharacters(in: .whitespacesAndNewlines)

        var sessionId = url.deletingPathExtension().lastPathComponent
        var eventsByKey: [String: UsageEvent] = [:]

        func ingest(_ msg: [String: Any], idx: Int) {
            guard let ts = PulseDateHelpers.parseISO8601(msg["timestamp"] as? String),
                  let tokens = msg["tokens"] as? [String: Any] else { return }
            let inputRaw = Self.int64(tokens["input"])
            let cached = Self.int64(tokens["cached"])
            let output = Self.int64(tokens["output"])
            let thoughts = Self.int64(tokens["thoughts"])
            let tool = Self.int64(tokens["tool"])
            let totalInput = max(inputRaw, cached)
            let totalOutput = output + thoughts + tool
            let total = totalInput + totalOutput
            guard total > 0 else { return }

            let model = (msg["model"] as? String) ?? "gemini-cli"
            let msgId = (msg["id"] as? String) ?? "\(idx)"
            let key = "\(sessionId)|\(msgId)"
            let ev = UsageEvent(
                eventId: "geminicli:\(key)",
                provider: .gemini,
                accountHash: "default",
                sourceKind: "gemini_cli",
                sessionId: sessionId,
                turnId: msgId,
                projectPath: projectPath?.isEmpty == false ? projectPath : nil,
                modelId: model,
                timestamp: ts,
                localDay: PulseDateHelpers.localDayString(from: ts, calendar: calendar),
                localHour: PulseDateHelpers.localHour(from: ts, calendar: calendar),
                inputTokens: totalInput,
                cachedInputTokens: cached,
                cacheWriteTokens: 0,
                outputTokens: totalOutput,
                reasoningOutputTokens: thoughts,
                totalTokens: total,
                reasoningIncludedInOutput: true
            )
            if let existing = eventsByKey[key], ev.totalTokens < existing.totalTokens { return }
            eventsByKey[key] = ev
        }

        if url.pathExtension == "json",
           let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
            if let sid = root["sessionId"] as? String, !sid.isEmpty { sessionId = sid }
            let messages = root["messages"] as? [[String: Any]] ?? []
            for (i, msg) in messages.enumerated() {
                ingest(msg, idx: i + 1)
            }
        } else {
            var lineIdx = 0
            for line in data.split(separator: 0x0A) {
                lineIdx += 1
                guard let obj = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any] else { continue }
                if let sid = obj["sessionId"] as? String, !sid.isEmpty { sessionId = sid }
                if let setObj = obj["$set"] as? [String: Any], let msgs = setObj["messages"] as? [[String: Any]] {
                    for (i, m) in msgs.enumerated() { ingest(m, idx: i + 1) }
                } else {
                    ingest(obj, idx: lineIdx)
                }
            }
        }
        return eventsByKey.values.sorted { $0.timestamp < $1.timestamp }
    }

    private static func int64(_ any: Any?) -> Int64 {
        (any as? NSNumber).map { max(0, $0.int64Value) } ?? 0
    }
}

// MARK: - OpenCode SQLite Scanner (`~/.local/share/opencode/opencode.db`)

public struct OpenCodeSQLiteScanner: Sendable {
    public let calendar: Calendar

    public init(calendar: Calendar = .current) {
        self.calendar = calendar
    }

    public static func defaultDBURL(
        env: [String: String] = ProcessInfo.processInfo.environment,
        home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> URL {
        if let xdg = env["XDG_DATA_HOME"], !xdg.isEmpty {
            return URL(fileURLWithPath: xdg).appendingPathComponent("opencode/opencode.db")
        }
        return home.appendingPathComponent(".local/share/opencode/opencode.db")
    }

    public func readEvents(dbURL: URL = defaultDBURL()) -> [UsageEvent] {
        guard FileManager.default.fileExists(atPath: dbURL.path) else { return [] }
        var db: OpaquePointer?
        guard sqlite3_open_v2(dbURL.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let db else {
            if let db { sqlite3_close(db) }
            return []
        }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 1000)

        let sql = """
        SELECT m.id, m.session_id, s.directory,
               json_extract(m.data, '$.modelID'),
               json_extract(m.data, '$.time.created'),
               COALESCE(json_extract(m.data, '$.tokens.input'), 0),
               COALESCE(json_extract(m.data, '$.tokens.output'), 0),
               COALESCE(json_extract(m.data, '$.tokens.reasoning'), 0),
               COALESCE(json_extract(m.data, '$.tokens.cache.read'), 0),
               COALESCE(json_extract(m.data, '$.tokens.cache.write'), 0)
        FROM message m
        LEFT JOIN session s ON s.id = m.session_id
        WHERE json_extract(m.data, '$.tokens') IS NOT NULL;
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return [] }
        defer { sqlite3_finalize(stmt) }

        var events: [UsageEvent] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let idPtr = sqlite3_column_text(stmt, 0),
                  let sidPtr = sqlite3_column_text(stmt, 1) else { continue }
            let msgId = String(cString: idPtr)
            let sessionId = String(cString: sidPtr)
            let dir = sqlite3_column_text(stmt, 2).map { String(cString: $0) }
            let model = sqlite3_column_text(stmt, 3).map { String(cString: $0) } ?? "opencode-unknown"
            let createdMs = sqlite3_column_double(stmt, 4)
            guard createdMs > 0 else { continue }
            let ts = Date(timeIntervalSince1970: createdMs / 1000.0)
            let rawIn = max(0, sqlite3_column_int64(stmt, 5))
            let out = max(0, sqlite3_column_int64(stmt, 6))
            let reasoning = max(0, sqlite3_column_int64(stmt, 7))
            let cacheRead = max(0, sqlite3_column_int64(stmt, 8))
            let cacheWrite = max(0, sqlite3_column_int64(stmt, 9))
            let inclusiveIn = rawIn + cacheRead + cacheWrite
            let total = inclusiveIn + out + reasoning
            guard total > 0 else { continue }

            events.append(UsageEvent(
                eventId: "opencode:\(msgId)",
                provider: .opencode,
                accountHash: "default",
                sourceKind: "opencode_db",
                sessionId: sessionId,
                turnId: msgId,
                projectPath: dir,
                modelId: model,
                timestamp: ts,
                localDay: PulseDateHelpers.localDayString(from: ts, calendar: calendar),
                localHour: PulseDateHelpers.localHour(from: ts, calendar: calendar),
                inputTokens: inclusiveIn,
                cachedInputTokens: cacheRead,
                cacheWriteTokens: cacheWrite,
                outputTokens: out,
                reasoningOutputTokens: reasoning,
                totalTokens: total,
                reasoningIncludedInOutput: false
            ))
        }
        return events
    }
}

// MARK: - Command Code Local JSONL Parser (`~/.commandcode/projects/*/*.jsonl`)

public struct CommandCodeJSONLParser: Sendable {
    public let calendar: Calendar

    public init(calendar: Calendar = .current) {
        self.calendar = calendar
    }

    public static func discoverFiles(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> [URL] {
        let root = home.appendingPathComponent(".commandcode/projects")
        let fm = FileManager.default
        guard fm.fileExists(atPath: root.path),
              let enumerator = fm.enumerator(at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else {
            return []
        }
        var out: [URL] = []
        for case let url as URL in enumerator {
            let name = url.lastPathComponent
            guard name.hasSuffix(".jsonl"),
                  !name.contains(".prompts."),
                  !name.hasSuffix(".checkpoints.jsonl") else { continue }
            out.append(url)
        }
        return out.sorted { $0.path < $1.path }
    }

    public func parseFile(at url: URL) -> [UsageEvent] {
        guard let data = try? Data(contentsOf: url, options: [.mappedIfSafe]) else { return [] }
        let sessionId = url.deletingPathExtension().lastPathComponent
        var events: [UsageEvent] = []
        var idx = 0
        for line in data.split(separator: 0x0A) {
            idx += 1
            guard let obj = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
                  let usage = obj["usage"] as? [String: Any],
                  let ts = PulseDateHelpers.parseISO8601(obj["timestamp"] as? String) else { continue }
            let inputInclusive = (usage["inputTokens"] as? NSNumber).map { max(0, $0.int64Value) } ?? 0
            let cacheRead = (usage["cacheReadTokens"] as? NSNumber).map { max(0, $0.int64Value) } ?? 0
            let cacheWrite = (usage["cacheWriteTokens"] as? NSNumber).map { max(0, $0.int64Value) } ?? 0
            let output = (usage["outputTokens"] as? NSNumber).map { max(0, $0.int64Value) } ?? 0
            let total = inputInclusive + output
            guard total > 0 else { continue }
            let model = (obj["model"] as? String) ?? "commandcode-unknown"
            events.append(UsageEvent(
                eventId: "cmd:\(sessionId):\(idx)",
                provider: .commandCode,
                accountHash: "default",
                sourceKind: "commandcode_jsonl",
                sessionId: sessionId,
                turnId: "\(idx)",
                projectPath: obj["cwd"] as? String,
                modelId: model,
                timestamp: ts,
                localDay: PulseDateHelpers.localDayString(from: ts, calendar: calendar),
                localHour: PulseDateHelpers.localHour(from: ts, calendar: calendar),
                inputTokens: inputInclusive,
                cachedInputTokens: cacheRead,
                cacheWriteTokens: cacheWrite,
                outputTokens: output,
                reasoningOutputTokens: 0,
                totalTokens: total,
                reasoningIncludedInOutput: false
            ))
        }
        return events
    }
}
