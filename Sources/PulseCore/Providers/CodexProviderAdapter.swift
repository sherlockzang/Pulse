import Foundation

public struct CodexSyncSummary: Sendable {
    public let filesDiscovered: Int
    public let filesParsed: Int
    public let eventsIngested: Int
    public let quotaSnapshotsFound: Int
    public let errors: [String]
}

/// Unified Codex adapter:
/// - **Local import**: Incrementally parses `~/.codex/sessions` and `archived_sessions`
///   into SQLite (`usage_events` + `quota_snapshots` separated!).
/// - **Optional online refresh**: Reads `wham/usage` and `wham/rate-limit-reset-credits`
///   separately for each signed-in profile, without persisting or rotating credentials.
public actor CodexProviderAdapter: ProviderAdapter {
    public nonisolated let providerID: ProviderID = .codex
    public let store: PulseSQLiteStore
    public let sessionRoots: [URL]
    public let zstd: (any ZstdDecompressing)?
    public let http: (any HTTPClientProtocol)?
    public let credentials: (any CredentialStoreProtocol)?
    public let autoAuthEnabled: @Sendable () -> Bool
    public let onlineEnabled: @Sendable () -> Bool
    public nonisolated let disclosedEndpoints: [NetworkEndpointDisclosure] = NetworkDisclosures.all.filter { $0.provider == .codex }

    private struct ResetRead {
        let requestedCount: Int
        let checkedAt: Date
        let details: CodexResetCards?
        let complete: Bool
    }
    public nonisolated let accountSource: CodexAccountSource
    private var cardReads: [String: ResetRead] = [:]
    private var retryDates: [String: Date] = [:]
    private var revoked: [String: String] = [:]

    public init(
        store: PulseSQLiteStore,
        sessionRoots: [URL] = CodexJSONLParser.defaultSessionRoots(),
        zstd: (any ZstdDecompressing)? = nil,
        http: (any HTTPClientProtocol)? = nil,
        credentials: (any CredentialStoreProtocol)? = nil,
        autoAuthEnabled: @escaping @Sendable () -> Bool = { false },
        onlineEnabled: @escaping @Sendable () -> Bool = { true },
        accountSource: CodexAccountSource = CodexAccountSource()
    ) {
        self.accountSource = accountSource
        self.store = store
        self.sessionRoots = sessionRoots
        self.zstd = zstd
        self.http = http
        self.credentials = credentials
        self.autoAuthEnabled = autoAuthEnabled
        self.onlineEnabled = onlineEnabled
    }

    /// Reads new or changed logs. Each file is independent, so a few are read at once; storing stays serial.
    public func syncLocalSessions() async -> CodexSyncSummary {
        let parser = CodexJSONLParser(zstd: zstd)
        let roots = sessionRoots
        var parsedCount = 0
        var totalEvents = 0
        var totalQuotas = 0
        var errors: [String] = []
        let known: [String: FileCursor]
        do {
            known = try await store.fetchCursors(for: .codex)
        } catch {
            return CodexSyncSummary(filesDiscovered: 0, filesParsed: 0, eventsIngested: 0, quotaSnapshotsFound: 0,
                                    errors: [error.localizedDescription])
        }
        let (fileCount, changed) = await Task.detached(priority: .utility) {
            let files = CodexJSONLParser.discoverRolloutFiles(in: roots)
            return (files.count, files.filter { !CodexJSONLParser.isUnchanged($0, since: known[$0.path]) })
        }.value

        await withTaskGroup(of: (URL, Result<CodexParsedBatch?, any Error>).self) { group in
            var pending = changed.makeIterator()
            func readNext() {
                guard !Task.isCancelled, let url = pending.next() else { return }
                let cursor = known[url.path]
                group.addTask(priority: .utility) {
                    (url, Result { try parser.parseFile(at: url, previousCursor: cursor) })
                }
            }
            for _ in 0..<Self.concurrentReads { readNext() }
            while let (url, result) = await group.next() {
                readNext()
                do {
                    guard let batch = try result.get() else { continue }
                    try await store.ingest(events: batch.events, quotas: batch.quotaSnapshots,
                                           cursor: batch.updatedCursor,
                                           restating: batch.readFromStart ? batch.namedSessions : [])
                    parsedCount += 1
                    totalEvents += batch.events.count
                    totalQuotas += batch.quotaSnapshots.count
                } catch {
                    errors.append("\(url.lastPathComponent)：\(error.localizedDescription)")
                }
            }
        }
        if parsedCount > 5 {
            await store.releaseMemory(checkpointWAL: true)
        }
        return CodexSyncSummary(
            filesDiscovered: fileCount,
            filesParsed: parsedCount,
            eventsIngested: totalEvents,
            quotaSnapshotsFound: totalQuotas,
            errors: errors
        )
    }

    /// Leaves most cores free: a first scan can cover hundreds of archived logs.
    private static let concurrentReads = max(1, min(4, ProcessInfo.processInfo.activeProcessorCount / 2))

    /// The usage response owns the balance. A missing date never hides a valid count.
    private func resetDetails(
        embedded: CodexResetCards?, account: String, http: any HTTPClientProtocol,
        headers: [String: String], now: Date
    ) async -> CodexResetCards? {
        guard let embedded, embedded.count > 0 else {
            cardReads[account] = nil
            return nil
        }
        if embedded.dates.count == embedded.count {
            cardReads[account] = nil
            return embedded
        }
        // On count/account changes invalidate immediately, even inside the normal one-hour TTL.
        let previous = cardReads[account].flatMap { $0.requestedCount == embedded.count ? $0 : nil }
        if let previous {
            let elapsed = now.timeIntervalSince(previous.checkedAt)
            let crossedExpiry = previous.details?.dates.contains { previous.checkedAt < $0 && $0 <= now } == true
            if elapsed >= 0, elapsed < (previous.complete ? 3600 : 300), !crossedExpiry {
                return previous.details
            }
        }
        guard onlineEnabled(), let url = URL(string: "https://chatgpt.com/backend-api/wham/rate-limit-reset-credits") else { return nil }
        var detailHeaders = headers
        detailHeaders["OpenAI-Beta"] = "codex-1"
        detailHeaders["originator"] = "Codex Desktop"
        var list: CodexResetCards?
        if let response = try? await http.send(PulseHTTPRequest(method: "GET", url: url, headers: detailHeaders, timeoutSeconds: 8)),
           (200..<300).contains(response.statusCode),
           let parsed = CodexResetCards.parse(response.body), parsed.count == embedded.count {
            list = parsed
        }
        // A recycled balance may have the same count after an older card expired.
        let usablePrevious = previous?.details.flatMap { old in
            old.dates.contains(where: { $0 <= now }) ? nil : old
        }
        let selected = list ?? usablePrevious
        cardReads[account] = ResetRead(requestedCount: embedded.count, checkedAt: now,
                             details: selected, complete: list?.dates.count == embedded.count)
        return selected
    }

    private func logins() -> CodexLogins {
        var result = accountSource.discover(allowLocal: autoAuthEnabled(), credentials: onlineEnabled() ? credentials : nil)
        // A revoked session stays hidden only until that login changes. An ordinary timeout
        // or rate limit must never be interpreted as a logout.
        revoked = revoked.filter { key, stamp in
            guard let login = result.byID[key] else { return false }
            return PulseCrypto.anonymousHash(login.token) == stamp
        }
        for id in revoked.keys { result.byID[id] = nil }
        result.directory.accounts.removeAll { result.byID[$0.id] == nil }
        let live = Set(result.byID.keys)
        cardReads = cardReads.filter { live.contains($0.key) }
        retryDates = retryDates.filter { live.contains($0.key) }
        return result
    }

    public func accountDirectory() -> CodexAccountDirectory { logins().directory }

    private struct Read: Sendable {
        var windows: [QuotaWindowSnapshot] = []
        var issue: String?
        var retry: Date?
        var revoked = false
    }

    private func query(_ login: CodexLogin, now: Date) async -> Read {
        let id = login.id
        guard let http, onlineEnabled(), !Task.isCancelled,
              let url = URL(string: "https://chatgpt.com/backend-api/wham/usage") else {
            return Read(issue: "尚未联网查询")
        }
        if let retry = retryDates[id], retry > now {
            return Read(issue: "请求频率受限", retry: retry)
        }
        var headers = ["Authorization": "Bearer \(login.token)", "Accept": "application/json", "User-Agent": "Pulse/2.0"]
        if let accountID = login.accountID { headers["ChatGPT-Account-Id"] = accountID }
        do {
            let response = try await http.send(PulseHTTPRequest(method: "GET", url: url, headers: headers, timeoutSeconds: 10))
            switch response.statusCode {
            case 200..<300: break
            case 401:
                cardReads[id] = nil
                return Read(issue: "请重新登录 Codex", revoked: true)
            case 403:
                return Read(issue: "暂无权限，请检查 Codex 登录状态")
            case 429:
                let retry = response.retryAfterDate(now: now) ?? now.addingTimeInterval(300)
                retryDates[id] = retry
                return Read(issue: "请求频率受限", retry: retry)
            default:
                return Read(issue: "额度查询失败（HTTP \(response.statusCode)）")
            }
            guard let body = (try? JSONSerialization.jsonObject(with: response.body)) as? [String: Any] else {
                return Read(issue: "暂未收到可用额度")
            }
            if let claimed = body["account_id"] as? String, let expected = login.accountID,
               !claimed.isEmpty, claimed != expected {
                return Read(issue: "返回的账号不匹配，已忽略")
            }
            let details = await resetDetails(embedded: CodexResetCards.embedded(in: body),
                                             account: id, http: http, headers: headers, now: now)
            let windows = CodexQuotaMapper.fromWhamUsage(body: body, details: details, headers: response.headers,
                                                          accountHash: id, capturedAt: now)
            guard !windows.isEmpty else { return Read(issue: "服务暂未提供额度窗口") }
            retryDates[id] = nil
            return Read(windows: windows)
        } catch {
            return Read(issue: "暂时无法连接 Codex")
        }
    }

    private func readAll(_ users: CodexLogins, now: Date) async -> [String: Read] {
        guard onlineEnabled(), http != nil else {
            cardReads.removeAll()
            retryDates.removeAll()
            return [:]
        }
        // Bound concurrency even if a large number of profiles is installed.
        return await withTaskGroup(of: (String, Read).self) { group in
            var pending = users.directory.accounts.compactMap { users.byID[$0.id] }.makeIterator()
            var result: [String: Read] = [:]
            for _ in 0..<3 {
                if let login = pending.next() {
                    group.addTask { (login.id, await self.query(login, now: now)) }
                }
            }
            for await (key, read) in group {
                result[key] = read
                if let login = pending.next(), !Task.isCancelled {
                    group.addTask { (login.id, await self.query(login, now: now)) }
                }
            }
            return result
        }
    }

    public func fetchQuota(now: Date) async -> ProviderFetchResult {
        let before = logins()
        async let queries = readAll(before, now: now)
        let sync = await syncLocalSessions()
        let reads = await queries
        let online = onlineEnabled() && http != nil
        for (id, read) in reads where read.revoked {
            if let login = before.byID[id] { revoked[id] = PulseCrypto.anonymousHash(login.token) }
        }
        // Reconcile after suspension so a late response cannot re-add a signed-out profile.
        let current = logins()
        let directory = current.directory
        var detail = "已扫描 \(sync.filesDiscovered) 个会话文件，本次增量更新 \(sync.filesParsed) 个。"
        let issue = UsageLogSummary.issue(tool: "Codex", errors: sync.errors)
        if let issue { detail = issue + detail }
        let local = (try? await store.fetchLatestQuotaSnapshots(for: .codex, sourceKind: "codex_local_log")) ?? []
        if directory.accounts.isEmpty {
            // Explicit local-only mode keeps anonymous usage working. Managed profiles are
            // never created from history (including when the last account was signed out).
            if !autoAuthEnabled(), before.byID.isEmpty, !local.isEmpty {
                let latest = ProviderQuotaState(provider: .codex, health: .init(provider: .codex, status: .normal,
                                               sourceLabel: "本地 Codex 会话日志"), windows: local)
                return ProviderFetchResult(provider: .codex, status: .normal, sourceLabel: "本地 Codex 会话日志",
                                           windows: latest.windows, diagnosticsDetail: detail, usageIssue: issue)
            }
            return ProviderFetchResult(provider: .codex, status: .disconnected, sourceLabel: "Codex 账号",
                                       errorMessage: "暂无已登录的 Codex 账号", diagnosticsDetail: detail,
                                       codexAccounts: CodexAccountReport(directory: directory, states: [:]), usageIssue: issue)
        }
        let needCache = directory.accounts.contains { reads[$0.id]?.windows.isEmpty != false }
        let cache = online && needCache
            ? (try? await store.fetchLatestQuotaSnapshots(for: .codex, sourceKind: "codex_wham_api")) ?? [] : []
        var states: [String: ProviderQuotaState] = [:]
        var updates: [QuotaWindowSnapshot] = []
        var available = 0
        for account in directory.accounts {
            let id = account.id
            let read = online && before.byID[id]?.token == current.byID[id]?.token ? reads[id] : nil
            var windows = read?.windows ?? []
            let live = !windows.isEmpty
            if live { updates += windows }
            if !live {
                let cached = cache.filter { $0.accountHash == id }
                let logs = local.filter { $0.accountHash == id }
                // Preserve a coherent last API response, including its own reset-card dates.
                let candidates = !cached.isEmpty ? cached : logs
                let latest = candidates.map(\.capturedAt).max()
                windows = candidates.filter { $0.capturedAt == latest }
            }
            let ok = live || (!online && !windows.isEmpty)
            if ok { available += 1 }
            let health = ProviderHealthRecord(provider: .codex, status: ok ? .normal : .stale,
                sourceLabel: live ? "ChatGPT 额度 · 本地用量" : windows.first?.sourceKind == "codex_wham_api" ? "上次同步" : "本地 Codex 日志",
                lastAttemptAt: now, lastSuccessAt: windows.first?.capturedAt,
                missedRefreshes: ok ? 0 : 1, retryAfter: read?.retry,
                errorMessage: ok ? nil : read?.issue ?? (online ? "等待同步" : "尚无本地额度记录"),
                diagnosticsDetail: detail)
            states[id] = ProviderQuotaState(provider: .codex, health: health, windows: windows)
        }
        let label = online ? "ChatGPT 额度 · 本地用量" : "本地 Codex 会话日志"
        let ok = available > 0
        return ProviderFetchResult(provider: .codex, status: ok ? .normal : .stale,
            sourceLabel: label, windows: updates, retryAfter: ok ? nil : states.values.compactMap(\.health.retryAfter).min(),
            errorMessage: ok ? nil : states.values.first?.health.errorMessage,
            diagnosticsDetail: "已同步 \(available)/\(directory.accounts.count) 个账号。\(detail)",
            codexAccounts: CodexAccountReport(directory: directory, states: states), usageIssue: issue)
    }
}
