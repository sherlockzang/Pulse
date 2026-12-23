import Foundation

public struct AntigravitySyncSummary: Sendable {
    public let filesDiscovered: Int
    public let filesParsed: Int
    public let eventsIngested: Int
    public var errors: [String] = []
}

/// Unified Antigravity adapter:
/// 1. Incrementally scans `~/.gemini/antigravity*/brain/**/transcript.jsonl` (+ `conversation_summaries.db`) into SQLite.
/// 2. Live quota via priority chain:
///    - Google Cloud Code (`loadCodeAssist` + daily-first `retrieveUserQuotaSummary`, exact `antigravity/hub/2.24.0` UA)
///      reading `gemini`/`antigravity` from macOS Keychain (read-only; ZERO hardcoded OAuth client secrets in repo!).
///    - Official `agy usage --json` CLI.
///    - Cached statusline / imported JSON snapshot.
public actor AntigravityProviderAdapter: ProviderAdapter {
    public nonisolated let providerID: ProviderID = .antigravity
    public let commandRunner: any CommandRunnerProtocol
    public let http: (any HTTPClientProtocol)?
    public let credentials: (any CredentialStoreProtocol)?
    public let store: PulseSQLiteStore
    public let autoAuthEnabled: @Sendable () -> Bool
    public nonisolated let disclosedEndpoints: [NetworkEndpointDisclosure] = NetworkDisclosures.all.filter { $0.provider == .antigravity }

    private var lastOfficialRead: Date?
    private var latestOfficialWindows = [QuotaWindowSnapshot]()
    private var pendingUsage = false
    private var lastAttempt: Date?
    private var cachedPlan: String?
    private var cachedProject: String?
    private var codeAssistCheckedAt: Date?

    private static let cloudBases = [
        "https://cloudcode-pa.googleapis.com",
        "https://daily-cloudcode-pa.googleapis.com"
    ]
    private static let summaryBases = [
        "https://daily-cloudcode-pa.googleapis.com",
        "https://cloudcode-pa.googleapis.com"
    ]
    private static let codeAssistPayload = Data(
        #"{"metadata":{"ideType":"ANTIGRAVITY","platform":"PLATFORM_UNSPECIFIED","pluginType":"GEMINI"}}"#.utf8
    )
    private static let userAgent: String = {
        #if arch(arm64)
        let arch = "arm64"
        #else
        let arch = "amd64"
        #endif
        return "antigravity/hub/2.24.0 (aidev_client; os_type=darwin; arch=\(arch))"
    }()

    public init(
        commandRunner: any CommandRunnerProtocol,
        store: PulseSQLiteStore,
        http: (any HTTPClientProtocol)? = nil,
        credentials: (any CredentialStoreProtocol)? = nil,
        autoAuthEnabled: @escaping @Sendable () -> Bool = { true }
    ) {
        self.commandRunner = commandRunner
        self.store = store
        self.http = http
        self.credentials = credentials
        self.autoAuthEnabled = autoAuthEnabled
    }

    public func syncLocalTranscripts() async -> AntigravitySyncSummary {
        let scanner = AntigravityScanner()
        let (files, workspaceMap) = await Task.detached(priority: .utility) {
            (AntigravityScanner.discoverTranscripts(), AntigravityScanner.loadWorkspaceMap())
        }.value

        var parsed = 0
        var ingested = 0
        var errors: [String] = []
        let known: [String: FileCursor]
        do {
            known = try await store.fetchCursors(for: .antigravity)
        } catch {
            return AntigravitySyncSummary(filesDiscovered: files.count, filesParsed: 0, eventsIngested: 0, errors: [error.localizedDescription])
        }
        let changed = await Task.detached(priority: .utility) {
            files.filter { !AntigravityScanner.isUnchanged($0, since: known[$0.path]) }
        }.value
        for url in changed {
            do {
                let batch = try await Task.detached(priority: .utility) {
                    try scanner.parseFile(at: url, previousCursor: known[url.path], workspaceMap: workspaceMap)
                }.value
                guard let batch else { continue }
                try await store.ingest(events: batch.events, quotas: [], cursor: batch.updatedCursor, restated: false)
                parsed += 1
                ingested += batch.events.count
            } catch {
                errors.append("\(url.lastPathComponent)：\(error.localizedDescription)")
            }
        }
        return AntigravitySyncSummary(filesDiscovered: files.count, filesParsed: parsed, eventsIngested: ingested, errors: errors)
    }

    public func fetchQuota(now: Date) async -> ProviderFetchResult {
        await fetchQuota(now: now, force: false)
    }

    /// Prefer Google's supported CLI. Running a second --help subprocess at every
    /// refresh doubles startup work, and some CLI builds send help only to stderr.
    public func fetchQuota(now: Date, force: Bool) async -> ProviderFetchResult {
        let sync = await syncLocalTranscripts()
        return await readQuota(now: now, force: force, sync: sync)
            .noting(usageIssue: UsageLogSummary.issue(tool: "Antigravity", errors: sync.errors))
    }

    private func readQuota(now: Date, force: Bool, sync: AntigravitySyncSummary) async -> ProviderFetchResult {
        let syncNote = "已扫描 \(sync.filesDiscovered) 个转录文件，更新 \(sync.filesParsed) 个。"
        pendingUsage = pendingUsage || sync.filesParsed > 0
        var problem: String?
        let home = FileManager.default.homeDirectoryForCurrentUser
        let dirs = ["Library/Application Support/Pulse/Tools", ".local/bin"].map {
            home.appendingPathComponent($0, isDirectory: true).path
        } + ["/opt/homebrew/bin", "/usr/local/bin"]
        let enabled = autoAuthEnabled()
        let binary = enabled ? commandRunner.findExecutable(named: "agy", extraDirectories: dirs) : nil
        if let binary {
            let interval: TimeInterval = pendingUsage ? 100 : 480
            let passedReset = latestOfficialWindows.contains { ($0.resetsAt ?? .distantFuture) <= now }
            let lastSuccess = lastOfficialRead ?? .distantPast
            if !force && !passedReset && !latestOfficialWindows.isEmpty &&
               now.timeIntervalSince(lastSuccess) < interval && lastAttempt == lastOfficialRead {
                return ProviderFetchResult(provider: .antigravity, status: .normal,
                    sourceLabel: "官方 agy · 本地日志", windows: latestOfficialWindows,
                    diagnosticsDetail: syncNote)
            }
            if force || now.timeIntervalSince(lastAttempt ?? .distantPast) >= 90 {
                lastAttempt = now
                do {
                    let result = try await commandRunner.run(executable: binary, arguments: ["usage", "--json"], timeoutSeconds: 25)
                    if result.exitCode == 0 {
                        let windows = AntigravityQuotaMapper.fromOfficialCLIJSON(result.stdout, capturedAt: now)
                        if !windows.isEmpty {
                            lastOfficialRead = now
                            latestOfficialWindows = windows
                            pendingUsage = false
                            return ProviderFetchResult(provider: .antigravity, status: .normal,
                                sourceLabel: "官方 agy · 本地日志", windows: windows, diagnosticsDetail: syncNote)
                        }
                        problem = "官方 agy 本次未返回可用的额度窗口"
                    } else {
                        problem = "官方 agy 暂未取得额度，请确认 Antigravity 已登录，再点刷新"
                    }
                } catch {
                    problem = "官方 agy 查询超时或无法运行"
                }
            } else {
                problem = "正在等待下次额度查询"
            }
        } else if enabled {
            problem = "未找到 agy，仍在统计本地用量"
        } else {
            problem = "未启用本机登录授权，可选择导入额度文件"
        }

        // Compatibility fallback: Google Cloud Code API using Keychain `gemini`/`antigravity` session (read-only)
        if autoAuthEnabled(), let http {
            if let raw = await commandRunner.readExternalKeychainPassword(service: "gemini", account: "antigravity"),
               let token = Self.decodeKeychainToken(raw) {
                var accessToken = Self.usableAccessToken(from: token, now: now)
                // Optional refresh ONLY if user supplied their own OAuth clientId/secret in Pulse Keychain (zero hardcoded secrets!)
                if accessToken == nil,
                   let refresh = token.refreshToken,
                   let clientId = credentials?.readSecret(account: "antigravity.oauth.clientId"),
                   let clientSecret = credentials?.readSecret(account: "antigravity.oauth.clientSecret"),
                   !clientId.isEmpty, !clientSecret.isEmpty {
                    accessToken = await refreshToken(refresh, clientId: clientId, clientSecret: clientSecret, http: http)
                }

                if let accessToken {
                    let result = await fetchCloudCode(accessToken: accessToken, http: http, now: now, syncNote: syncNote)
                    if let result {
                        return result
                    }
                } else {
                    // Token present but expired and no refresh secret configured — fall through to agy CLI / cache
                    let cached = (try? await store.fetchLatestQuotaSnapshots(for: .antigravity)) ?? []
                    if !cached.isEmpty {
                        return ProviderFetchResult(
                            provider: .antigravity,
                            status: .stale,
                            sourceLabel: "Cloud Code 缓存 + 本地日志",
                            windows: cached,
                            errorMessage: "本机 Antigravity 令牌已过期（打开 Antigravity 自动续期）",
                            diagnosticsDetail: syncNote
                        )
                    }
                }
            }
        }

        // 3. Cached statusline / imported JSON snapshot
        if let cached = try? await store.fetchLatestQuotaSnapshots(for: .antigravity), !cached.isEmpty {
            let newest = cached.map(\.capturedAt).max() ?? now
            let isOld = now.timeIntervalSince(newest) > 30 * 60 || cached.contains { ($0.resetsAt ?? .distantFuture) <= now }
            let isCLI = cached.contains { $0.capturedAt == newest && $0.sourceKind == "antigravity_official_cli" }
            let stale = isOld || (isCLI && problem != nil)
            return ProviderFetchResult(
                provider: .antigravity,
                status: stale ? .stale : .normal,
                sourceLabel: "状态栏快照 / 缓存 + 本地日志",
                windows: cached,
                errorMessage: stale ? (problem ?? "额度快照已过期，请刷新") : nil,
                diagnosticsDetail: syncNote
            )
        }

        if sync.filesDiscovered > 0 {
            return ProviderFetchResult(
                provider: .antigravity,
                status: .normal,
                sourceLabel: "Antigravity 本地日志",
                windows: [],
                errorMessage: problem,
                diagnosticsDetail: syncNote
            )
        }

        return ProviderFetchResult(
            provider: .antigravity,
            status: .disconnected,
            sourceLabel: "Antigravity",
            errorMessage: "未读取到 Antigravity 实时配额（请确保已登录 Antigravity 或授权钥匙串）",
            diagnosticsDetail: syncNote
        )
    }

    private func fetchCloudCode(
        accessToken: String,
        http: any HTTPClientProtocol,
        now: Date,
        syncNote: String
    ) async -> ProviderFetchResult? {
        if codeAssistCheckedAt.map({ now.timeIntervalSince($0) >= 3600 }) ?? true {
            for base in Self.cloudBases {
                guard let url = URL(string: base + "/v1internal:loadCodeAssist"),
                      let resp = try? await http.send(PulseHTTPRequest(
                        method: "POST",
                        url: url,
                        headers: [
                            "Accept": "application/json",
                            "Authorization": "Bearer \(accessToken)",
                            "Content-Type": "application/json",
                            "User-Agent": Self.userAgent
                        ],
                        body: Self.codeAssistPayload,
                        timeoutSeconds: 10
                      )),
                      (200..<300).contains(resp.statusCode) else {
                    continue
                }
                cachedPlan = AntigravityQuotaMapper.planName(fromLoadCodeAssist: resp.body) ?? cachedPlan
                cachedProject = AntigravityQuotaMapper.project(fromLoadCodeAssist: resp.body) ?? cachedProject
                break
            }
            codeAssistCheckedAt = now
        }

        let payload: Data
        if let project = cachedProject,
           let encoded = try? JSONSerialization.data(withJSONObject: ["project": project]) {
            payload = encoded
        } else {
            payload = Data("{}".utf8)
        }

        var bodies: [Data] = []
        var saw401 = false
        var saw429Retry: Date?
        for (idx, base) in Self.summaryBases.enumerated() {
            guard let url = URL(string: base + "/v1internal:retrieveUserQuotaSummary") else { continue }
            let resp = try? await http.send(PulseHTTPRequest(
                method: "POST",
                url: url,
                headers: [
                    "Accept": "application/json",
                    "Authorization": "Bearer \(accessToken)",
                    "Content-Type": "application/json",
                    "User-Agent": Self.userAgent
                ],
                body: payload,
                timeoutSeconds: 10
            ))
            // Daily host outage guard: NEVER fall back to production's untouched false-100% windows!
            if idx == 0 {
                guard let resp else {
                    return ProviderFetchResult(
                        provider: .antigravity,
                        status: .stale,
                        sourceLabel: "Google Cloud Code",
                        errorMessage: "Antigravity 配额服务暂时不可达（保留上次结果防误报 100%）",
                        diagnosticsDetail: syncNote
                    )
                }
                if resp.statusCode == 429 {
                    return ProviderFetchResult(
                        provider: .antigravity,
                        status: .stale,
                        sourceLabel: "Google Cloud Code",
                        retryAfter: resp.retryAfterDate(now: now) ?? now.addingTimeInterval(300),
                        errorMessage: "Antigravity 请求频率受限（HTTP 429）",
                        diagnosticsDetail: syncNote
                    )
                }
                if resp.statusCode == 408 || resp.statusCode >= 500 {
                    return ProviderFetchResult(
                        provider: .antigravity,
                        status: .stale,
                        sourceLabel: "Google Cloud Code",
                        errorMessage: "Antigravity 配额服务返回 HTTP \(resp.statusCode)",
                        diagnosticsDetail: syncNote
                    )
                }
            }
            guard let resp else { continue }
            if resp.statusCode == 401 { saw401 = true; continue }
            if resp.statusCode == 429 { saw429Retry = resp.retryAfterDate(now: now); continue }
            if (200..<300).contains(resp.statusCode) {
                bodies.append(resp.body)
                if idx == 0 && AntigravityQuotaMapper.isCompleteCloudCodeSummary(resp.body) {
                    break
                }
            }
        }

        if !bodies.isEmpty {
            let windows = AntigravityQuotaMapper.fromCloudCodeSummaries(
                bodies,
                planName: cachedPlan,
                accountHash: "default",
                capturedAt: now
            )
            if !windows.isEmpty {
                return ProviderFetchResult(
                    provider: .antigravity,
                    status: .normal,
                    sourceLabel: "Google Cloud Code + 本地日志",
                    windows: windows,
                    diagnosticsDetail: syncNote
                )
            }
        }
        if saw401 {
            return ProviderFetchResult(
                provider: .antigravity,
                status: .permissionDenied,
                sourceLabel: "Google Cloud Code",
                errorMessage: "Antigravity 登录已过期，请在 Antigravity 中重新登录",
                diagnosticsDetail: syncNote
            )
        }
        if let retry = saw429Retry {
            return ProviderFetchResult(
                provider: .antigravity,
                status: .stale,
                sourceLabel: "Google Cloud Code",
                retryAfter: retry,
                errorMessage: "请求受限（HTTP 429）",
                diagnosticsDetail: syncNote
            )
        }
        return nil
    }

    private func refreshToken(
        _ refresh: String,
        clientId: String,
        clientSecret: String,
        http: any HTTPClientProtocol
    ) async -> String? {
        guard let url = URL(string: "https://oauth2.googleapis.com/token") else { return nil }
        var comps = URLComponents()
        comps.queryItems = [
            URLQueryItem(name: "client_id", value: clientId),
            URLQueryItem(name: "client_secret", value: clientSecret),
            URLQueryItem(name: "refresh_token", value: refresh),
            URLQueryItem(name: "grant_type", value: "refresh_token")
        ]
        guard let body = comps.percentEncodedQuery?.data(using: .utf8),
              let resp = try? await http.send(PulseHTTPRequest(
                method: "POST",
                url: url,
                headers: ["Content-Type": "application/x-www-form-urlencoded"],
                body: body,
                timeoutSeconds: 10
              )),
              (200..<300).contains(resp.statusCode),
              let root = (try? JSONSerialization.jsonObject(with: resp.body)) as? [String: Any],
              let token = root["access_token"] as? String, !token.isEmpty else {
            return nil
        }
        return token
    }

    // MARK: - Keychain Token Decoding (MIT reference: `ai-usage-menubar/AntigravityAuthStore.swift`)

    public struct DecodedToken: Sendable {
        public let accessToken: String?
        public let refreshToken: String?
        public let expiry: Date?
    }

    public static func decodeKeychainToken(_ raw: String) -> DecodedToken? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("go-keyring-base64:") {
            text.removeFirst("go-keyring-base64:".count)
            guard let data = Data(base64Encoded: text) else { return nil }
            text = String(decoding: data, as: UTF8.self)
        }
        if text.hasPrefix("Bearer ") {
            text.removeFirst("Bearer ".count)
            let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return t.isEmpty ? nil : DecodedToken(accessToken: t, refreshToken: nil, expiry: nil)
        }
        guard let data = text.data(using: .utf8),
              let value = try? JSONSerialization.jsonObject(with: data) else {
            return text.isEmpty ? nil : DecodedToken(accessToken: text, refreshToken: nil, expiry: nil)
        }
        if let str = value as? String {
            let t = str.trimmingCharacters(in: .whitespacesAndNewlines)
            return t.isEmpty ? nil : DecodedToken(accessToken: t, refreshToken: nil, expiry: nil)
        }
        guard let root = value as? [String: Any] else { return nil }
        return extractToken(from: root)
    }

    private static func extractToken(from obj: [String: Any]) -> DecodedToken? {
        let source = (obj["token"] as? [String: Any]) ?? obj
        let access = ["access_token", "accessToken", "id_token", "idToken"]
            .lazy.compactMap { (source[$0] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty }
        let refresh = ["refresh_token", "refreshToken"]
            .lazy.compactMap { (source[$0] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty }
        let expiry = ["expiry", "expires_at", "expiresAt"]
            .lazy.compactMap { source[$0] as? String }
            .compactMap { PulseDateHelpers.parseISO8601($0) }
            .first
        if access != nil || refresh != nil {
            return DecodedToken(accessToken: access, refreshToken: refresh, expiry: expiry)
        }
        for key in ["tokens", "oauth", "oauth2", "credentials", "auth"] {
            if let nested = obj[key] as? [String: Any], let res = extractToken(from: nested) {
                return res
            }
        }
        return nil
    }

    private static func usableAccessToken(from token: DecodedToken, now: Date) -> String? {
        guard let access = token.accessToken, !access.isEmpty else { return nil }
        if let expiry = token.expiry, expiry.timeIntervalSince(now) <= 60 {
            return nil
        }
        return access
    }
}
