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
///   read-only using an explicit user-authorized token stored in Keychain (never automatically exports `~/.codex/auth.json`).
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
        let account: String
        let requestedCount: Int
        let checkedAt: Date
        let details: CodexResetCards?
        let complete: Bool
    }
    private var lastRead: ResetRead?

    public init(
        store: PulseSQLiteStore,
        sessionRoots: [URL] = CodexJSONLParser.defaultSessionRoots(),
        zstd: (any ZstdDecompressing)? = nil,
        http: (any HTTPClientProtocol)? = nil,
        credentials: (any CredentialStoreProtocol)? = nil,
        autoAuthEnabled: @escaping @Sendable () -> Bool = { false },
        onlineEnabled: @escaping @Sendable () -> Bool = { true }
    ) {
        self.store = store
        self.sessionRoots = sessionRoots
        self.zstd = zstd
        self.http = http
        self.credentials = credentials
        self.autoAuthEnabled = autoAuthEnabled
        self.onlineEnabled = onlineEnabled
    }

    public func syncLocalSessions() async -> CodexSyncSummary {
        let parser = CodexJSONLParser(zstd: zstd)
        let roots = sessionRoots
        let files = await Task.detached(priority: .utility) {
            CodexJSONLParser.discoverRolloutFiles(in: roots)
        }.value
        var parsedCount = 0
        var totalEvents = 0
        var totalQuotas = 0
        var errors: [String] = []

        for url in files {
            do {
                let prevCursor = try await store.fetchCursor(for: url.path)
                let batch = try await Task.detached(priority: .utility) {
                    try parser.parseFile(at: url, previousCursor: prevCursor)
                }.value
                guard let batch else {
                    continue
                }
                parsedCount += 1
                if batch.didResetFile {
                    try await store.deleteEvents(forSession: batch.sessionId, provider: .codex)
                }
                try await store.upsertUsageEvents(batch.events)
                if !batch.quotaSnapshots.isEmpty {
                    try await store.insertQuotaSnapshots(batch.quotaSnapshots)
                }
                try await store.upsertCursor(batch.updatedCursor)
                totalEvents += batch.events.count
                totalQuotas += batch.quotaSnapshots.count
            } catch {
                errors.append("\(url.lastPathComponent): \(error.localizedDescription)")
            }
        }
        if parsedCount > 5 {
            await store.releaseMemory(checkpointWAL: true)
        }
        return CodexSyncSummary(
            filesDiscovered: files.count,
            filesParsed: parsedCount,
            eventsIngested: totalEvents,
            quotaSnapshotsFound: totalQuotas,
            errors: errors
        )
    }

    /// The usage response owns the balance. A missing date never hides a valid count.
    private func resetDetails(
        embedded: CodexResetCards?, account: String, http: any HTTPClientProtocol,
        headers: [String: String], now: Date
    ) async -> CodexResetCards? {
        if lastRead?.account != account { lastRead = nil }
        guard let embedded, embedded.count > 0 else {
            lastRead = nil
            return nil
        }
        if embedded.dates.count == embedded.count {
            lastRead = nil
            return embedded
        }
        // On count/account changes invalidate immediately, even inside the normal one-hour TTL.
        let previous = lastRead.flatMap { $0.requestedCount == embedded.count ? $0 : nil }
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
        lastRead = ResetRead(account: account, requestedCount: embedded.count, checkedAt: now,
                             details: selected, complete: list?.dates.count == embedded.count)
        return selected
    }

    public func fetchQuota(now: Date) async -> ProviderFetchResult {
        let sync = await syncLocalSessions()

        // Online refresh: prefers Pulse Keychain, then strictly read-only `~/.codex/auth.json` auto-discovery.
        let online = onlineEnabled()
        var fallback = online ? "未读取到 Codex 登录信息" : nil
        if !online { lastRead = nil }
        if online,
           let http,
           let auth = resolveAuth() {
            let token = auth.accessToken
            let accountId = auth.accountId
            let accountHash = PulseCrypto.anonymousHash(accountId ?? token)
            var headers: [String: String] = [
                "Authorization": "Bearer \(token)",
                "Accept": "application/json",
                "User-Agent": "Pulse/2.0"
            ]
            if let accountId, !accountId.isEmpty {
                headers["ChatGPT-Account-Id"] = accountId
            }
            if let usageURL = URL(string: "https://chatgpt.com/backend-api/wham/usage") {
                do {
                    let resp = try await http.send(PulseHTTPRequest(method: "GET", url: usageURL, headers: headers))
                    fallback = "Codex 在线查询失败（HTTP \(resp.statusCode)）"
                    if (200..<300).contains(resp.statusCode),
                       let body = (try? JSONSerialization.jsonObject(with: resp.body)) as? [String: Any] {
                        fallback = "在线响应缺少可用额度窗口"
                        let cards = await resetDetails(embedded: CodexResetCards.embedded(in: body),
                                                       account: accountHash, http: http, headers: headers, now: now)
                        let onlineWindows = CodexQuotaMapper.fromWhamUsage(
                            body: body,
                            details: cards,
                            headers: resp.headers,
                            accountHash: accountHash,
                            capturedAt: now
                        )
                        if onlineEnabled(), !onlineWindows.isEmpty {
                            return ProviderFetchResult(
                                provider: .codex,
                                status: .normal,
                                sourceLabel: "ChatGPT 额度 · 本地用量",
                                windows: onlineWindows,
                                diagnosticsDetail: "已扫描 \(sync.filesDiscovered) 个会话文件，本次新增解析 \(sync.filesParsed) 个。"
                            )
                        }
                    } else if resp.statusCode == 401 || resp.statusCode == 403 {
                        lastRead = nil
                        fallback = "请在 Codex 中确认登录状态"
                    } else if resp.statusCode == 429 {
                        return ProviderFetchResult(
                            provider: .codex,
                            status: .stale,
                            sourceLabel: "ChatGPT 在线端点",
                            retryAfter: resp.retryAfterDate(now: now) ?? now.addingTimeInterval(300),
                            errorMessage: "请求频率受限（HTTP 429）"
                        )
                    }
                } catch {
                    fallback = "暂时无法连接 Codex"
                }
            }
        }

        // Default offline path: read latest local rollout rate_limits snapshots stored in SQLite.
        let latestLocal = (try? await store.fetchLatestQuotaSnapshots(for: .codex, sourceKind: "codex_local_log")) ?? []
        if !latestLocal.isEmpty {
            let newest = latestLocal.map(\.capturedAt).max() ?? now
            let ageMinutes = Int(max(0, now.timeIntervalSince(newest)) / 60)
            let detail = (fallback.map { $0 + " · " } ?? "") + "已扫描 \(sync.filesDiscovered) 个文件，本次增量更新 \(sync.filesParsed) 个，新增 \(sync.eventsIngested) 条事件；最近本地额度采样距今 \(ageMinutes) 分钟。"
            return ProviderFetchResult(
                provider: .codex,
                status: .normal,
                sourceLabel: "本地 Codex 会话日志",
                windows: latestLocal,
                diagnosticsDetail: sync.errors.isEmpty ? detail : detail + " 跳过错误：\(sync.errors.prefix(2).joined(separator: "; "))"
            )
        }

        if sync.filesDiscovered == 0 {
            return ProviderFetchResult(
                provider: .codex,
                status: .disconnected,
                sourceLabel: "本地 Codex 会话日志",
                errorMessage: fallback ?? "未在 ~/.codex/sessions 找到会话日志"
            )
        }
        return ProviderFetchResult(
            provider: .codex,
            status: .stale,
            sourceLabel: "本地 Codex 会话日志",
            errorMessage: fallback ?? "已发现日志但尚无 rate_limits 额度快照"
        )
    }

    private func resolveAuth() -> (accessToken: String, accountId: String?)? {
        if let token = credentials?.readSecret(account: "codex.oauth.accessToken"), !token.isEmpty {
            return (token, credentials?.readSecret(account: "codex.oauth.accountId"))
        }
        guard autoAuthEnabled() else { return nil }
        // Strictly read-only discovery of local Codex CLI `auth.json` (never writes or rotates).
        let home = FileManager.default.homeDirectoryForCurrentUser
        var candidates: [URL] = []
        if let codexHome = ProcessInfo.processInfo.environment["CODEX_HOME"], !codexHome.isEmpty {
            candidates.append(URL(fileURLWithPath: codexHome).appendingPathComponent("auth.json"))
        }
        candidates.append(home.appendingPathComponent(".config/codex/auth.json"))
        candidates.append(home.appendingPathComponent(".codex/auth.json"))

        for url in candidates where FileManager.default.fileExists(atPath: url.path) {
            guard let data = try? Data(contentsOf: url),
                  let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { continue }
            if let tokens = root["tokens"] as? [String: Any],
               let access = tokens["access_token"] as? String, !access.isEmpty {
                return (access, tokens["account_id"] as? String)
            }
            if let access = root["access_token"] as? String, !access.isEmpty {
                return (access, root["account_id"] as? String)
            }
        }
        return nil
    }
}
