import Foundation
import SQLite3

private let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

public enum PulseStorageError: Error, LocalizedError, Sendable {
    case openFailed(String)
    case executionFailed(String)
    case prepareFailed(String)

    public var errorDescription: String? {
        switch self {
        case .openFailed(let msg): L("无法打开本地数据库：\(msg)")
        case .executionFailed(let msg): L("数据库执行失败：\(msg)")
        case .prepareFailed(let msg): L("数据库查询准备失败：\(msg)")
        }
    }
}

public struct ResetBaselineRecord: Equatable, Sendable {
    public let baselineKey: String
    public let provider: ProviderID
    public let accountHash: String
    public let poolId: String
    public let windowId: String
    public let lastUsedPercent: Double?
    public let lastResetEpoch: Double?
    public let lastAlertEpoch: Double?
}

public actor PulseSQLiteStore {
    private var usageRevision: UInt64 = 0

    /// Track both local writes and commits by another connection, even when row counts stay equal.
    public func usageCacheKey() -> String? {
        guard let db else { return nil }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "PRAGMA data_version", -1, &stmt, nil) == SQLITE_OK, let stmt else { return nil }
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        return "\(usageRevision):\(sqlite3_column_int64(stmt, 0))"
    }

    private var db: OpaquePointer?
    public nonisolated let databaseURL: URL
    /// What opening the file had to do to get a usable database.
    public enum Recovery: Equatable, Sendable { case none, restoredBackup, startedEmpty }
    public nonisolated let recovery: Recovery

    public init(databaseURL: URL, busyTimeoutMs: Int32 = 5000) throws {
        self.databaseURL = databaseURL
        let dir = databaseURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let existedBefore = FileManager.default.fileExists(atPath: databaseURL.path)
        var handle = try Self.openHandle(at: databaseURL, busyTimeoutMs: busyTimeoutMs)
        var recovery = Recovery.none

        if existedBefore {
            switch Self.checkIntegrity(db: handle) {
            case .healthy:
                break
            case .unavailable(let reason):
                // Locked, no permission or an I/O error says nothing about the contents. Leave the file alone.
                sqlite3_close(handle)
                throw PulseStorageError.openFailed(reason)
            case .damaged:
                sqlite3_close(handle)
                try Self.setAsideDamagedDatabase(at: databaseURL)
                if let backup = Self.latestBackupFile(in: dir.appendingPathComponent("backups")),
                   (try? FileManager.default.copyItem(at: backup, to: databaseURL)) != nil {
                    recovery = .restoredBackup
                } else {
                    recovery = .startedEmpty
                }
                handle = try Self.openHandle(at: databaseURL, busyTimeoutMs: busyTimeoutMs)
            }
        }

        self.db = handle
        self.recovery = recovery
        Self.configurePragmas(db: handle)

        let hasContent = existedBefore && recovery != .startedEmpty
        let currentVersion = hasContent ? Self.readSchemaVersion(db: handle) : 0
        if currentVersion > 0 && currentVersion < Self.targetSchemaVersion {
            try Self.migrateWithBackup(db: handle, databaseURL: databaseURL, from: currentVersion)
        } else {
            try Self.applySchema(db: handle)
            // Tables and columns are only ever added, so a newer file stays readable. Keep its version.
            if currentVersion < Self.targetSchemaVersion {
                Self.writeSchemaVersion(db: handle, version: Self.targetSchemaVersion)
            }
        }
    }

    public static let targetSchemaVersion = 6

    private static func openHandle(at url: URL, busyTimeoutMs: Int32) throws -> OpaquePointer {
        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        guard sqlite3_open_v2(url.path, &handle, flags, nil) == SQLITE_OK, let handle else {
            let msg = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "unknown"
            if let handle { sqlite3_close(handle) }
            throw PulseStorageError.openFailed(msg)
        }
        sqlite3_busy_timeout(handle, busyTimeoutMs)
        return handle
    }

    private static func configurePragmas(db: OpaquePointer) {
        let pragmas = [
            "PRAGMA foreign_keys = ON;",
            "PRAGMA journal_mode = WAL;",
            "PRAGMA synchronous = NORMAL;",
            "PRAGMA cache_size = -1536;", // Cap SQLite page cache at 1.5 MB
            "PRAGMA temp_store = FILE;",
            "PRAGMA mmap_size = 0;"
        ]
        for sql in pragmas {
            sqlite3_exec(db, sql, nil, nil, nil)
        }
    }

    private enum Integrity { case healthy, damaged, unavailable(String) }

    /// Only a report from SQLite about the contents counts as damage.
    private static func checkIntegrity(db: OpaquePointer) -> Integrity {
        var stmt: OpaquePointer?
        var code = sqlite3_prepare_v2(db, "PRAGMA quick_check(1);", -1, &stmt, nil)
        defer { sqlite3_finalize(stmt) }
        if code == SQLITE_OK { code = sqlite3_step(stmt) }
        switch code & 0xFF {
        case SQLITE_ROW:
            guard let ptr = sqlite3_column_text(stmt, 0) else { return .unavailable(L("完整性检查没有结果")) }
            return String(cString: ptr).lowercased() == "ok" ? .healthy : .damaged
        case SQLITE_CORRUPT, SQLITE_NOTADB:
            return .damaged
        default:
            return .unavailable(String(cString: sqlite3_errmsg(db)))
        }
    }

    /// Moves the database together with its write-ahead log, which may hold the newest rows.
    private static func setAsideDamagedDatabase(at url: URL) throws {
        let fm = FileManager.default
        let target = url.deletingLastPathComponent()
            .appendingPathComponent("pulse-corrupt-\(backupTimestamp()).sqlite").path
        try fm.moveItem(atPath: url.path, toPath: target)
        for suffix in ["-wal", "-shm"] where fm.fileExists(atPath: url.path + suffix) {
            try fm.moveItem(atPath: url.path + suffix, toPath: target + suffix)
        }
    }

    private static func readSchemaVersion(db: OpaquePointer) -> Int {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT value FROM schema_meta WHERE key = 'schema_version' LIMIT 1;", -1, &stmt, nil) == SQLITE_OK, let stmt else {
            return 0
        }
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_step(stmt) == SQLITE_ROW, let ptr = sqlite3_column_text(stmt, 0) else {
            return 0
        }
        return Int(String(cString: ptr)) ?? 0
    }

    private static func writeSchemaVersion(db: OpaquePointer, version: Int) {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "INSERT OR REPLACE INTO schema_meta (key, value) VALUES ('schema_version', ?);", -1, &stmt, nil) == SQLITE_OK, let stmt else {
            return
        }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, "\(version)", -1, sqliteTransient)
        sqlite3_step(stmt)
    }

    private static func migrateWithBackup(db: OpaquePointer, databaseURL: URL, from oldVersion: Int) throws {
        let backupsDir = databaseURL.deletingLastPathComponent().appendingPathComponent("backups")
        try FileManager.default.createDirectory(at: backupsDir, withIntermediateDirectories: true)
        let backupURL = backupsDir.appendingPathComponent("pulse-v\(oldVersion)-\(Self.backupTimestamp()).sqlite")
        try Self.performOnlineBackup(from: db, to: backupURL)
        Self.pruneOldBackups(in: backupsDir, keepLatest: 5)

        var errMsg: UnsafeMutablePointer<CChar>?
        if sqlite3_exec(db, "BEGIN IMMEDIATE;", nil, nil, &errMsg) != SQLITE_OK {
            let msg = errMsg.map { String(cString: $0) } ?? "unknown"
            sqlite3_free(errMsg)
            throw PulseStorageError.executionFailed(msg)
        }
        do {
            if oldVersion < 2 {
                // Ensure schema tables exist, then remove duplicate quota_snapshots before creating unique index.
                let dedupSQL = """
                DELETE FROM quota_snapshots
                WHERE id NOT IN (
                    SELECT MAX(id)
                    FROM quota_snapshots
                    GROUP BY provider_id, account_hash, pool_id, window_id, captured_at_epoch
                );
                """
                sqlite3_exec(db, dedupSQL, nil, nil, nil)
                let idxSQL = "CREATE UNIQUE INDEX IF NOT EXISTS idx_quota_unique ON quota_snapshots (provider_id, account_hash, pool_id, window_id, captured_at_epoch);"
                if sqlite3_exec(db, idxSQL, nil, nil, &errMsg) != SQLITE_OK {
                    let msg = errMsg.map { String(cString: $0) } ?? "unknown"
                    sqlite3_free(errMsg)
                    throw PulseStorageError.executionFailed(msg)
                }
            }
            if oldVersion < 3 {
                let alterStatements = [
                    "ALTER TABLE usage_events ADD COLUMN cache_write_1h_tokens INTEGER NOT NULL DEFAULT 0;",
                    "ALTER TABLE usage_events ADD COLUMN reasoning_effort TEXT;",
                    "ALTER TABLE usage_events ADD COLUMN service_tier TEXT;",
                    "ALTER TABLE usage_events ADD COLUMN compaction_count INTEGER NOT NULL DEFAULT 0;",
                    "ALTER TABLE usage_events ADD COLUMN turn_count INTEGER NOT NULL DEFAULT 0;",
                    "ALTER TABLE usage_events ADD COLUMN ttft_ms INTEGER;",
                    "ALTER TABLE usage_events ADD COLUMN generation_ms INTEGER;",
                    "ALTER TABLE quota_snapshots ADD COLUMN starts_at_epoch REAL;",
                    "ALTER TABLE quota_snapshots ADD COLUMN billing_kind TEXT;",
                    "ALTER TABLE quota_snapshots ADD COLUMN billing_used REAL;",
                    "ALTER TABLE quota_snapshots ADD COLUMN billing_limit REAL;",
                    "ALTER TABLE quota_snapshots ADD COLUMN billing_currency TEXT;",
                    "ALTER TABLE quota_snapshots ADD COLUMN reset_expirations_json TEXT;"
                ]
                for sql in alterStatements {
                    // Ignore duplicate-column errors so re-running migration is idempotent.
                    sqlite3_exec(db, sql, nil, nil, nil)
                }
                sqlite3_exec(db, "CREATE TABLE IF NOT EXISTS dsh_message_owners (message_key TEXT PRIMARY KEY, owner_session_id TEXT NOT NULL);", nil, nil, nil)
            }
            if oldVersion < 4 {
                // Rebuild Codex usage_events & cursors cleanly after fixing subagent session_id isolation
                // and mixed pre-TUR -> TUR session preservation. Antigravity, DeepSeek, quotas, accounts,
                // subscriptions, and custom pricing rules are completely untouched.
                sqlite3_exec(db, "DELETE FROM usage_events WHERE provider_id = 'codex';", nil, nil, nil)
                sqlite3_exec(db, "DELETE FROM file_cursors WHERE provider_id = 'codex';", nil, nil, nil)
            }
            if oldVersion < 5 {
                sqlite3_exec(db, "ALTER TABLE file_cursors ADD COLUMN resume_state TEXT;", nil, nil, nil)
            }
            if oldVersion < 6 {
                // Rereading a log could erase usage recorded from another one: up to 3.1.4 from the other logs
                // of its session, in 3.2.0 a row of any session with the same time and token counts.
                // Forget only the read positions: the next scan restores what is still on disk,
                // and rows whose log is gone stay.
                sqlite3_exec(db, "DELETE FROM file_cursors WHERE provider_id = 'codex';", nil, nil, nil)
            }
            try Self.applySchema(db: db, stripPragmas: true)
            Self.writeSchemaVersion(db: db, version: Self.targetSchemaVersion)
            sqlite3_exec(db, "COMMIT;", nil, nil, nil)
        } catch {
            sqlite3_exec(db, "ROLLBACK;", nil, nil, nil)
            throw error
        }
    }

    private static func performOnlineBackup(from sourceDB: OpaquePointer, to destinationURL: URL) throws {
        try FileManager.default.createDirectory(at: destinationURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        var destDB: OpaquePointer?
        guard sqlite3_open_v2(destinationURL.path, &destDB, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil) == SQLITE_OK, let destDB else {
            let msg = destDB.map { String(cString: sqlite3_errmsg($0)) } ?? "unknown"
            if let destDB { sqlite3_close(destDB) }
            throw PulseStorageError.openFailed(L("备份创建失败：\(msg)"))
        }
        defer { sqlite3_close(destDB) }

        guard let backup = sqlite3_backup_init(destDB, "main", sourceDB, "main") else {
            throw PulseStorageError.executionFailed(L("sqlite3_backup_init 失败：\(String(cString: sqlite3_errmsg(destDB)))"))
        }
        let stepResult = sqlite3_backup_step(backup, -1)
        let finishResult = sqlite3_backup_finish(backup)
        if stepResult != SQLITE_DONE || finishResult != SQLITE_OK {
            throw PulseStorageError.executionFailed(L("数据库在线备份失败（step=\(stepResult), finish=\(finishResult)）"))
        }
    }

    private static func backupTimestamp() -> String {
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.dateFormat = "yyyyMMdd-HHmmss-SSS"
        return df.string(from: Date())
    }

    private static func latestBackupFile(in backupsDir: URL) -> URL? {
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: backupsDir,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return nil }
        return urls
            .filter { $0.pathExtension == "sqlite" }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
            .first
    }

    private static func pruneOldBackups(in backupsDir: URL, keepLatest: Int) {
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: backupsDir,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else { return }
        let sorted = urls
            .filter { $0.pathExtension == "sqlite" }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
        if sorted.count > keepLatest {
            for old in sorted.dropFirst(keepLatest) {
                try? FileManager.default.removeItem(at: old)
            }
        }
    }

    /// Creates a WAL-safe online snapshot backup of the database.
    public func backupDatabase(to destinationURL: URL) throws {
        guard let db else { throw PulseStorageError.openFailed(L("数据库已关闭")) }
        try Self.performOnlineBackup(from: db, to: destinationURL)
    }

    /// Releases SQLite page caches (and optionally runs a passive WAL checkpoint).
    public func releaseMemory(checkpointWAL: Bool = false) {
        guard let db else { return }
        if checkpointWAL {
            sqlite3_exec(db, "PRAGMA wal_checkpoint(PASSIVE);", nil, nil, nil)
        }
        sqlite3_db_release_memory(db)
        sqlite3_release_memory(Int32.max)
    }

    public func schemaVersion() -> Int {
        guard let db else { return 0 }
        return Self.readSchemaVersion(db: db)
    }

    isolated deinit {
        if let db {
            sqlite3_close(db)
        }
    }

    public static func defaultDatabaseURL() -> URL {
        if let override = ProcessInfo.processInfo.environment["PULSE_DB_PATH"], !override.isEmpty {
            return URL(fileURLWithPath: override)
        }
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return appSupport.appendingPathComponent("Pulse/pulse.sqlite")
    }

    private static func applySchema(db: OpaquePointer, stripPragmas: Bool = false) throws {
        var sql = Self.schemaSQL()
        if stripPragmas {
            sql = sql
                .split(separator: "\n", omittingEmptySubsequences: false)
                .filter { !$0.trimmingCharacters(in: .whitespaces).uppercased().hasPrefix("PRAGMA ") }
                .joined(separator: "\n")
        }
        var errMsg: UnsafeMutablePointer<CChar>?
        if sqlite3_exec(db, sql, nil, nil, &errMsg) != SQLITE_OK {
            let msg = errMsg.map { String(cString: $0) } ?? "unknown"
            sqlite3_free(errMsg)
            throw PulseStorageError.executionFailed(msg)
        }
    }

    private static func schemaSQL() -> String {
        var candidates: [URL] = [
            Bundle.main.url(forResource: "schema", withExtension: "sql"),
            URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("Contracts/schema.sql")
        ].compactMap { $0 }
        #if DEBUG
        candidates.append(URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Contracts/schema.sql"))
        #endif

        for url in candidates {
            if let text = try? String(contentsOf: url, encoding: .utf8) {
                return text
            }
        }
        return Self.embeddedSchemaSQL
    }

    private func exec(_ sql: String) throws {
        guard let db else { throw PulseStorageError.openFailed(L("数据库已关闭")) }
        var errMsg: UnsafeMutablePointer<CChar>?
        if sqlite3_exec(db, sql, nil, nil, &errMsg) != SQLITE_OK {
            let msg = errMsg.map { String(cString: $0) } ?? "unknown"
            sqlite3_free(errMsg)
            throw PulseStorageError.executionFailed(msg)
        }
    }

    private func inTransaction<T>(_ body: () throws -> T) throws -> T {
        try exec("BEGIN IMMEDIATE;")
        do {
            let value = try body()
            try exec("COMMIT;")
            return value
        } catch {
            try? exec("ROLLBACK;")
            throw error
        }
    }

    // MARK: - Usage Events & Cursors

    private static let cursorColumns = """
        file_path, provider_id, dev, ino, byte_offset, file_size, mtime_ns, has_tur,
        last_total_in, last_total_cached, last_total_out, last_total_reasoning, last_total_all,
        last_model, last_cwd, last_account_hash, resume_state, updated_at_epoch
        """

    private nonisolated func readCursor(_ stmt: OpaquePointer) -> FileCursor {
        FileCursor(
            filePath: colText(stmt, 0) ?? "",
            provider: ProviderID(rawValue: colText(stmt, 1) ?? "codex") ?? .codex,
            dev: sqlite3_column_int64(stmt, 2),
            ino: sqlite3_column_int64(stmt, 3),
            byteOffset: sqlite3_column_int64(stmt, 4),
            fileSize: sqlite3_column_int64(stmt, 5),
            mtimeNs: sqlite3_column_int64(stmt, 6),
            hasTUR: sqlite3_column_int(stmt, 7) != 0,
            lastTotalIn: sqlite3_column_int64(stmt, 8),
            lastTotalCached: sqlite3_column_int64(stmt, 9),
            lastTotalOut: sqlite3_column_int64(stmt, 10),
            lastTotalReasoning: sqlite3_column_int64(stmt, 11),
            lastTotalAll: sqlite3_column_int64(stmt, 12),
            lastModel: colText(stmt, 13),
            lastCwd: colText(stmt, 14),
            lastAccountHash: colText(stmt, 15),
            resumeState: colText(stmt, 16),
            updatedAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 17))
        )
    }

    public func fetchCursor(for filePath: String) throws -> FileCursor? {
        guard let db else { return nil }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT \(Self.cursorColumns) FROM file_cursors WHERE file_path = ?;", -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw PulseStorageError.prepareFailed(String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, filePath)
        return sqlite3_step(stmt) == SQLITE_ROW ? readCursor(stmt) : nil
    }

    /// Every read position of one tool in a single query, keyed by path.
    public func fetchCursors(for provider: ProviderID) throws -> [String: FileCursor] {
        guard let db else { return [:] }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT \(Self.cursorColumns) FROM file_cursors WHERE provider_id = ?;", -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw PulseStorageError.prepareFailed(String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, provider.rawValue)
        var out: [String: FileCursor] = [:]
        try Self.forEachRow(stmt) {
            let cursor = readCursor(stmt)
            out[cursor.filePath] = cursor
        }
        return out
    }

    /// Steps through a result set. Anything but a clean end is an error, never a shorter result.
    private static func forEachRow(_ stmt: OpaquePointer, _ body: () throws -> Void) throws {
        while true {
            let code = sqlite3_step(stmt)
            if code == SQLITE_ROW { try body(); continue }
            guard code == SQLITE_DONE else {
                throw PulseStorageError.executionFailed(String(cString: sqlite3_errstr(code)))
            }
            return
        }
    }

    /// Stores everything read from one log in a single transaction, so usage and its read position never disagree.
    /// A log read from its first byte may repeat rows stored under an older identifier. `sessions` are those it names.
    public func ingest(events: [UsageEvent], quotas: [QuotaWindowSnapshot], cursor: FileCursor,
                       restating sessions: Set<String> = []) throws {
        guard db != nil else { return }
        if !events.isEmpty { usageRevision &+= 1 }
        try inTransaction {
            if !sessions.isEmpty { try removeTwins(of: events, in: sessions) }
            try writeUsageEvents(events)
            try writeQuotaSnapshots(quotas)
            try writeCursor(cursor)
        }
    }

    /// Rows without a request id are named after their position in the log. The same row can therefore come
    /// back under another name; its exact time and token counts still identify it, but only within the sessions
    /// its log names. Up to 3.1.4 a fork's rows were filed under the parent, so its own session is not enough.
    private func removeTwins(of events: [UsageEvent], in sessions: Set<String>) throws {
        let positional = events.filter { !$0.eventId.hasPrefix("codex:resp:") }
        guard let db, !positional.isEmpty else { return }
        // The plus sign keeps SQLite on the time index, which is far narrower than a whole session.
        let sql = """
        DELETE FROM usage_events
        WHERE timestamp_epoch = ? AND provider_id = ? AND source_kind = ? AND total_tokens = ?
          AND input_tokens = ? AND output_tokens = ? AND event_id <> ? AND +session_id = ?;
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw PulseStorageError.prepareFailed(String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(stmt) }
        for ev in positional {
            sqlite3_reset(stmt)
            sqlite3_bind_double(stmt, 1, ev.timestamp.timeIntervalSince1970)
            bindText(stmt, 2, ev.provider.rawValue)
            bindText(stmt, 3, ev.sourceKind)
            sqlite3_bind_int64(stmt, 4, ev.totalTokens)
            sqlite3_bind_int64(stmt, 5, ev.inputTokens)
            sqlite3_bind_int64(stmt, 6, ev.outputTokens)
            bindText(stmt, 7, ev.eventId)
            for session in sessions {
                sqlite3_reset(stmt)
                bindText(stmt, 8, session)
                guard sqlite3_step(stmt) == SQLITE_DONE else {
                    throw PulseStorageError.executionFailed(String(cString: sqlite3_errmsg(db)))
                }
            }
        }
    }

    public func upsertUsageEvents(_ events: [UsageEvent]) throws {
        guard db != nil, !events.isEmpty else { return }
        usageRevision &+= 1
        try inTransaction { try writeUsageEvents(events) }
    }

    private func writeUsageEvents(_ events: [UsageEvent]) throws {
        guard let db, !events.isEmpty else { return }
        let sql = """
        INSERT OR REPLACE INTO usage_events (
            event_id, provider_id, account_hash, source_kind, session_id, turn_id,
            project_path, model_id, timestamp_epoch, local_day, local_hour,
            input_tokens, cached_input_tokens, cache_write_tokens, output_tokens,
            reasoning_output_tokens, total_tokens, reasoning_included_in_output,
            actual_cost_usd, is_api_billed,
            cache_write_1h_tokens, reasoning_effort, service_tier,
            compaction_count, turn_count, ttft_ms, generation_ms
        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw PulseStorageError.prepareFailed(String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(stmt) }

        for ev in events {
            sqlite3_reset(stmt)
            bindText(stmt, 1, ev.eventId)
            bindText(stmt, 2, ev.provider.rawValue)
            bindText(stmt, 3, ev.accountHash)
            bindText(stmt, 4, ev.sourceKind)
            bindText(stmt, 5, ev.sessionId)
            bindOptionalText(stmt, 6, ev.turnId)
            bindOptionalText(stmt, 7, ev.projectPath)
            bindText(stmt, 8, ev.modelId)
            sqlite3_bind_double(stmt, 9, ev.timestamp.timeIntervalSince1970)
            bindText(stmt, 10, ev.localDay)
            sqlite3_bind_int(stmt, 11, Int32(ev.localHour))
            sqlite3_bind_int64(stmt, 12, ev.inputTokens)
            sqlite3_bind_int64(stmt, 13, ev.cachedInputTokens)
            sqlite3_bind_int64(stmt, 14, ev.cacheWriteTokens)
            sqlite3_bind_int64(stmt, 15, ev.outputTokens)
            sqlite3_bind_int64(stmt, 16, ev.reasoningOutputTokens)
            sqlite3_bind_int64(stmt, 17, ev.totalTokens)
            sqlite3_bind_int(stmt, 18, ev.reasoningIncludedInOutput ? 1 : 0)
            if let actual = ev.actualCostUSD {
                sqlite3_bind_double(stmt, 19, actual)
            } else {
                sqlite3_bind_null(stmt, 19)
            }
            sqlite3_bind_int(stmt, 20, ev.isAPIBilled ? 1 : 0)
            sqlite3_bind_int64(stmt, 21, ev.cacheWrite1hTokens)
            bindOptionalText(stmt, 22, ev.reasoningEffort)
            bindOptionalText(stmt, 23, ev.serviceTier)
            sqlite3_bind_int(stmt, 24, Int32(ev.compactionCount))
            sqlite3_bind_int(stmt, 25, Int32(ev.turnCount))
            bindOptionalInt(stmt, 26, ev.ttftMs)
            bindOptionalInt(stmt, 27, ev.generationMs)
            if sqlite3_step(stmt) != SQLITE_DONE {
                throw PulseStorageError.executionFailed(String(cString: sqlite3_errmsg(db)))
            }
        }
    }

    public func upsertCursor(_ cursor: FileCursor) throws { try writeCursor(cursor) }

    private func writeCursor(_ cursor: FileCursor) throws {
        guard let db else { return }
        let sql = """
        INSERT OR REPLACE INTO file_cursors (\(Self.cursorColumns))
        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw PulseStorageError.prepareFailed(String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, cursor.filePath)
        bindText(stmt, 2, cursor.provider.rawValue)
        sqlite3_bind_int64(stmt, 3, cursor.dev)
        sqlite3_bind_int64(stmt, 4, cursor.ino)
        sqlite3_bind_int64(stmt, 5, cursor.byteOffset)
        sqlite3_bind_int64(stmt, 6, cursor.fileSize)
        sqlite3_bind_int64(stmt, 7, cursor.mtimeNs)
        sqlite3_bind_int(stmt, 8, cursor.hasTUR ? 1 : 0)
        sqlite3_bind_int64(stmt, 9, cursor.lastTotalIn)
        sqlite3_bind_int64(stmt, 10, cursor.lastTotalCached)
        sqlite3_bind_int64(stmt, 11, cursor.lastTotalOut)
        sqlite3_bind_int64(stmt, 12, cursor.lastTotalReasoning)
        sqlite3_bind_int64(stmt, 13, cursor.lastTotalAll)
        bindOptionalText(stmt, 14, cursor.lastModel)
        bindOptionalText(stmt, 15, cursor.lastCwd)
        bindOptionalText(stmt, 16, cursor.lastAccountHash)
        bindOptionalText(stmt, 17, cursor.resumeState)
        sqlite3_bind_double(stmt, 18, cursor.updatedAt.timeIntervalSince1970)
        if sqlite3_step(stmt) != SQLITE_DONE {
            throw PulseStorageError.executionFailed(String(cString: sqlite3_errmsg(db)))
        }
    }

    public func fetchUsageEvents(from start: Date, to end: Date, providers: Set<ProviderID>? = nil) throws -> [UsageEvent] {
        var out: [UsageEvent] = []
        try streamUsageEvents(from: start, to: end, providers: providers) { ev in
            out.append(ev)
        }
        return out
    }

    /// Streams usage events row-by-row from SQLite without materializing the full `[UsageEvent]` array in heap.
    public func streamUsageEvents(
        from start: Date,
        to end: Date,
        providers: Set<ProviderID>? = nil,
        body: (UsageEvent) -> Void
    ) throws {
        guard let db else { return }
        let sql = """
        SELECT event_id, provider_id, account_hash, source_kind, session_id, turn_id,
               project_path, model_id, timestamp_epoch, local_day, local_hour,
               input_tokens, cached_input_tokens, cache_write_tokens, output_tokens,
               reasoning_output_tokens, total_tokens, reasoning_included_in_output,
               actual_cost_usd, is_api_billed,
               cache_write_1h_tokens, reasoning_effort, service_tier,
               compaction_count, turn_count, ttft_ms, generation_ms
        FROM usage_events
        WHERE timestamp_epoch >= ? AND timestamp_epoch < ?
        ORDER BY timestamp_epoch ASC;
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw PulseStorageError.prepareFailed(String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_double(stmt, 1, start.timeIntervalSince1970)
        sqlite3_bind_double(stmt, 2, end.timeIntervalSince1970)

        var code = SQLITE_ROW
        while code == SQLITE_ROW {
            try Task.checkCancellation()
            autoreleasepool {
                var batchCount = 0
                while batchCount < 256 {
                    code = sqlite3_step(stmt)
                    guard code == SQLITE_ROW else { break }
                    batchCount += 1
                    guard let pid = ProviderID(rawValue: colText(stmt, 1) ?? "") else { continue }
                    if let providers, !providers.contains(pid) { continue }
                    let actual: Double? = sqlite3_column_type(stmt, 18) == SQLITE_NULL ? nil : sqlite3_column_double(stmt, 18)
                    let ev = UsageEvent(
                        eventId: colText(stmt, 0) ?? "",
                        provider: pid,
                        accountHash: colText(stmt, 2) ?? "default",
                        sourceKind: colText(stmt, 3) ?? "",
                        sessionId: colText(stmt, 4) ?? "",
                        turnId: colText(stmt, 5),
                        projectPath: colText(stmt, 6),
                        modelId: colText(stmt, 7) ?? "unknown",
                        timestamp: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 8)),
                        localDay: colText(stmt, 9) ?? "",
                        localHour: Int(sqlite3_column_int(stmt, 10)),
                        inputTokens: sqlite3_column_int64(stmt, 11),
                        cachedInputTokens: sqlite3_column_int64(stmt, 12),
                        cacheWriteTokens: sqlite3_column_int64(stmt, 13),
                        outputTokens: sqlite3_column_int64(stmt, 14),
                        reasoningOutputTokens: sqlite3_column_int64(stmt, 15),
                        totalTokens: sqlite3_column_int64(stmt, 16),
                        reasoningIncludedInOutput: sqlite3_column_int(stmt, 17) != 0,
                        actualCostUSD: actual,
                        isAPIBilled: sqlite3_column_int(stmt, 19) != 0,
                        cacheWrite1hTokens: sqlite3_column_int64(stmt, 20),
                        reasoningEffort: colText(stmt, 21),
                        serviceTier: colText(stmt, 22),
                        compactionCount: Int(sqlite3_column_int(stmt, 23)),
                        turnCount: Int(sqlite3_column_int(stmt, 24)),
                        ttftMs: colOptionalInt(stmt, 25),
                        generationMs: colOptionalInt(stmt, 26)
                    )
                    body(ev)
                }
            }
        }
        guard code == SQLITE_DONE else {
            throw PulseStorageError.executionFailed(String(cString: sqlite3_errstr(code)))
        }
    }

    // MARK: - Fast SQL Aggregations (Heatmap & Cross-Fork DSH Owners)

    /// Recompute day boundaries from timestamps, including after a system time-zone change.
    public func fetchDailyTotals(since startDate: Date, calendar: Calendar = .current, provider: ProviderID? = nil,
                                 selection: UsageSelection? = nil, groups: [ProjectGroup] = []) throws -> [DailyHeatmapCell] {
        guard let db else { return [] }
        var activity = ActivityDays()
        var interval: DateInterval?
        func record(_ date: Date, _ pid: ProviderID, _ tokens: Int64) {
            if interval.map({ date >= $0.end || date < $0.start }) ?? true {
                interval = calendar.dateInterval(of: .day, for: date)
            }
            activity.add(day: interval?.start ?? calendar.startOfDay(for: date), provider: pid, tokens: tokens)
        }
        if let selection {
            var lookup: [String: ProjectGroup] = [:]
            for group in groups { for path in group.paths { lookup[path] = group } }
            try streamUsageEvents(from: startDate, to: .distantFuture, providers: provider.map { [$0] }) { event in
                let path = event.projectPath?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if selection.includes(event, group: lookup[path]) {
                    activity.add(day: calendar.startOfDay(for: event.timestamp), provider: event.provider, tokens: event.totalTokens)
                }
            }
        } else {
            var stmt: OpaquePointer?
            let sql = "SELECT timestamp_epoch, provider_id, total_tokens FROM usage_events WHERE timestamp_epoch >= ? ORDER BY timestamp_epoch"
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
                throw PulseStorageError.prepareFailed(String(cString: sqlite3_errmsg(db)))
            }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_double(stmt, 1, startDate.timeIntervalSince1970)
            var code = sqlite3_step(stmt)
            while code == SQLITE_ROW {
                try Task.checkCancellation()
                if let pid = colText(stmt, 1).flatMap(ProviderID.init(rawValue:)), provider == nil || pid == provider {
                    record(Date(timeIntervalSince1970: sqlite3_column_double(stmt, 0)), pid, sqlite3_column_int64(stmt, 2))
                }
                code = sqlite3_step(stmt)
            }
            guard code == SQLITE_DONE else {
                throw PulseStorageError.executionFailed(String(cString: sqlite3_errstr(code)))
            }
        }
        return activity.cells(calendar: calendar)
    }

    /// Fast constant-RAM SQL summary for popover local-log fallback cards (e.g. DSH / Antigravity / Gemini CLI).
    public func fetchProviderRecentTotals(since startDate: Date) throws -> [ProviderID: (tokens: Int64, sessions: Int)] {
        guard let db else { return [:] }
        let sql = """
        SELECT provider_id, SUM(total_tokens), COUNT(DISTINCT session_id)
        FROM usage_events
        WHERE timestamp_epoch >= ?
        GROUP BY provider_id;
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return [:] }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_double(stmt, 1, startDate.timeIntervalSince1970)
        var out: [ProviderID: (tokens: Int64, sessions: Int)] = [:]
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let pid = colText(stmt, 0).flatMap(ProviderID.init(rawValue:)) else { continue }
            out[pid] = (sqlite3_column_int64(stmt, 1), Int(sqlite3_column_int(stmt, 2)))
        }
        return out
    }

    public func fetchProvidersWithUsageEvents() throws -> Set<ProviderID> {
        guard let db else { return [] }
        let sql = "SELECT DISTINCT provider_id FROM usage_events;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return [] }
        defer { sqlite3_finalize(stmt) }
        var out: Set<ProviderID> = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let pid = colText(stmt, 0).flatMap(ProviderID.init(rawValue:)) {
                out.insert(pid)
            }
        }
        return out
    }

    public func fetchLifetimeOverviewStats(now: Date = Date(), calendar: Calendar = .current) throws -> LifetimeOverviewStats {
        guard let db else { return .empty }
        let startOfToday = calendar.startOfDay(for: now)
        let start7d = calendar.date(byAdding: .day, value: -6, to: startOfToday) ?? startOfToday
        let start30d = calendar.date(byAdding: .day, value: -29, to: startOfToday) ?? startOfToday

        let sql = """
        SELECT
            COALESCE(SUM(CASE WHEN timestamp_epoch >= ? THEN total_tokens ELSE 0 END), 0),
            COALESCE(SUM(CASE WHEN timestamp_epoch >= ? THEN total_tokens ELSE 0 END), 0),
            COALESCE(SUM(total_tokens), 0),
            COUNT(*),
            COUNT(DISTINCT provider_id || ':' || session_id)
        FROM usage_events;
        """
        var tokens7d: Int64 = 0
        var tokens30d: Int64 = 0
        var allTokens: Int64 = 0
        var totalEvents = 0
        var totalSessions = 0
        var firstUsedDay: String?
        var activeDays = 0

        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt {
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_double(stmt, 1, start7d.timeIntervalSince1970)
            sqlite3_bind_double(stmt, 2, start30d.timeIntervalSince1970)
            if sqlite3_step(stmt) == SQLITE_ROW {
                tokens7d = sqlite3_column_int64(stmt, 0)
                tokens30d = sqlite3_column_int64(stmt, 1)
                allTokens = sqlite3_column_int64(stmt, 2)
                totalEvents = Int(sqlite3_column_int(stmt, 3))
                totalSessions = Int(sqlite3_column_int(stmt, 4))
            }
        }

        // Stored local_day belongs to the time zone of ingestion.
        var stamps: OpaquePointer?
        if sqlite3_prepare_v2(db, "SELECT timestamp_epoch FROM usage_events ORDER BY timestamp_epoch", -1, &stamps, nil) == SQLITE_OK, let stamps {
            defer { sqlite3_finalize(stamps) }
            var next = Date.distantPast
            while sqlite3_step(stamps) == SQLITE_ROW {
                let date = Date(timeIntervalSince1970: sqlite3_column_double(stamps, 0))
                guard date >= next else { continue }
                try Task.checkCancellation()
                if firstUsedDay == nil { firstUsedDay = PulseDateHelpers.localDayString(from: date, calendar: calendar) }
                activeDays += 1
                next = calendar.dateInterval(of: .day, for: date)?.end ?? date
            }
        }

        let topSQL = """
        SELECT model_id, SUM(total_tokens) AS s
        FROM usage_events
        GROUP BY model_id
        ORDER BY s DESC, model_id;
        """
        var topModels: [TopModelRank] = []
        var ranking: [String] = []
        var topStmt: OpaquePointer?
        if sqlite3_prepare_v2(db, topSQL, -1, &topStmt, nil) == SQLITE_OK, let topStmt {
            defer { sqlite3_finalize(topStmt) }
            while sqlite3_step(topStmt) == SQLITE_ROW {
                guard let modelId = colText(topStmt, 0) else { continue }
                ranking.append(modelId)
                guard topModels.count < 3 else { continue }
                let tok = sqlite3_column_int64(topStmt, 1)
                let share = allTokens > 0 ? Double(tok) / Double(allTokens) : 0
                topModels.append(TopModelRank(modelId: modelId, totalTokens: tok, share: share))
            }
        }

        let avgDailyTokens = activeDays > 0 ? allTokens / Int64(activeDays) : 0
        var stats = LifetimeOverviewStats(
            tokens7d: tokens7d,
            tokens30d: tokens30d,
            allTimeTokens: allTokens,
            avgDailyTokens: avgDailyTokens,
            totalEvents: totalEvents,
            totalSessions: totalSessions,
            firstUsedDay: firstUsedDay,
            activeDays: activeDays,
            topModels: topModels
        )
        stats.modelRanking = ranking
        return stats
    }

    /// Returns existing owner session for a DSH message key, or atomically claims it for `sessionId`.
    public func claimDshMessageOwner(messageKey: String, sessionId: String) throws -> String {
        guard let db else { return sessionId }
        var qStmt: OpaquePointer?
        if sqlite3_prepare_v2(db, "SELECT owner_session_id FROM dsh_message_owners WHERE message_key = ? LIMIT 1;", -1, &qStmt, nil) == SQLITE_OK, let qStmt {
            defer { sqlite3_finalize(qStmt) }
            bindText(qStmt, 1, messageKey)
            if sqlite3_step(qStmt) == SQLITE_ROW, let existing = colText(qStmt, 0) {
                return existing
            }
        }
        var iStmt: OpaquePointer?
        if sqlite3_prepare_v2(db, "INSERT OR IGNORE INTO dsh_message_owners (message_key, owner_session_id) VALUES (?, ?);", -1, &iStmt, nil) == SQLITE_OK, let iStmt {
            defer { sqlite3_finalize(iStmt) }
            bindText(iStmt, 1, messageKey)
            bindText(iStmt, 2, sessionId)
            sqlite3_step(iStmt)
        }
        return sessionId
    }

    public func fetchDshMessageOwners() throws -> [String: String] {
        guard let db else { return [:] }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT message_key, owner_session_id FROM dsh_message_owners;", -1, &stmt, nil) == SQLITE_OK, let stmt else { return [:] }
        defer { sqlite3_finalize(stmt) }
        var out: [String: String] = [:]
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let k = colText(stmt, 0), let v = colText(stmt, 1) {
                out[k] = v
            }
        }
        return out
    }

    public func upsertDshMessageOwners(_ owners: [String: String]) throws {
        guard let db, !owners.isEmpty else { return }
        try inTransaction {
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, "INSERT OR IGNORE INTO dsh_message_owners (message_key, owner_session_id) VALUES (?, ?);", -1, &stmt, nil) == SQLITE_OK, let stmt else { return }
            defer { sqlite3_finalize(stmt) }
            for (k, v) in owners {
                sqlite3_reset(stmt)
                bindText(stmt, 1, k)
                bindText(stmt, 2, v)
                sqlite3_step(stmt)
            }
        }
    }

    public func quotaSnapshotCount() throws -> Int {
        guard let db else { return 0 }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT COUNT(*) FROM quota_snapshots;", -1, &stmt, nil) == SQLITE_OK, let stmt else { return 0 }
        defer { sqlite3_finalize(stmt) }
        return sqlite3_step(stmt) == SQLITE_ROW ? Int(sqlite3_column_int(stmt, 0)) : 0
    }

    /// Thins out old quota samples. Pulse samples every minute, and most samples repeat the one before.
    /// The first and last sample of every unchanged stretch stay, so no change is lost. Recent samples,
    /// which the pace estimate reads, are left alone.
    @discardableResult
    public func compactQuotaHistory(before cutoff: Date) throws -> Int {
        guard let db else { return 0 }
        // An unused rolling window restarts its clock at every sample; that is not a change.
        let sql = """
        DELETE FROM quota_snapshots WHERE id IN (
            WITH samples AS (
                SELECT id, captured_at_epoch, LEAD(id) OVER w AS next_id,
                    remaining_percent IS LAG(remaining_percent) OVER w AND used_percent IS LAG(used_percent) OVER w
                    AND credits_remaining IS LAG(credits_remaining) OVER w AND credits_usd IS LAG(credits_usd) OVER w
                    AND billing_used IS LAG(billing_used) OVER w AND billing_limit IS LAG(billing_limit) OVER w
                    AND plan_name IS LAG(plan_name) OVER w AND resets_available_count IS LAG(resets_available_count) OVER w
                    AND (resets_at_epoch IS LAG(resets_at_epoch) OVER w
                         OR ABS(resets_at_epoch - LAG(resets_at_epoch) OVER w) <= 60
                         OR used_percent = 0) AS repeats
                FROM quota_snapshots
                WINDOW w AS (PARTITION BY provider_id, account_hash, pool_id, window_id, source_kind ORDER BY captured_at_epoch)
            )
            SELECT s.id FROM samples s JOIN samples n ON n.id = s.next_id
            WHERE s.repeats AND n.repeats AND s.captured_at_epoch < ?
        );
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw PulseStorageError.prepareFailed(String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_double(stmt, 1, cutoff.timeIntervalSince1970)
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw PulseStorageError.executionFailed(String(cString: sqlite3_errmsg(db)))
        }
        return Int(sqlite3_changes(db))
    }

    public func cursorCount() throws -> Int {
        guard let db else { return 0 }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT COUNT(*) FROM file_cursors;", -1, &stmt, nil) == SQLITE_OK, let stmt else { return 0 }
        defer { sqlite3_finalize(stmt) }
        return sqlite3_step(stmt) == SQLITE_ROW ? Int(sqlite3_column_int(stmt, 0)) : 0
    }

    public func eventCount() throws -> Int {
        guard let db else { return 0 }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT COUNT(*) FROM usage_events;", -1, &stmt, nil) == SQLITE_OK, let stmt else { return 0 }
        defer { sqlite3_finalize(stmt) }
        return sqlite3_step(stmt) == SQLITE_ROW ? Int(sqlite3_column_int(stmt, 0)) : 0
    }

    // MARK: - Quota Snapshots & Health

    public func insertQuotaSnapshots(_ snapshots: [QuotaWindowSnapshot]) throws {
        guard db != nil, !snapshots.isEmpty else { return }
        try inTransaction { try writeQuotaSnapshots(snapshots) }
    }

    private func writeQuotaSnapshots(_ snapshots: [QuotaWindowSnapshot]) throws {
        guard let db, !snapshots.isEmpty else { return }
        do {
            let sql = """
            INSERT OR IGNORE INTO quota_snapshots (
                provider_id, account_hash, pool_id, pool_name, window_id, window_label,
                window_minutes, remaining_percent, used_percent, resets_at_epoch, plan_name,
                credits_remaining, credits_usd, resets_available_count, next_reset_expiry_epoch,
                source_kind, captured_at_epoch,
                starts_at_epoch, billing_kind, billing_used, billing_limit, billing_currency, reset_expirations_json
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
            """
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
                throw PulseStorageError.prepareFailed(String(cString: sqlite3_errmsg(db)))
            }
            defer { sqlite3_finalize(stmt) }
            for s in snapshots {
                sqlite3_reset(stmt)
                bindText(stmt, 1, s.provider.rawValue)
                bindText(stmt, 2, s.accountHash)
                bindText(stmt, 3, s.poolId)
                bindText(stmt, 4, s.poolName)
                bindText(stmt, 5, s.windowId)
                bindText(stmt, 6, s.windowLabel)
                bindOptionalInt(stmt, 7, s.windowMinutes)
                bindOptionalDouble(stmt, 8, s.remainingPercent)
                bindOptionalDouble(stmt, 9, s.usedPercent)
                bindOptionalDouble(stmt, 10, s.resetsAt?.timeIntervalSince1970)
                bindOptionalText(stmt, 11, s.planName)
                bindOptionalDouble(stmt, 12, s.creditsRemaining)
                bindOptionalDouble(stmt, 13, s.creditsUSD)
                bindOptionalInt(stmt, 14, s.resetsAvailableCount)
                bindOptionalDouble(stmt, 15, s.nextResetExpiry?.timeIntervalSince1970)
                bindText(stmt, 16, s.sourceKind)
                sqlite3_bind_double(stmt, 17, s.capturedAt.timeIntervalSince1970)
                bindOptionalDouble(stmt, 18, s.startsAt?.timeIntervalSince1970)
                bindOptionalText(stmt, 19, s.billingKind)
                bindOptionalDouble(stmt, 20, s.billingUsed)
                bindOptionalDouble(stmt, 21, s.billingLimit)
                bindOptionalText(stmt, 22, s.billingCurrency)
                let expJSON: String?
                if !s.resetExpirations.isEmpty,
                   let data = try? JSONEncoder().encode(s.resetExpirations.map(\.timeIntervalSince1970)) {
                    expJSON = String(data: data, encoding: .utf8)
                } else {
                    expJSON = nil
                }
                bindOptionalText(stmt, 23, expJSON)
                if sqlite3_step(stmt) != SQLITE_DONE {
                    throw PulseStorageError.executionFailed(String(cString: sqlite3_errmsg(db)))
                }
            }
        }
    }

    /// Reads only samples from this account, pool, source and reset cycle.
    ///
    /// A quota of a few hours goes by the last hour. One that lasts longer than a day goes by the last 24 hours, so that
    /// a busy hour does not stand for a whole week and the night counts as well. It needs half a day of readings first.
    public func quotaPace(for window: QuotaWindowSnapshot) -> QuotaPace? {
        guard let db, window.provider != .customCredits,
              let reset = window.resetsAt, let used = window.usedPercent, used > 0, used < 100,
              let start = window.startsAt, start < window.capturedAt, reset > window.capturedAt else { return nil }
        let long = window.lastsOverADay
        let sql = """
        SELECT captured_at_epoch, used_percent, resets_at_epoch
        FROM quota_snapshots
        WHERE provider_id = ? AND account_hash = ? AND pool_id = ? AND window_id = ?
        AND captured_at_epoch >= ? AND captured_at_epoch < ? AND source_kind = ?
        ORDER BY captured_at_epoch DESC;
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return nil }
        defer { sqlite3_finalize(stmt) }
        for (i, value) in [window.provider.rawValue, window.accountHash, window.poolId, window.windowId].enumerated() {
            bindText(stmt, Int32(i + 1), value)
        }
        let last = window.capturedAt.timeIntervalSince1970
        sqlite3_bind_double(stmt, 5, max(start.timeIntervalSince1970, last - (long ? 86_400 : 3_600)))
        sqlite3_bind_double(stmt, 6, last)
        bindText(stmt, 7, window.sourceKind)
        var earliest = last, low = used, changes = 0, samples = 1
        while sqlite3_step(stmt) == SQLITE_ROW {
            let at = sqlite3_column_double(stmt, 0)
            // Usage only grows within a cycle, so a night without readings does not matter to a long quota.
            guard let previous = colOptionalDouble(stmt, 1), previous <= low, previous >= 0,
                  let epoch = colOptionalDouble(stmt, 2), abs(epoch - reset.timeIntervalSince1970) <= 60,
                  long || earliest - at <= 1200 else { break }
            if previous < low {
                if !long && changes == 0 && last - earliest > 900 { return nil }
                changes += 1
            }
            earliest = at
            low = previous
            samples += 1
        }
        let elapsed = last - earliest
        guard long ? elapsed >= QuotaPace.longMinimum : changes >= 2 && elapsed >= 600 else { return nil }
        return QuotaPace(window: window, samples: samples, span: elapsed, change: used - low)
    }

    public func fetchLatestQuotaSnapshots(for provider: ProviderID? = nil, sourceKind: String? = nil) throws -> [QuotaWindowSnapshot] {
        guard let db else { return [] }
        var filters: [String] = []
        var values: [String] = []
        if let provider { filters.append("provider_id = ?"); values.append(provider.rawValue) }
        if let sourceKind { filters.append("source_kind = ?"); values.append(sourceKind) }
        let whereClause = filters.isEmpty ? "" : "WHERE " + filters.joined(separator: " AND ")
        let sql = """
        SELECT q.provider_id, q.account_hash, q.pool_id, q.pool_name, q.window_id, q.window_label,
               q.window_minutes, q.remaining_percent, q.used_percent, q.resets_at_epoch, q.plan_name,
               q.credits_remaining, q.credits_usd, q.resets_available_count, q.next_reset_expiry_epoch,
               q.source_kind, q.captured_at_epoch,
               q.starts_at_epoch, q.billing_kind, q.billing_used, q.billing_limit, q.billing_currency, q.reset_expirations_json
        FROM quota_snapshots q
        INNER JOIN (
            SELECT provider_id, account_hash, pool_id, window_id, MAX(captured_at_epoch) AS max_ts
            FROM quota_snapshots
            \(whereClause)
            GROUP BY provider_id, account_hash, pool_id, window_id
        ) latest
        ON q.provider_id = latest.provider_id
           AND q.account_hash = latest.account_hash
           AND q.pool_id = latest.pool_id
           AND q.window_id = latest.window_id
           AND q.captured_at_epoch = latest.max_ts
        \(sourceKind == nil ? "" : "WHERE q.source_kind = ?")
        ORDER BY q.captured_at_epoch DESC, q.provider_id, q.pool_id, q.window_id;
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw PulseStorageError.prepareFailed(String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(stmt) }
        if let sourceKind { values.append(sourceKind) }
        for (index, value) in values.enumerated() {
            bindText(stmt, Int32(index + 1), value)
        }
        var seen = Set<String>()
        var out: [QuotaWindowSnapshot] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let pid = ProviderID(rawValue: colText(stmt, 0) ?? "") else { continue }
            let expDates: [Date]
            if let expStr = colText(stmt, 22),
               let expData = expStr.data(using: .utf8),
               let epochs = try? JSONDecoder().decode([Double].self, from: expData) {
                expDates = epochs.map { Date(timeIntervalSince1970: $0) }
            } else {
                expDates = []
            }
            let snap = QuotaWindowSnapshot(
                provider: pid,
                accountHash: colText(stmt, 1) ?? "default",
                poolId: colText(stmt, 2) ?? "default",
                poolName: colText(stmt, 3) ?? "默认",
                windowId: colText(stmt, 4) ?? "default",
                windowLabel: colText(stmt, 5) ?? "窗口",
                windowMinutes: colOptionalInt(stmt, 6),
                remainingPercent: colOptionalDouble(stmt, 7),
                usedPercent: colOptionalDouble(stmt, 8),
                resetsAt: colOptionalDouble(stmt, 9).map { Date(timeIntervalSince1970: $0) },
                planName: colText(stmt, 10),
                creditsRemaining: colOptionalDouble(stmt, 11),
                creditsUSD: colOptionalDouble(stmt, 12),
                resetsAvailableCount: colOptionalInt(stmt, 13),
                nextResetExpiry: colOptionalDouble(stmt, 14).map { Date(timeIntervalSince1970: $0) },
                sourceKind: colText(stmt, 15) ?? "",
                capturedAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 16)),
                startsAt: colOptionalDouble(stmt, 17).map { Date(timeIntervalSince1970: $0) },
                billingKind: colText(stmt, 18),
                billingUsed: colOptionalDouble(stmt, 19),
                billingLimit: colOptionalDouble(stmt, 20),
                billingCurrency: colText(stmt, 21),
                resetExpirations: expDates
            )
            if seen.insert(snap.id).inserted {
                out.append(snap)
            }
        }
        return out
    }

    public func upsertHealth(_ record: ProviderHealthRecord) throws {
        guard let db else { return }
        let sql = """
        INSERT OR REPLACE INTO provider_health (
            provider_id, status, source_label, last_attempt_epoch, last_success_epoch,
            missed_refreshes, retry_after_epoch, error_message, diagnostics_json
        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?);
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, record.provider.rawValue)
        bindText(stmt, 2, record.status.rawValue)
        bindText(stmt, 3, record.sourceLabel)
        bindOptionalDouble(stmt, 4, record.lastAttemptAt?.timeIntervalSince1970)
        bindOptionalDouble(stmt, 5, record.lastSuccessAt?.timeIntervalSince1970)
        sqlite3_bind_int(stmt, 6, Int32(record.missedRefreshes))
        bindOptionalDouble(stmt, 7, record.retryAfter?.timeIntervalSince1970)
        bindOptionalText(stmt, 8, record.errorMessage)
        bindOptionalText(stmt, 9, record.diagnosticsDetail)
        sqlite3_step(stmt)
    }

    public func fetchAllHealth() throws -> [ProviderID: ProviderHealthRecord] {
        guard let db else { return [:] }
        let sql = "SELECT provider_id, status, source_label, last_attempt_epoch, last_success_epoch, missed_refreshes, retry_after_epoch, error_message, diagnostics_json FROM provider_health;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return [:] }
        defer { sqlite3_finalize(stmt) }
        var out: [ProviderID: ProviderHealthRecord] = [:]
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let pid = ProviderID(rawValue: colText(stmt, 0) ?? "") else { continue }
            out[pid] = ProviderHealthRecord(
                provider: pid,
                status: ProviderHealthStatus(rawValue: colText(stmt, 1) ?? "") ?? .disconnected,
                sourceLabel: colText(stmt, 2) ?? "",
                lastAttemptAt: colOptionalDouble(stmt, 3).map { Date(timeIntervalSince1970: $0) },
                lastSuccessAt: colOptionalDouble(stmt, 4).map { Date(timeIntervalSince1970: $0) },
                missedRefreshes: Int(sqlite3_column_int(stmt, 5)),
                retryAfter: colOptionalDouble(stmt, 6).map { Date(timeIntervalSince1970: $0) },
                errorMessage: colText(stmt, 7),
                diagnosticsDetail: colText(stmt, 8)
            )
        }
        return out
    }

    // MARK: - Custom Pricing Rules

    public func fetchCustomPricingRules() throws -> [CustomPricingRecord] {
        guard let db else { return [] }
        let sql = "SELECT id, provider_id, model_pattern, input_per_mtok, output_per_mtok, cache_read_per_mtok, cache_write_per_mtok, effective_date, source_note, updated_at_epoch FROM custom_pricing_rules ORDER BY updated_at_epoch DESC;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return [] }
        defer { sqlite3_finalize(stmt) }
        var out: [CustomPricingRecord] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            out.append(CustomPricingRecord(
                id: colText(stmt, 0) ?? UUID().uuidString,
                provider: colText(stmt, 1).flatMap(ProviderID.init(rawValue:)),
                modelPattern: colText(stmt, 2) ?? "",
                inputPerMTok: sqlite3_column_double(stmt, 3),
                outputPerMTok: sqlite3_column_double(stmt, 4),
                cacheReadPerMTok: sqlite3_column_double(stmt, 5),
                cacheWritePerMTok: sqlite3_column_double(stmt, 6),
                effectiveDate: colText(stmt, 7) ?? "",
                sourceNote: colText(stmt, 8) ?? "",
                updatedAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 9))
            ))
        }
        return out
    }

    public func upsertCustomPricingRule(_ rule: CustomPricingRecord) throws {
        guard let db else { return }
        let sql = """
        INSERT OR REPLACE INTO custom_pricing_rules (
            id, provider_id, model_pattern, input_per_mtok, output_per_mtok,
            cache_read_per_mtok, cache_write_per_mtok, effective_date, source_note, updated_at_epoch
        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, rule.id)
        bindOptionalText(stmt, 2, rule.provider?.rawValue)
        bindText(stmt, 3, rule.modelPattern)
        sqlite3_bind_double(stmt, 4, rule.inputPerMTok)
        sqlite3_bind_double(stmt, 5, rule.outputPerMTok)
        sqlite3_bind_double(stmt, 6, rule.cacheReadPerMTok)
        sqlite3_bind_double(stmt, 7, rule.cacheWritePerMTok)
        bindText(stmt, 8, rule.effectiveDate)
        bindText(stmt, 9, rule.sourceNote)
        sqlite3_bind_double(stmt, 10, rule.updatedAt.timeIntervalSince1970)
        sqlite3_step(stmt)
    }

    public func deleteCustomPricingRule(id: String) throws {
        guard let db else { return }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "DELETE FROM custom_pricing_rules WHERE id = ?;", -1, &stmt, nil) == SQLITE_OK, let stmt else { return }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, id)
        sqlite3_step(stmt)
    }

    // MARK: - Project Groups

    public func fetchProjectGroups() throws -> [ProjectGroup] {
        guard let db else { return [] }
        var groups: [ProjectGroup] = []
        var pathMap: [String: [String]] = [:]

        var pStmt: OpaquePointer?
        if sqlite3_prepare_v2(db, "SELECT group_id, directory_path FROM project_group_paths ORDER BY directory_path;", -1, &pStmt, nil) == SQLITE_OK, let pStmt {
            defer { sqlite3_finalize(pStmt) }
            while sqlite3_step(pStmt) == SQLITE_ROW {
                if let gid = colText(pStmt, 0), let path = colText(pStmt, 1) {
                    pathMap[gid, default: []].append(path)
                }
            }
        }

        var gStmt: OpaquePointer?
        if sqlite3_prepare_v2(db, "SELECT id, display_name, created_at_epoch FROM project_groups ORDER BY display_name;", -1, &gStmt, nil) == SQLITE_OK, let gStmt {
            defer { sqlite3_finalize(gStmt) }
            while sqlite3_step(gStmt) == SQLITE_ROW {
                let id = colText(gStmt, 0) ?? ""
                groups.append(ProjectGroup(
                    id: id,
                    displayName: colText(gStmt, 1) ?? "",
                    paths: pathMap[id] ?? [],
                    createdAt: Date(timeIntervalSince1970: sqlite3_column_double(gStmt, 2))
                ))
            }
        }
        return groups
    }

    public func upsertProjectGroup(_ group: ProjectGroup) throws {
        guard let db else { return }
        try inTransaction {
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, "INSERT OR REPLACE INTO project_groups (id, display_name, created_at_epoch) VALUES (?, ?, ?);", -1, &stmt, nil) == SQLITE_OK, let stmt else { return }
            bindText(stmt, 1, group.id)
            bindText(stmt, 2, group.displayName)
            sqlite3_bind_double(stmt, 3, group.createdAt.timeIntervalSince1970)
            sqlite3_step(stmt)
            sqlite3_finalize(stmt)

            var delStmt: OpaquePointer?
            if sqlite3_prepare_v2(db, "DELETE FROM project_group_paths WHERE group_id = ?;", -1, &delStmt, nil) == SQLITE_OK, let delStmt {
                bindText(delStmt, 1, group.id)
                sqlite3_step(delStmt)
                sqlite3_finalize(delStmt)
            }

            var insStmt: OpaquePointer?
            if sqlite3_prepare_v2(db, "INSERT OR REPLACE INTO project_group_paths (group_id, directory_path) VALUES (?, ?);", -1, &insStmt, nil) == SQLITE_OK, let insStmt {
                for path in group.paths {
                    sqlite3_reset(insStmt)
                    bindText(insStmt, 1, group.id)
                    bindText(insStmt, 2, path)
                    sqlite3_step(insStmt)
                }
                sqlite3_finalize(insStmt)
            }
        }
    }

    public func deleteProjectGroup(id: String) throws {
        guard let db else { return }
        try inTransaction {
            var pStmt: OpaquePointer?
            if sqlite3_prepare_v2(db, "DELETE FROM project_group_paths WHERE group_id = ?;", -1, &pStmt, nil) == SQLITE_OK, let pStmt {
                bindText(pStmt, 1, id)
                sqlite3_step(pStmt)
                sqlite3_finalize(pStmt)
            }
            var gStmt: OpaquePointer?
            if sqlite3_prepare_v2(db, "DELETE FROM project_groups WHERE id = ?;", -1, &gStmt, nil) == SQLITE_OK, let gStmt {
                bindText(gStmt, 1, id)
                sqlite3_step(gStmt)
                sqlite3_finalize(gStmt)
            }
        }
    }

    // MARK: - Subscriptions

    public func fetchSubscriptions() throws -> [SubscriptionConfig] {
        guard let db else { return [] }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT provider_id, plan_name, monthly_amount, currency, billing_day, enabled FROM subscriptions;", -1, &stmt, nil) == SQLITE_OK, let stmt else { return [] }
        defer { sqlite3_finalize(stmt) }
        var out: [SubscriptionConfig] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let pid = ProviderID(rawValue: colText(stmt, 0) ?? "") else { continue }
            out.append(SubscriptionConfig(
                provider: pid,
                planName: colText(stmt, 1) ?? "",
                monthlyAmount: sqlite3_column_double(stmt, 2),
                currency: CurrencyCode(rawValue: colText(stmt, 3) ?? "USD") ?? .USD,
                billingDay: Int(sqlite3_column_int(stmt, 4)),
                enabled: sqlite3_column_int(stmt, 5) != 0
            ))
        }
        return out
    }

    public func upsertSubscription(_ sub: SubscriptionConfig) throws {
        guard let db else { return }
        let sql = "INSERT OR REPLACE INTO subscriptions (provider_id, plan_name, monthly_amount, currency, billing_day, enabled) VALUES (?, ?, ?, ?, ?, ?);"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, sub.provider.rawValue)
        bindText(stmt, 2, sub.planName)
        sqlite3_bind_double(stmt, 3, sub.monthlyAmount)
        bindText(stmt, 4, sub.currency.rawValue)
        sqlite3_bind_int(stmt, 5, Int32(sub.billingDay))
        sqlite3_bind_int(stmt, 6, sub.enabled ? 1 : 0)
        sqlite3_step(stmt)
    }

    // MARK: - Alert Dedup & Reset Baselines

    public func hasAlertFired(dedupKey: String) throws -> Bool {
        guard let db else { return false }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT 1 FROM alert_dedup WHERE dedup_key = ? LIMIT 1;", -1, &stmt, nil) == SQLITE_OK, let stmt else { return false }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, dedupKey)
        return sqlite3_step(stmt) == SQLITE_ROW
    }

    public func recordAlertFired(
        dedupKey: String,
        provider: ProviderID,
        accountHash: String,
        poolId: String,
        windowId: String,
        thresholdKind: String,
        windowResetEpoch: Double?,
        triggeredAt: Date
    ) throws {
        guard let db else { return }
        let sql = "INSERT OR REPLACE INTO alert_dedup (dedup_key, provider_id, account_hash, pool_id, window_id, threshold_kind, window_reset_epoch, triggered_at_epoch) VALUES (?, ?, ?, ?, ?, ?, ?, ?);"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, dedupKey)
        bindText(stmt, 2, provider.rawValue)
        bindText(stmt, 3, accountHash)
        bindText(stmt, 4, poolId)
        bindText(stmt, 5, windowId)
        bindText(stmt, 6, thresholdKind)
        bindOptionalDouble(stmt, 7, windowResetEpoch)
        sqlite3_bind_double(stmt, 8, triggeredAt.timeIntervalSince1970)
        sqlite3_step(stmt)
    }

    /// Marks in the list of alerts when the current reset cycle of a window began. There is one such row per window.
    static let alertCycleKind = "cycle"

    func hasAlertCycle(for window: QuotaWindowSnapshot) throws -> Bool {
        try alertRow("threshold_kind = '\(Self.alertCycleKind)'", for: window)
    }

    /// Whether this kind of alert was sent since the current cycle of the window began, or was about nearly the same reset time.
    func wasAlertSent(_ kind: String, for window: QuotaWindowSnapshot, resetWithin seconds: TimeInterval) throws -> Bool {
        guard let reset = window.resetsAt?.timeIntervalSince1970 else { return false }
        return try alertRow("""
        threshold_kind = ?5 AND (ABS(window_reset_epoch - ?6) < ?7 OR triggered_at_epoch >= (
            SELECT triggered_at_epoch FROM alert_dedup
            WHERE provider_id = ?1 AND account_hash = ?2 AND pool_id = ?3 AND window_id = ?4 AND threshold_kind = '\(Self.alertCycleKind)'))
        """, for: window) { stmt in
            bindText(stmt, 5, kind)
            sqlite3_bind_double(stmt, 6, reset)
            sqlite3_bind_double(stmt, 7, seconds)
        }
    }

    private func alertRow(_ condition: String, for window: QuotaWindowSnapshot, bind: (OpaquePointer) -> Void = { _ in }) throws -> Bool {
        guard let db else { return false }
        let sql = "SELECT 1 FROM alert_dedup WHERE provider_id = ?1 AND account_hash = ?2 AND pool_id = ?3 AND window_id = ?4 AND \(condition) LIMIT 1;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw PulseStorageError.prepareFailed(String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(stmt) }
        for (index, value) in [window.provider.rawValue, window.accountHash, window.poolId, window.windowId].enumerated() { bindText(stmt, Int32(index + 1), value) }
        bind(stmt)
        return sqlite3_step(stmt) == SQLITE_ROW
    }

    /// When the window was last seen with this reset time, before the given reading.
    func lastQuotaReading(before window: QuotaWindowSnapshot, reset: TimeInterval, within seconds: TimeInterval) throws -> Date? {
        guard let db else { return nil }
        let sql = """
        SELECT MAX(captured_at_epoch) FROM quota_snapshots
        WHERE provider_id = ?1 AND account_hash = ?2 AND pool_id = ?3 AND window_id = ?4
          AND captured_at_epoch < ?5 AND ABS(resets_at_epoch - ?6) < ?7;
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw PulseStorageError.prepareFailed(String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(stmt) }
        for (index, value) in [window.provider.rawValue, window.accountHash, window.poolId, window.windowId].enumerated() { bindText(stmt, Int32(index + 1), value) }
        sqlite3_bind_double(stmt, 5, window.capturedAt.timeIntervalSince1970)
        sqlite3_bind_double(stmt, 6, reset)
        sqlite3_bind_double(stmt, 7, seconds)
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        return colOptionalDouble(stmt, 0).map(Date.init(timeIntervalSince1970:))
    }

    /// What was sent lately, newest first.
    public func fetchRecentAlerts(limit: Int) throws -> [SentAlert] {
        guard let db else { return [] }
        let sql = "SELECT dedup_key, provider_id, threshold_kind, triggered_at_epoch FROM alert_dedup WHERE threshold_kind <> '\(Self.alertCycleKind)' ORDER BY triggered_at_epoch DESC LIMIT ?;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return [] }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int(stmt, 1, Int32(limit))
        var out: [SentAlert] = []
        try Self.forEachRow(stmt) {
            guard let provider = ProviderID(rawValue: colText(stmt, 1) ?? ""), let kind = AlertKind(rawValue: colText(stmt, 2) ?? "") else { return }
            out.append(SentAlert(id: colText(stmt, 0) ?? "", provider: provider, kind: kind, date: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 3))))
        }
        return out
    }

    /// Tokens per tool by the number of full hours before `now`, so that the latest entry is always a whole hour.
    public func fetchRecentHours(before now: Date, days: Int = UnusualUsage.historyDays) throws -> [ProviderID: [Int: Int64]] {
        guard let db else { return [:] }
        let sql = """
        SELECT provider_id, CAST((?1 - timestamp_epoch) / 3600 AS INTEGER) AS age, SUM(total_tokens)
        FROM usage_events WHERE timestamp_epoch > ?1 - ?2 AND timestamp_epoch <= ?1 GROUP BY provider_id, age;
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw PulseStorageError.prepareFailed(String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_double(stmt, 1, now.timeIntervalSince1970)
        sqlite3_bind_double(stmt, 2, Double(days) * 86_400)
        var out: [ProviderID: [Int: Int64]] = [:]
        try Self.forEachRow(stmt) {
            guard let provider = ProviderID(rawValue: colText(stmt, 0) ?? "") else { return }
            out[provider, default: [:]][Int(sqlite3_column_int64(stmt, 1))] = sqlite3_column_int64(stmt, 2)
        }
        return out
    }

    public func fetchResetBaseline(key: String) throws -> ResetBaselineRecord? {
        guard let db else { return nil }
        let sql = "SELECT baseline_key, provider_id, account_hash, pool_id, window_id, last_used_percent, last_reset_epoch, last_alert_epoch FROM reset_baselines WHERE baseline_key = ?;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return nil }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, key)
        guard sqlite3_step(stmt) == SQLITE_ROW, let pid = ProviderID(rawValue: colText(stmt, 1) ?? "") else { return nil }
        return ResetBaselineRecord(
            baselineKey: colText(stmt, 0) ?? key,
            provider: pid,
            accountHash: colText(stmt, 2) ?? "default",
            poolId: colText(stmt, 3) ?? "default",
            windowId: colText(stmt, 4) ?? "default",
            lastUsedPercent: colOptionalDouble(stmt, 5),
            lastResetEpoch: colOptionalDouble(stmt, 6),
            lastAlertEpoch: colOptionalDouble(stmt, 7)
        )
    }

    public func upsertResetBaseline(_ record: ResetBaselineRecord) throws {
        guard let db else { return }
        let sql = "INSERT OR REPLACE INTO reset_baselines (baseline_key, provider_id, account_hash, pool_id, window_id, last_used_percent, last_reset_epoch, last_alert_epoch) VALUES (?, ?, ?, ?, ?, ?, ?, ?);"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, record.baselineKey)
        bindText(stmt, 2, record.provider.rawValue)
        bindText(stmt, 3, record.accountHash)
        bindText(stmt, 4, record.poolId)
        bindText(stmt, 5, record.windowId)
        bindOptionalDouble(stmt, 6, record.lastUsedPercent)
        bindOptionalDouble(stmt, 7, record.lastResetEpoch)
        bindOptionalDouble(stmt, 8, record.lastAlertEpoch)
        sqlite3_step(stmt)
    }

    // MARK: - Clear Pulse Data & Export

    public func clearAllPulseData() throws {
        usageRevision &+= 1
        try inTransaction {
            for table in [
                "quota_snapshots", "provider_health", "usage_events", "file_cursors",
                "custom_pricing_rules", "project_group_paths", "project_groups",
                "subscriptions", "alert_dedup", "reset_baselines", "dsh_message_owners"
            ] {
                try exec("DELETE FROM \(table);")
            }
        }
        try? exec("VACUUM;")
    }

    private func exportEvents(from start: Date, to end: Date, selection: UsageSelection) throws -> [UsageEvent] {
        var groups: [String: ProjectGroup] = [:]
        if selection.projectID != nil || !selection.query.isEmpty {
            for group in try fetchProjectGroups() { for path in group.paths { groups[path] = group } }
        }
        let providers = selection.provider.map { Set([$0]) }
        return try fetchUsageEvents(from: start, to: end, providers: providers).filter { event in
            let path = event.projectPath?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return selection.includes(event, group: groups[path])
        }.map { event in
            guard let calendar = selection.calendar else { return event }
            var copy = event
            copy.localDay = PulseDateHelpers.localDayString(from: event.timestamp, calendar: calendar)
            copy.localHour = calendar.component(.hour, from: event.timestamp)
            return copy
        }
    }

    public func exportJSON(from start: Date, to end: Date, selection: UsageSelection? = nil) throws -> Data {
        let events = try exportEvents(from: start, to: end, selection: selection ?? UsageSelection())
        // A selected data export must not leak unrelated accounts or project paths.
        let snapshots = try selection == nil ? fetchLatestQuotaSnapshots() : []
        let groups = try selection == nil ? fetchProjectGroups() : []
        let payload = ExportBundle(exportedAt: Date(), usageEvents: events, latestQuotas: snapshots, projectGroups: groups)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(payload)
    }

    public func exportCSV(from start: Date, to end: Date, selection: UsageSelection = UsageSelection()) throws -> Data {
        let events = try exportEvents(from: start, to: end, selection: selection)
        func quoted(_ text: String) -> String {
            let first = text.drop(while: { $0.isWhitespace }).first
            let prefix = first.map { "=+-@".contains($0) } == true ? "'" : ""
            if prefix.isEmpty && !text.contains(where: { ",\"\n\r".contains($0) }) { return text }
            return "\"" + prefix + text.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        var csv = "event_id,provider,account_hash,local_day,local_hour,model,project_path,input_tokens,cached_input_tokens,output_tokens,reasoning_output_tokens,total_tokens,actual_cost_usd,session_id,cache_write_tokens\n"
        for ev in events {
            let actualStr = ev.actualCostUSD.map { String(format: "%.6f", $0) } ?? ""
            csv += "\(quoted(ev.eventId)),\(ev.provider.rawValue),\(quoted(ev.accountHash)),\(ev.localDay),\(ev.localHour),\(quoted(ev.modelId)),\(quoted(ev.projectPath ?? "")),\(ev.inputTokens),\(ev.cachedInputTokens),\(ev.outputTokens),\(ev.reasoningOutputTokens),\(ev.totalTokens),\(actualStr),\(quoted(ev.sessionId)),\(ev.cacheWriteTokens)\n"
        }
        return Data(csv.utf8)
    }

    // MARK: - Helpers

    private nonisolated func bindText(_ stmt: OpaquePointer, _ idx: Int32, _ value: String) {
        sqlite3_bind_text(stmt, idx, value, -1, sqliteTransient)
    }

    private nonisolated func bindOptionalText(_ stmt: OpaquePointer, _ idx: Int32, _ value: String?) {
        if let value {
            sqlite3_bind_text(stmt, idx, value, -1, sqliteTransient)
        } else {
            sqlite3_bind_null(stmt, idx)
        }
    }

    private nonisolated func bindOptionalDouble(_ stmt: OpaquePointer, _ idx: Int32, _ value: Double?) {
        if let value {
            sqlite3_bind_double(stmt, idx, value)
        } else {
            sqlite3_bind_null(stmt, idx)
        }
    }

    private nonisolated func bindOptionalInt(_ stmt: OpaquePointer, _ idx: Int32, _ value: Int?) {
        if let value {
            sqlite3_bind_int64(stmt, idx, Int64(value))
        } else {
            sqlite3_bind_null(stmt, idx)
        }
    }

    private nonisolated func colText(_ stmt: OpaquePointer, _ idx: Int32) -> String? {
        guard let ptr = sqlite3_column_text(stmt, idx) else { return nil }
        return String(cString: ptr)
    }

    private nonisolated func colOptionalDouble(_ stmt: OpaquePointer, _ idx: Int32) -> Double? {
        sqlite3_column_type(stmt, idx) == SQLITE_NULL ? nil : sqlite3_column_double(stmt, idx)
    }

    private nonisolated func colOptionalInt(_ stmt: OpaquePointer, _ idx: Int32) -> Int? {
        sqlite3_column_type(stmt, idx) == SQLITE_NULL ? nil : Int(sqlite3_column_int64(stmt, idx))
    }

    private struct ExportBundle: Codable {
        let exportedAt: Date
        let usageEvents: [UsageEvent]
        let latestQuotas: [QuotaWindowSnapshot]
        let projectGroups: [ProjectGroup]
    }

    private static let embeddedSchemaSQL = """
    PRAGMA foreign_keys = ON;
    PRAGMA journal_mode = WAL;
    CREATE TABLE IF NOT EXISTS schema_meta (key TEXT PRIMARY KEY, value TEXT NOT NULL);
    CREATE TABLE IF NOT EXISTS quota_snapshots (id INTEGER PRIMARY KEY AUTOINCREMENT, provider_id TEXT NOT NULL, account_hash TEXT NOT NULL, pool_id TEXT NOT NULL, pool_name TEXT NOT NULL, window_id TEXT NOT NULL, window_label TEXT NOT NULL, window_minutes INTEGER, remaining_percent REAL, used_percent REAL, resets_at_epoch REAL, plan_name TEXT, credits_remaining REAL, credits_usd REAL, resets_available_count INTEGER, next_reset_expiry_epoch REAL, source_kind TEXT NOT NULL, captured_at_epoch REAL NOT NULL, starts_at_epoch REAL, billing_kind TEXT, billing_used REAL, billing_limit REAL, billing_currency TEXT, reset_expirations_json TEXT);
    CREATE UNIQUE INDEX IF NOT EXISTS idx_quota_unique ON quota_snapshots (provider_id, account_hash, pool_id, window_id, captured_at_epoch);
    CREATE TABLE IF NOT EXISTS provider_health (provider_id TEXT PRIMARY KEY, status TEXT NOT NULL, source_label TEXT NOT NULL, last_attempt_epoch REAL, last_success_epoch REAL, missed_refreshes INTEGER NOT NULL DEFAULT 0, retry_after_epoch REAL, error_message TEXT, diagnostics_json TEXT);
    CREATE TABLE IF NOT EXISTS usage_events (event_id TEXT PRIMARY KEY, provider_id TEXT NOT NULL, account_hash TEXT NOT NULL, source_kind TEXT NOT NULL, session_id TEXT NOT NULL, turn_id TEXT, project_path TEXT, model_id TEXT NOT NULL, timestamp_epoch REAL NOT NULL, local_day TEXT NOT NULL, local_hour INTEGER NOT NULL, input_tokens INTEGER NOT NULL, cached_input_tokens INTEGER NOT NULL, cache_write_tokens INTEGER NOT NULL DEFAULT 0, output_tokens INTEGER NOT NULL, reasoning_output_tokens INTEGER NOT NULL DEFAULT 0, total_tokens INTEGER NOT NULL, reasoning_included_in_output INTEGER NOT NULL DEFAULT 1, actual_cost_usd REAL, is_api_billed INTEGER NOT NULL DEFAULT 0, cache_write_1h_tokens INTEGER NOT NULL DEFAULT 0, reasoning_effort TEXT, service_tier TEXT, compaction_count INTEGER NOT NULL DEFAULT 0, turn_count INTEGER NOT NULL DEFAULT 0, ttft_ms INTEGER, generation_ms INTEGER);
    CREATE TABLE IF NOT EXISTS file_cursors (file_path TEXT PRIMARY KEY, provider_id TEXT NOT NULL, dev INTEGER NOT NULL, ino INTEGER NOT NULL, byte_offset INTEGER NOT NULL, file_size INTEGER NOT NULL, mtime_ns INTEGER NOT NULL, has_tur INTEGER NOT NULL DEFAULT 0, last_total_in INTEGER NOT NULL DEFAULT 0, last_total_cached INTEGER NOT NULL DEFAULT 0, last_total_out INTEGER NOT NULL DEFAULT 0, last_total_reasoning INTEGER NOT NULL DEFAULT 0, last_total_all INTEGER NOT NULL DEFAULT 0, last_model TEXT, last_cwd TEXT, last_account_hash TEXT, resume_state TEXT, updated_at_epoch REAL NOT NULL);
    CREATE TABLE IF NOT EXISTS custom_pricing_rules (id TEXT PRIMARY KEY, provider_id TEXT, model_pattern TEXT NOT NULL, input_per_mtok REAL NOT NULL, output_per_mtok REAL NOT NULL, cache_read_per_mtok REAL NOT NULL, cache_write_per_mtok REAL NOT NULL DEFAULT 0, effective_date TEXT NOT NULL, source_note TEXT NOT NULL, updated_at_epoch REAL NOT NULL);
    CREATE TABLE IF NOT EXISTS project_groups (id TEXT PRIMARY KEY, display_name TEXT NOT NULL, created_at_epoch REAL NOT NULL);
    CREATE TABLE IF NOT EXISTS project_group_paths (group_id TEXT NOT NULL, directory_path TEXT PRIMARY KEY);
    CREATE TABLE IF NOT EXISTS subscriptions (provider_id TEXT PRIMARY KEY, plan_name TEXT NOT NULL, monthly_amount REAL NOT NULL, currency TEXT NOT NULL DEFAULT 'USD', billing_day INTEGER NOT NULL DEFAULT 1, enabled INTEGER NOT NULL DEFAULT 0);
    CREATE TABLE IF NOT EXISTS alert_dedup (dedup_key TEXT PRIMARY KEY, provider_id TEXT NOT NULL, account_hash TEXT NOT NULL, pool_id TEXT NOT NULL, window_id TEXT NOT NULL, threshold_kind TEXT NOT NULL, window_reset_epoch REAL, triggered_at_epoch REAL NOT NULL);
    CREATE TABLE IF NOT EXISTS reset_baselines (baseline_key TEXT PRIMARY KEY, provider_id TEXT NOT NULL, account_hash TEXT NOT NULL, pool_id TEXT NOT NULL, window_id TEXT NOT NULL, last_used_percent REAL, last_reset_epoch REAL, last_alert_epoch REAL);
    CREATE TABLE IF NOT EXISTS dsh_message_owners (message_key TEXT PRIMARY KEY, owner_session_id TEXT NOT NULL);
    """
}
