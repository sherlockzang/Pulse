import Foundation
import SQLite3
import Testing
@testable import PulseCore

/// Reads the file as is, so tests can use `.jsonl.zst` paths without a real compressor.
private struct PassthroughZstd: ZstdDecompressing {
    func streamChunks(url: URL, onChunk: (UnsafeBufferPointer<UInt8>) -> Void) throws {
        let data = try Data(contentsOf: url)
        data.withUnsafeBytes { onChunk($0.bindMemory(to: UInt8.self)) }
    }
}

private struct FailingZstd: ZstdDecompressing {
    struct Missing: Error, LocalizedError { var errorDescription: String? { "未找到 zstd" } }
    func streamChunks(url: URL, onChunk: (UnsafeBufferPointer<UInt8>) -> Void) throws { throw Missing() }
}

@Suite("Codex ingestion keeps every recorded request")
struct CodexIngestionTests {
    private static let parent = "11111111-aaaa-bbbb-cccc-000000000001"
    private static let child = "22222222-aaaa-bbbb-cccc-000000000002"

    private func workspace() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("codex-ingest-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("logs"), withIntermediateDirectories: true)
        return dir
    }

    private func meta(_ id: String, at second: Int, cwd: String = "/proj/p", forkedFrom parent: String? = nil) -> String {
        let fork = parent.map { #","parent_thread_id":"\#($0)","forked_from_id":"\#($0)","source":{"subagent":{"other":"guardian"}}"# } ?? ""
        return #"{"timestamp":"2026-11-03T02:00:\#(String(format: "%02d", second))Z","type":"session_meta","payload":{"id":"\#(id)","cwd":"\#(cwd)"\#(fork)}}"#
    }

    private func request(_ id: String, at second: Int, tokens: Int = 100) -> String {
        #"{"timestamp":"2026-11-03T02:00:\#(String(format: "%02d", second))Z","type":"token_usage_record","payload":{"response_id":"\#(id)","model":"gpt-6.1-sol","usage":{"input_tokens":\#(tokens),"cached_input_tokens":0,"output_tokens":10,"total_tokens":\#(tokens + 10)}}}"#
    }

    /// Old logs without `ordinal` identify a row by its line number.
    private func tokenCount(_ total: Int, last: Int, at second: Int) -> String {
        #"{"timestamp":"2026-11-03T02:00:\#(String(format: "%02d", second))Z","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":\#(total),"output_tokens":0,"total_tokens":\#(total)},"last_token_usage":{"input_tokens":\#(last),"output_tokens":0,"total_tokens":\#(last)}}}}"#
    }

    private func write(_ lines: [String], to url: URL) throws {
        try (lines.joined(separator: "\n") + "\n").write(to: url, atomically: true, encoding: .utf8)
    }

    private func append(_ lines: [String], to url: URL) throws {
        let handle = try FileHandle(forWritingTo: url)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data((lines.joined(separator: "\n") + "\n").utf8))
        try handle.close()
    }

    private func events(_ store: PulseSQLiteStore) async throws -> [UsageEvent] {
        try await store.fetchUsageEvents(from: .distantPast, to: .distantFuture)
    }

    @Test("Rewriting one file of a session never removes usage recorded from its sibling files")
    func rewrittenArchiveKeepsSiblingUsage() async throws {
        let dir = try workspace()
        defer { try? FileManager.default.removeItem(at: dir) }
        let logs = dir.appendingPathComponent("logs")
        let parentFile = logs.appendingPathComponent("rollout-2026-11-03T10-00-00-\(Self.parent).jsonl.zst")
        let childFile = logs.appendingPathComponent("rollout-2026-11-03T10-00-30-\(Self.child).jsonl.zst")
        let parentLines = [meta(Self.parent, at: 0), request("p1", at: 1), request("p2", at: 2)]
        // A forked subagent replays its parent's session_meta after its own.
        let childLines = [meta(Self.child, at: 30, forkedFrom: Self.parent), meta(Self.parent, at: 0), request("c1", at: 31)]
        try write(parentLines, to: parentFile)
        try write(childLines, to: childFile)

        let store = try PulseSQLiteStore(databaseURL: dir.appendingPathComponent("pulse.sqlite"))
        let adapter = CodexProviderAdapter(store: store, sessionRoots: [logs], zstd: PassthroughZstd())
        _ = await adapter.syncLocalSessions()
        #expect(try await events(store).count == 3)

        // Codex rewrites archives in place, which changes the inode of every file.
        try write(parentLines, to: parentFile)
        try write(childLines, to: childFile)
        let again = await adapter.syncLocalSessions()
        #expect(again.filesParsed == 2)
        let all = try await events(store)
        #expect(Set(all.map(\.eventId)) == ["codex:resp:p1", "codex:resp:p2", "codex:resp:c1"])
        #expect(all.reduce(0) { $0 + $1.totalTokens } == 330)
    }

    @Test("A forked subagent keeps its own session id and folder")
    func forkedSubagentOwnsItsUsage() throws {
        let dir = try workspace()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("logs/rollout-2026-11-03T10-00-30-\(Self.child).jsonl")
        try write([meta(Self.child, at: 30, cwd: "/proj/child", forkedFrom: Self.parent),
                   meta(Self.parent, at: 0, cwd: "/proj/parent"), request("c1", at: 31)], to: file)
        let batch = try #require(try CodexJSONLParser().parseFile(at: file, previousCursor: nil))
        #expect(batch.events.map(\.sessionId) == [Self.child])
        #expect(batch.events.map(\.projectPath) == ["/proj/child"])
    }

    @Test("Appending, then archiving, a log without ordinals records each row once")
    func archivedLegacyLogDoesNotDuplicate() async throws {
        let dir = try workspace()
        defer { try? FileManager.default.removeItem(at: dir) }
        let logs = dir.appendingPathComponent("logs")
        let plain = logs.appendingPathComponent("rollout-2026-11-03T10-00-00-\(Self.parent).jsonl")
        try write([meta(Self.parent, at: 0), tokenCount(100, last: 100, at: 1)], to: plain)
        let store = try PulseSQLiteStore(databaseURL: dir.appendingPathComponent("pulse.sqlite"))
        let adapter = CodexProviderAdapter(store: store, sessionRoots: [logs], zstd: PassthroughZstd())
        _ = await adapter.syncLocalSessions()
        try append([tokenCount(250, last: 150, at: 2), tokenCount(300, last: 50, at: 3)], to: plain)
        _ = await adapter.syncLocalSessions()
        #expect(try await events(store).map(\.totalTokens) == [100, 150, 50])

        // Archiving moves the same content to a new path, so it is read from the start again.
        try FileManager.default.moveItem(at: plain, to: plain.appendingPathExtension("zst"))
        _ = await adapter.syncLocalSessions()
        #expect(try await events(store).map(\.totalTokens) == [100, 150, 50])
    }

    @Test("Sessions that report the same tokens at the same moment both count")
    func unrelatedSessionsKeepMatchingRows() async throws {
        let dir = try workspace()
        defer { try? FileManager.default.removeItem(at: dir) }
        let logs = dir.appendingPathComponent("logs")
        for id in [Self.parent, Self.child] {
            try write([meta(id, at: 0), tokenCount(100, last: 100, at: 1)],
                      to: logs.appendingPathComponent("rollout-2026-11-03T10-00-00-\(id).jsonl"))
        }
        let store = try PulseSQLiteStore(databaseURL: dir.appendingPathComponent("pulse.sqlite"))
        _ = await CodexProviderAdapter(store: store, sessionRoots: [logs]).syncLocalSessions()
        #expect(Set(try await events(store).map(\.sessionId)) == [Self.parent, Self.child])
    }

    /// Up to 3.1.4, appended rows were numbered from the start again and named after the file, and a fork's rows
    /// were filed under the parent it mentions.
    @Test("Rereading a log replaces the rows an earlier version filed under another name",
          arguments: [("own", 7), ("file", 7), ("parent", 2)])
    func rereadReplacesRenamedRows(owner: String, line: Int) async throws {
        let dir = try workspace()
        defer { try? FileManager.default.removeItem(at: dir) }
        let logs = dir.appendingPathComponent("logs")
        let fileID = "33333333-aaaa-bbbb-cccc-000000000003"
        try write([meta(Self.child, at: 0, forkedFrom: Self.parent), meta(Self.parent, at: 0), tokenCount(100, last: 100, at: 1)],
                  to: logs.appendingPathComponent("rollout-2026-11-03T10-00-00-\(fileID).jsonl"))
        let store = try PulseSQLiteStore(databaseURL: dir.appendingPathComponent("pulse.sqlite"))
        let session = try #require(["own": Self.child, "file": fileID, "parent": Self.parent][owner])
        let time = try #require(PulseDateHelpers.parseISO8601("2026-11-03T02:00:01Z"))
        try await store.upsertUsageEvents([UsageEvent(
            eventId: "codex:tc:\(session):\(line):\(Int64(time.timeIntervalSince1970 * 1000))", provider: .codex, accountHash: "default",
            sourceKind: "codex_token_count", sessionId: session, turnId: nil, projectPath: nil, modelId: "unknown", timestamp: time,
            localDay: "2026-11-03", localHour: 10, inputTokens: 100, cachedInputTokens: 0, cacheWriteTokens: 0, outputTokens: 0,
            reasoningOutputTokens: 0, totalTokens: 100, reasoningIncludedInOutput: true, actualCostUSD: nil, isAPIBilled: false)])
        _ = await CodexProviderAdapter(store: store, sessionRoots: [logs]).syncLocalSessions()
        #expect(try await events(store).map(\.sessionId) == [Self.child])
    }

    @Test("Reading a log in two steps gives the same rows as reading it once")
    func incrementalReadMatchesFullRead() async throws {
        let dir = try workspace()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("logs/rollout-2026-11-03T10-00-00-\(Self.parent).jsonl")
        let context = #"{"timestamp":"2026-11-03T02:00:01Z","type":"turn_context","payload":{"model":"gpt-6.1-sol","effort":"high","service_tier":"fast"}}"#
        let compacted = #"{"timestamp":"2026-11-03T02:00:02Z","type":"event_msg","payload":{"type":"context_compacted"}}"#
        try write([meta(Self.parent, at: 0), context, compacted], to: file)
        let store = try PulseSQLiteStore(databaseURL: dir.appendingPathComponent("pulse.sqlite"))
        let parser = CodexJSONLParser()
        let first = try #require(try parser.parseFile(at: file, previousCursor: nil))
        try await store.upsertCursor(first.updatedCursor)
        try append([request("p1", at: 3), request("p2", at: 4)], to: file)

        let cursor = try #require(try await store.fetchCursor(for: file.path))
        let resumed = try #require(try parser.parseFile(at: file, previousCursor: cursor))
        let whole = try #require(try parser.parseFile(at: file, previousCursor: nil))
        #expect(resumed.events == whole.events)
        #expect(resumed.events.first?.reasoningEffort == "high")
        #expect(resumed.events.first?.serviceTier == "fast")
        #expect(resumed.events.map(\.turnCount) == [1, 0])
        #expect(resumed.events.map(\.compactionCount) == [1, 0])
    }

    @Test("A compaction counts once, whichever records the Codex version writes")
    func compactionRecords() throws {
        let dir = try workspace()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("logs/rollout-2026-11-03T10-00-00-\(Self.parent).jsonl")
        let record = #"{"timestamp":"2026-11-03T02:00:02Z","type":"compacted","payload":{"message":"","window_number":2}}"#
        let notice = #"{"timestamp":"2026-11-03T02:00:02Z","type":"event_msg","payload":{"type":"context_compacted"}}"#
        try write([meta(Self.parent, at: 0), record, request("new", at: 3), notice, request("old", at: 4),
                   record, notice, request("both", at: 5), request("none", at: 6), record, record, request("twice", at: 7)], to: file)
        let batch = try #require(try CodexJSONLParser().parseFile(at: file, previousCursor: nil))
        #expect(batch.events.map(\.compactionCount) == [1, 1, 1, 0, 2])
    }

    @Test("Logs from before per-request records keep their turns, compactions and effort")
    func olderLogsKeepContext() throws {
        let dir = try workspace()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("logs/rollout-2026-11-03T10-00-00-\(Self.parent).jsonl")
        let context = #"{"timestamp":"2026-11-03T02:00:01Z","type":"turn_context","payload":{"model":"gpt-6.1-sol","effort":"high"}}"#
        let record = #"{"timestamp":"2026-11-03T02:00:02Z","type":"compacted","payload":{"message":""}}"#
        try write([meta(Self.parent, at: 0), context, tokenCount(100, last: 100, at: 3), context, record, tokenCount(250, last: 150, at: 4)], to: file)
        let batch = try #require(try CodexJSONLParser().parseFile(at: file, previousCursor: nil))
        #expect(batch.events.map(\.turnCount) == [1, 1])
        #expect(batch.events.map(\.compactionCount) == [0, 1])
        #expect(batch.events.map(\.reasoningEffort) == ["high", "high"])
    }

    @Test("Upgrading keeps recorded usage and rereads Codex logs to recover what is missing", arguments: [4, 5])
    func upgradeRecoversMissingUsage(from version: Int) async throws {
        let dir = try workspace()
        defer { try? FileManager.default.removeItem(at: dir) }
        let logs = dir.appendingPathComponent("logs")
        let file = logs.appendingPathComponent("rollout-2026-11-03T10-00-00-\(Self.parent).jsonl")
        try write([meta(Self.parent, at: 0), request("p1", at: 1), request("p2", at: 2)], to: file)
        let dbURL = dir.appendingPathComponent("pulse.sqlite")
        do {
            let store = try PulseSQLiteStore(databaseURL: dbURL)
            _ = await CodexProviderAdapter(store: store, sessionRoots: [logs]).syncLocalSessions()
        }
        // The state an affected 3.1.4 (v4) or 3.2.0 (v5) database is in: the file is marked as read, but a row is gone.
        var handle: OpaquePointer?
        #expect(sqlite3_open(dbURL.path, &handle) == SQLITE_OK)
        let damage = """
        DELETE FROM usage_events WHERE event_id = 'codex:resp:p1';
        INSERT INTO usage_events (event_id, provider_id, account_hash, source_kind, session_id, model_id, timestamp_epoch, local_day, local_hour, input_tokens, cached_input_tokens, output_tokens, total_tokens)
        VALUES ('codex:resp:gone', 'codex', 'h', 'codex_tur', 's', 'm', 1793671200, '2026-11-02', 1, 5, 0, 5, 10);
        UPDATE schema_meta SET value = '\(version)' WHERE key = 'schema_version';
        """
        #expect(sqlite3_exec(handle, damage, nil, nil, nil) == SQLITE_OK)
        sqlite3_close(handle)

        let store = try PulseSQLiteStore(databaseURL: dbURL)
        #expect(await store.schemaVersion() == PulseSQLiteStore.targetSchemaVersion)
        // A row whose log no longer exists is history and must survive the upgrade.
        #expect(Set(try await events(store).map(\.eventId)) == ["codex:resp:gone", "codex:resp:p2"])
        _ = await CodexProviderAdapter(store: store, sessionRoots: [logs]).syncLocalSessions()
        #expect(Set(try await events(store).map(\.eventId)) == ["codex:resp:gone", "codex:resp:p1", "codex:resp:p2"])
        let backups = try FileManager.default.contentsOfDirectory(atPath: dir.appendingPathComponent("backups").path)
        #expect(backups.contains { $0.hasPrefix("pulse-v\(version)-") })
    }

    @Test("Unreadable logs are reported instead of skipped silently")
    func unreadableArchiveIsReported() async throws {
        let dir = try workspace()
        defer { try? FileManager.default.removeItem(at: dir) }
        let logs = dir.appendingPathComponent("logs")
        try write([meta(Self.parent, at: 0), request("p1", at: 1)],
                  to: logs.appendingPathComponent("rollout-2026-11-03T10-00-00-\(Self.parent).jsonl.zst"))
        let store = try PulseSQLiteStore(databaseURL: dir.appendingPathComponent("pulse.sqlite"))
        let missing = await CodexProviderAdapter(store: store, sessionRoots: [logs]).syncLocalSessions()
        #expect(missing.errors.count == 1)
        let failing = await CodexProviderAdapter(store: store, sessionRoots: [logs], zstd: FailingZstd()).syncLocalSessions()
        #expect(failing.errors.count == 1)
        #expect(failing.filesParsed == 0)
        // The file is not marked as read, so it is retried once zstd is available.
        let recovered = await CodexProviderAdapter(store: store, sessionRoots: [logs], zstd: PassthroughZstd()).syncLocalSessions()
        #expect(recovered.eventsIngested == 1)
    }
}

@Suite("Opening the database never discards data by mistake")
struct StoreSafetyTests {
    private func folder() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("store-safety-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func siblings(_ dir: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.hasPrefix("pulse-corrupt") }
    }

    @Test("A busy database is an error to retry, not a corrupt file")
    func busyDatabaseIsNotReplaced() throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("pulse.sqlite")
        var other: OpaquePointer?
        #expect(sqlite3_open(url.path, &other) == SQLITE_OK)
        defer { sqlite3_close(other) }
        #expect(sqlite3_exec(other, "CREATE TABLE keep (x); INSERT INTO keep VALUES (1); BEGIN EXCLUSIVE;", nil, nil, nil) == SQLITE_OK)
        #expect(throws: PulseStorageError.self) { try PulseSQLiteStore(databaseURL: url, busyTimeoutMs: 50) }
        #expect(try siblings(dir).isEmpty)
        #expect(sqlite3_exec(other, "COMMIT; SELECT x FROM keep;", nil, nil, nil) == SQLITE_OK)
    }

    @Test("A damaged file is set aside with its log and the newest backup is restored")
    func damagedDatabaseRestoresBackup() async throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("pulse.sqlite")
        do {
            let store = try PulseSQLiteStore(databaseURL: url)
            try await store.upsertUsageEvents([.fixture(id: "kept")])
            try await store.backupDatabase(to: dir.appendingPathComponent("backups/pulse-v5-20261201-000000-000.sqlite"))
        }
        try Data(repeating: 0x41, count: 8192).write(to: url)
        try Data("wal".utf8).write(to: URL(fileURLWithPath: url.path + "-wal"))
        let store = try PulseSQLiteStore(databaseURL: url)
        #expect(try await store.eventCount() == 1)
        #expect(store.recovery == .restoredBackup)
        let aside = try siblings(dir)
        #expect(aside.contains { $0.hasSuffix(".sqlite") })
        #expect(aside.contains { $0.hasSuffix(".sqlite-wal") })
    }

    @Test("A database written by a newer Pulse keeps its version")
    func newerSchemaIsNotDowngraded() async throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("pulse.sqlite")
        do { _ = try PulseSQLiteStore(databaseURL: url) }
        var handle: OpaquePointer?
        #expect(sqlite3_open(url.path, &handle) == SQLITE_OK)
        #expect(sqlite3_exec(handle, "UPDATE schema_meta SET value='99' WHERE key='schema_version';", nil, nil, nil) == SQLITE_OK)
        sqlite3_close(handle)
        let store = try PulseSQLiteStore(databaseURL: url)
        #expect(await store.schemaVersion() == 99)
    }
}

extension UsageEvent {
    static func fixture(id: String, at date: Date = Date(timeIntervalSince1970: 1_797_600_000), provider: ProviderID = .codex,
                        session: String = "s", project: String? = nil, model: String = "gpt-6.3-astra",
                        input: Int64 = 100, cached: Int64 = 0, output: Int64 = 10, turns: Int = 0) -> UsageEvent {
        UsageEvent(eventId: id, provider: provider, accountHash: "a", sourceKind: "test", sessionId: session, turnId: nil,
                   projectPath: project, modelId: model, timestamp: date,
                   localDay: PulseDateHelpers.localDayString(from: date), localHour: PulseDateHelpers.localHour(from: date),
                   inputTokens: input, cachedInputTokens: cached, cacheWriteTokens: 0, outputTokens: output,
                   reasoningOutputTokens: 0, totalTokens: input + output, reasoningIncludedInOutput: true,
                   actualCostUSD: nil, isAPIBilled: false, turnCount: turns)
    }
}

@Suite("Local logs and quota history")
struct LogAndHistoryTests {
    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("pulse-logs-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test("An unreadable log is reported, the others are still counted")
    func unreadableLog() async throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let line = #"{"type":"assistant","timestamp":"2026-12-19T10:00:00Z","requestId":"r","message":{"id":"m","model":"claude-x","usage":{"input_tokens":5,"output_tokens":7}}}"#
        let good = dir.appendingPathComponent("good.jsonl"), locked = dir.appendingPathComponent("locked.jsonl")
        try (#"{"type":"user","message":"text"}"# + "\n\n" + line + "\n").write(to: good, atomically: true, encoding: .utf8)
        try line.write(to: locked, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: locked.path)
        let store = try PulseSQLiteStore(databaseURL: dir.appendingPathComponent("p.sqlite"))
        func sync() async -> UsageLogSummary {
            await UsageLogSync.read([good, locked], provider: .claude, store: store) {
                ClaudeJSONLParser().parse(data: try Data(contentsOf: $0), sessionId: "s")
            }
        }
        let first = await sync()
        #expect(first.parsed == 1 && first.events == 1 && first.errors.count == 1)
        #expect(UsageLogSummary.issue(tool: "Claude", errors: first.errors)?.hasPrefix("1 个 Claude 日志未能读取") == true)
        #expect(try await store.eventCount() == 1)
        // The readable file is not read again; the locked one is retried once it opens.
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: locked.path)
        let second = await sync()
        #expect(second.parsed == 1 && second.errors.isEmpty)
    }

    @Test("Compacting quota history keeps every change, the latest sample and other accounts")
    func compactHistory() async throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try PulseSQLiteStore(databaseURL: dir.appendingPathComponent("p.sqlite"))
        let start = Date(timeIntervalSince1970: 1_780_000_000), reset = start.addingTimeInterval(9_000)
        func sample(_ minute: Int, _ used: Double, account: String = "a") -> QuotaWindowSnapshot {
            QuotaWindowSnapshot(provider: .codex, accountHash: account, poolId: "codex", poolName: "Codex", windowId: "session",
                                windowLabel: "5h", windowMinutes: 300, remainingPercent: 100 - used, usedPercent: used,
                                resetsAt: reset.addingTimeInterval(Double(minute % 3)), sourceKind: "t",
                                capturedAt: start.addingTimeInterval(Double(minute) * 60))
        }
        let values: [Double] = [10, 10, 10, 10, 12, 12, 13, 13, 13, 13]
        try await store.insertQuotaSnapshots(values.enumerated().map { sample($0.offset, $0.element) } + [sample(2, 50, account: "b")])
        // Minutes 0,3 | 4,5 | 6,9 are the ends of the unchanged stretches.
        #expect(try await store.compactQuotaHistory(before: start.addingTimeInterval(3_600)) == 4)
        #expect(try await store.quotaSnapshotCount() == 7)
        #expect(try await store.compactQuotaHistory(before: start.addingTimeInterval(3_600)) == 0)
        let latest = try await store.fetchLatestQuotaSnapshots(for: .codex)
        #expect(latest.first { $0.accountHash == "a" }?.usedPercent == 13)
        #expect(latest.first { $0.accountHash == "b" }?.usedPercent == 50)
    }

    @Test("Recent samples are never compacted")
    func recentSamplesStay() async throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try PulseSQLiteStore(databaseURL: dir.appendingPathComponent("p.sqlite"))
        let start = Date(timeIntervalSince1970: 1_780_000_000)
        try await store.insertQuotaSnapshots((0..<6).map {
            QuotaWindowSnapshot(provider: .codex, accountHash: "a", poolId: "codex", poolName: "Codex", windowId: "session",
                                windowLabel: "5h", windowMinutes: 300, remainingPercent: 90, usedPercent: 10, resetsAt: nil,
                                sourceKind: "t", capturedAt: start.addingTimeInterval(Double($0) * 60))
        })
        #expect(try await store.compactQuotaHistory(before: start) == 0)
    }
}
