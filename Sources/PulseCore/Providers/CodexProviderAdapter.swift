import Foundation

public struct CodexSyncSummary: Sendable {
    public let filesDiscovered: Int
    public let filesParsed: Int
    public let eventsIngested: Int
    public let quotaSnapshotsFound: Int
    public let errors: [String]
}

/// Unified Codex adapter:
/// - **Offline default (zero network calls)**: Incrementally parses `~/.codex/sessions` and `archived_sessions`
///   into SQLite (`usage_events` + `quota_snapshots` separated!).
/// - **Optional online refresh (default OFF, user opt-in)**: Reads `wham/usage` and `wham/rate-limit-reset-credits`
///   read-only using an explicit user-authorized token stored in Keychain (never automatically exports `~/.codex/auth.json`).
public struct CodexProviderAdapter: ProviderAdapter {
    public let providerID: ProviderID = .codex
    public let store: PulseSQLiteStore
    public let sessionRoots: [URL]
    public let zstd: (any ZstdDecompressing)?
    public let http: (any HTTPClientProtocol)?
    public let credentials: (any CredentialStoreProtocol)?
    public let onlineEnabled: @Sendable () -> Bool
    public let disclosedEndpoints: [NetworkEndpointDisclosure] = NetworkDisclosures.all.filter { $0.provider == .codex }

    public init(
        store: PulseSQLiteStore,
        sessionRoots: [URL] = CodexJSONLParser.defaultSessionRoots(),
        zstd: (any ZstdDecompressing)? = nil,
        http: (any HTTPClientProtocol)? = nil,
        credentials: (any CredentialStoreProtocol)? = nil,
        onlineEnabled: @escaping @Sendable () -> Bool = { false }
    ) {
        self.store = store
        self.sessionRoots = sessionRoots
        self.zstd = zstd
        self.http = http
        self.credentials = credentials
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
                let supersede: Set<String> = batch.foundTUR ? [batch.sessionId] : []
                try await store.upsertUsageEvents(batch.events, supersedeLegacyTCForSessions: supersede)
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

    public func fetchQuota(now: Date) async -> ProviderFetchResult {
        let sync = await syncLocalSessions()

        // Optional online refresh ONLY if explicitly enabled by user AND authorized token exists in Pulse Keychain.
        if onlineEnabled(),
           let http,
           let token = credentials?.readSecret(account: "codex.oauth.accessToken"),
           !token.isEmpty {
            let accountId = credentials?.readSecret(account: "codex.oauth.accountId")
            let accountHash = PulseCrypto.anonymousHash(accountId ?? token)
            var headers: [String: String] = [
                "Authorization": "Bearer \(token)",
                "Accept": "application/json",
                "User-Agent": "Pulse/1.0"
            ]
            if let accountId, !accountId.isEmpty {
                headers["ChatGPT-Account-Id"] = accountId
            }
            if let usageURL = URL(string: "https://chatgpt.com/backend-api/wham/usage") {
                do {
                    let resp = try await http.send(PulseHTTPRequest(method: "GET", url: usageURL, headers: headers))
                    if (200..<300).contains(resp.statusCode) {
                        var resetData: Data?
                        if let resetURL = URL(string: "https://chatgpt.com/backend-api/wham/rate-limit-reset-credits") {
                            var rHeaders = headers
                            rHeaders["OpenAI-Beta"] = "codex-1"
                            rHeaders["originator"] = "Codex Desktop"
                            if let rResp = try? await http.send(PulseHTTPRequest(method: "GET", url: resetURL, headers: rHeaders)),
                               (200..<300).contains(rResp.statusCode) {
                                resetData = rResp.body
                            }
                        }
                        let onlineWindows = CodexQuotaMapper.fromWhamUsage(
                            usageData: resp.body,
                            resetCreditsData: resetData,
                            headers: resp.headers,
                            accountHash: accountHash,
                            capturedAt: now
                        )
                        if !onlineWindows.isEmpty {
                            return ProviderFetchResult(
                                provider: .codex,
                                status: .normal,
                                sourceLabel: "ChatGPT 在线端点 + 本地日志",
                                windows: onlineWindows,
                                diagnosticsDetail: "已扫描 \(sync.filesDiscovered) 个会话文件，本次新增解析 \(sync.filesParsed) 个。"
                            )
                        }
                    } else if resp.statusCode == 401 || resp.statusCode == 403 {
                        return ProviderFetchResult(
                            provider: .codex,
                            status: .permissionDenied,
                            sourceLabel: "ChatGPT 在线端点",
                            errorMessage: "授权已失效（HTTP \(resp.statusCode)），请在 设置 → 数据源 重新授权"
                        )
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
                    // Fall through to local snapshot with diagnostic note.
                }
            }
        }

        // Default offline path: read latest local rollout rate_limits snapshots stored in SQLite.
        let latestLocal = (try? await store.fetchLatestQuotaSnapshots(for: .codex)) ?? []
        if !latestLocal.isEmpty {
            let newest = latestLocal.map(\.capturedAt).max() ?? now
            let ageMinutes = Int(max(0, now.timeIntervalSince(newest)) / 60)
            let detail = "已扫描 \(sync.filesDiscovered) 个文件，本次增量更新 \(sync.filesParsed) 个，新增 \(sync.eventsIngested) 条事件；最近本地额度采样距今 \(ageMinutes) 分钟。"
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
                errorMessage: "未在 ~/.codex/sessions 找到会话日志"
            )
        }
        return ProviderFetchResult(
            provider: .codex,
            status: .stale,
            sourceLabel: "本地 Codex 会话日志",
            errorMessage: "已发现日志但尚无 rate_limits 额度快照"
        )
    }
}
