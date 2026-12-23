import Foundation

// MARK: - Claude Code Adapter (Local JSONL + Read-Only OAuth Usage API)

public actor ClaudeProviderAdapter: ProviderAdapter {
    public nonisolated let providerID: ProviderID = .claude
    public let store: PulseSQLiteStore
    public let http: any HTTPClientProtocol
    public let commandRunner: any CommandRunnerProtocol
    public let autoAuthEnabled: @Sendable () -> Bool
    public let sourceOptions: @Sendable () -> ClaudeSourceOptions
    private let home: URL
    public nonisolated let disclosedEndpoints: [NetworkEndpointDisclosure] = NetworkDisclosures.all.filter { $0.provider == .claude }

    private var lastOAuthAttempt: Date?
    private var backoffUntil: Date?
    private var failures = 0
    /// A login the server turned down. Asking again is pointless until Claude Code has replaced it.
    private var rejected: (token: String, status: Int)?
    private static let minOAuthInterval: TimeInterval = 60

    public init(
        store: PulseSQLiteStore,
        http: any HTTPClientProtocol,
        commandRunner: any CommandRunnerProtocol,
        autoAuthEnabled: @escaping @Sendable () -> Bool = { false },
        sourceOptions: @escaping @Sendable () -> ClaudeSourceOptions = { ClaudeSourceOptions() },
        home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) {
        self.home = home
        self.store = store
        self.http = http
        self.commandRunner = commandRunner
        self.autoAuthEnabled = autoAuthEnabled
        self.sourceOptions = sourceOptions
    }

    public func fetchQuota(now: Date) async -> ProviderFetchResult {
        // 1. Discover local sources (CLI roots, user-chosen roots, opt-in Desktop metadata)
        //    and incrementally ingest transcripts. Local data only feeds usage statistics.
        let env: [String: String] = [
            "XDG_CONFIG_HOME": commandRunner.environmentValue("XDG_CONFIG_HOME") ?? "",
            "CLAUDE_CONFIG_DIR": commandRunner.environmentValue("CLAUDE_CONFIG_DIR") ?? ""
        ]
        let options = sourceOptions()
        let home = self.home
        let probe = await Task.detached(priority: .utility) {
            ClaudeSourceDiscovery.probe(env: env, options: options, home: home)
        }.value
        // The same message copied into a resumed session, or seen through two roots, has one id and counts once.
        let sync = await UsageLogSync.read(probe.jsonlFiles, provider: .claude, store: store) { url in
            ClaudeJSONLParser().parse(data: try Data(contentsOf: url, options: [.mappedIfSafe]),
                                      sessionId: url.deletingPathExtension().lastPathComponent)
        }
        let issue = UsageLogSummary.issue(tool: "Claude", errors: sync.errors)
        let localNote = "\(probe.summary)，本次更新 \(sync.parsed) 个（解析 \(sync.events) 条）。\(issue ?? "")本地统计仅用于用量与估算费用，不代表订阅额度。"
        return await readQuota(now: now, options: options, probe: probe, localNote: localNote).noting(usageIssue: issue).pacingItself()
    }

    /// Every source is read each time and the newest reading per window wins. Age only decides the label.
    private func readQuota(now: Date, options: ClaudeSourceOptions, probe: ClaudeSourceProbe, localNote: String) async -> ProviderFetchResult {
        var readings = ClaudeStatusLine.windows(home: home, now: now)
        if options.readUsageCache, let profile = try? Data(contentsOf: home.appendingPathComponent(".claude.json")) {
            readings += ClaudeUsageCache.windows(data: profile, now: now)
            readings += ClaudeDesktopUsage.windows(home: home, profile: profile, now: now)
        }
        // Read-only usage API, only after opt-in. Never rotates the refresh token.
        let quota = await fetchOnlineQuota(now: now)
        readings += quota.windows
        readings += (try? await store.fetchLatestQuotaSnapshots(for: .claude)) ?? []

        let note = localNote + " 在线额度：" + quota.outcome.message + "。"
        let windows = ClaudeQuotaMerge.newest(readings, now: now)
        let main = windows.filter { $0.poolId == "claude" }
        if let latest = (main.isEmpty ? windows : main).max(by: { $0.capturedAt < $1.capturedAt }) {
            let oldest = main.map(\.capturedAt).min() ?? latest.capturedAt
            let fresh = now.timeIntervalSince(oldest) <= ClaudeStatusResolver.cacheFreshness
            var retry: Date?
            if case .rateLimited(let until) = quota.outcome { retry = until }
            return ProviderFetchResult(
                provider: .claude,
                status: fresh ? .normal : .stale,
                sourceLabel: Self.sourceLabel(latest, fresh: fresh, hasLogs: probe.state == .ready),
                windows: windows,
                retryAfter: retry,
                errorMessage: fresh ? nil : await staleMessage(latest, outcome: quota.outcome),
                diagnosticsDetail: note
            )
        }
        if case .unauthorized = quota.outcome {
            return ProviderFetchResult(provider: .claude, status: .permissionDenied, sourceLabel: "Claude OAuth", errorMessage: quota.outcome.message, diagnosticsDetail: note)
        }
        if probe.state == .ready {
            return ProviderFetchResult(provider: .claude, status: .normal, sourceLabel: "Claude Code 本地日志（仅用量统计）", errorMessage: quota.outcome.message, diagnosticsDetail: note)
        }
        let resolved = ClaudeStatusResolver.unavailable(probe: probe, quota: quota.outcome, options: options)
        return ProviderFetchResult(provider: .claude, status: resolved.status, sourceLabel: "Claude Code", errorMessage: resolved.message, diagnosticsDetail: note)
    }

    private func fetchOnlineQuota(now: Date) async -> (outcome: ClaudeQuotaOutcome, windows: [QuotaWindowSnapshot]) {
        guard autoAuthEnabled() else { return (.disabled, []) }
        if let b = backoffUntil, now < b { return (.rateLimited(until: b), []) }
        if let last = lastOAuthAttempt, now.timeIntervalSince(last) < Self.minOAuthInterval {
            return (.throttled(until: last.addingTimeInterval(Self.minOAuthInterval)), [])
        }
        // Existing behaviour, unchanged: only the official Claude Code CLI login is used.
        // Claude Desktop's own login is deliberately not read.
        guard let login = await readClaudeLogin() else { return (.noCredential, []) }
        if let expiry = login.expiry, expiry <= now { return (.expired(at: expiry), []) }
        let token = login.token
        if let rejected, rejected.token == token { return (.unauthorized(status: rejected.status), []) }
        rejected = nil
        lastOAuthAttempt = now
        guard let url = URL(string: "https://api.anthropic.com/api/oauth/usage?cedar_ember=1") else { return (.networkError, []) }
        let resp: PulseHTTPResponse
        do {
            resp = try await http.send(PulseHTTPRequest(
                method: "GET",
                url: url,
                headers: [
                    "Authorization": "Bearer \(token)",
                    "anthropic-beta": "oauth-2025-04-20",
                    "User-Agent": "claude-cli/2.1.318 (external, cli)",
                    "Accept": "application/json"
                ],
                timeoutSeconds: 10
            ))
        } catch {
            backOff(now)
            return (.networkError, [])
        }
        switch resp.statusCode {
        case 200..<300:
            failures = 0
            let windows = AdditionalQuotaMappers.fromClaudeOAuthUsage(resp.body, capturedAt: now)
            return windows.isEmpty ? (.unrecognizedPayload, []) : (.success, windows)
        case 429:
            let retry = resp.retryAfterDate(now: now) ?? now.addingTimeInterval(300)
            backoffUntil = retry
            return (.rateLimited(until: retry), [])
        case 401, 403:
            rejected = (token, resp.statusCode)
            return (.unauthorized(status: resp.statusCode), [])
        default:
            backOff(now)
            return (.httpError(status: resp.statusCode), [])
        }
    }

    /// Spreads out requests while the server or the network keeps failing: 1, 2, 5, then 15 minutes.
    private func backOff(_ now: Date) {
        let delays: [TimeInterval] = [60, 120, 300, 900]
        lastOAuthAttempt = now.addingTimeInterval(delays[min(failures, delays.count - 1)] - Self.minOAuthInterval)
        failures += 1
    }

    private static func sourceLabel(_ window: QuotaWindowSnapshot, fresh: Bool, hasLogs: Bool) -> String {
        let time = " · " + PulseDateHelpers.formatLocalClock(window.capturedAt)
        return switch window.sourceKind {
        case "claude_statusline": "Claude StatusLine" + time
        case "claude_usage_cache": "Claude Code 额度缓存" + time
        case "claude_desktop_history": "Claude Desktop 本地额度" + time
        default: (fresh ? "Claude 官方额度" : "Claude 官方额度缓存") + (hasLogs ? " + 本地日志" : "")
        }
    }

    private func staleMessage(_ window: QuotaWindowSnapshot, outcome: ClaudeQuotaOutcome) async -> String {
        let since = (try? await store.fetchProviderRecentTotals(since: window.capturedAt))?[.claude]?.tokens ?? 0
        let activity = since > 0 ? "此后本机又用了 \(PulseDateHelpers.formatCompactTokens(since)) Token。" : ""
        return "\(PulseDateHelpers.formatLocalClock(window.capturedAt)) 的记录，非实时。\(activity)\(outcome.message)"
    }

    private func readClaudeLogin() async -> (token: String, expiry: Date?)? {
        if let raw = await commandRunner.readExternalKeychainPassword(service: "Claude Code-credentials", account: NSUserName()),
           let login = Self.extractLogin(from: raw) {
            return login
        }
        let credsURL = home.appendingPathComponent(".claude/.credentials.json")
        if let text = try? String(contentsOf: credsURL, encoding: .utf8),
           let login = Self.extractLogin(from: text) {
            return login
        }
        return nil
    }

    private static func extractLogin(from raw: String) -> (token: String, expiry: Date?)? {
        guard let data = raw.data(using: .utf8),
              let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        let oauth = (root["claudeAiOauth"] as? [String: Any]) ?? root
        guard let token = oauth["accessToken"] as? String, !token.isEmpty else { return nil }
        let expiry = (oauth["expiresAt"] as? Double).flatMap { $0 > 0 ? Date(timeIntervalSince1970: $0 / 1000) : nil }
        return (token, expiry)
    }
}

// MARK: - Gemini CLI Local Scanner Adapter

public struct GeminiCLIProviderAdapter: ProviderAdapter {
    public let providerID: ProviderID = .gemini
    public let store: PulseSQLiteStore
    public let disclosedEndpoints: [NetworkEndpointDisclosure] = NetworkDisclosures.all.filter { $0.provider == .gemini }

    public init(store: PulseSQLiteStore) {
        self.store = store
    }

    public func fetchQuota(now: Date) async -> ProviderFetchResult {
        let files = GeminiCLISessionParser.discoverSessionFiles()
        guard !files.isEmpty else {
            return ProviderFetchResult(provider: .gemini, status: .disconnected, sourceLabel: "Gemini CLI 本地日志", errorMessage: "未检测到 ~/.gemini/tmp 会话日志")
        }
        let sync = await UsageLogSync.read(files, provider: .gemini, store: store) { try GeminiCLISessionParser().parseFile(at: $0) }
        return ProviderFetchResult(
            provider: .gemini,
            status: .normal,
            sourceLabel: "Gemini CLI 本地日志",
            diagnosticsDetail: "已扫描 \(files.count) 个会话文件，更新 \(sync.parsed) 个（新增 \(sync.events) 条）。",
            usageIssue: UsageLogSummary.issue(tool: "Gemini CLI", errors: sync.errors)
        )
    }
}

// MARK: - OpenCode SQLite Adapter

public struct OpenCodeProviderAdapter: ProviderAdapter {
    public let providerID: ProviderID = .opencode
    public let store: PulseSQLiteStore
    public let disclosedEndpoints: [NetworkEndpointDisclosure] = NetworkDisclosures.all.filter { $0.provider == .opencode }

    public init(store: PulseSQLiteStore) {
        self.store = store
    }

    public func fetchQuota(now: Date) async -> ProviderFetchResult {
        let dbURL = OpenCodeSQLiteScanner.defaultDBURL()
        guard FileManager.default.fileExists(atPath: dbURL.path) else {
            return ProviderFetchResult(provider: .opencode, status: .disconnected, sourceLabel: "OpenCode 本地数据库", errorMessage: "未检测到 ~/.local/share/opencode/opencode.db")
        }
        let attrs = try? FileManager.default.attributesOfItem(atPath: dbURL.path)
        let size = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
        let walAttrs = try? FileManager.default.attributesOfItem(atPath: dbURL.path + "-wal")
        let walSize = (walAttrs?[.size] as? NSNumber)?.int64Value ?? 0
        let fingerprintSize = size + walSize
        let mtimeNs = Int64(((attrs?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0) * 1_000_000_000)

        if let prev = try? await store.fetchCursor(for: dbURL.path), prev.fileSize == fingerprintSize, prev.mtimeNs == mtimeNs {
            return ProviderFetchResult(provider: .opencode, status: .normal, sourceLabel: "OpenCode 本地数据库")
        }
        let events = OpenCodeSQLiteScanner().readEvents(dbURL: dbURL)
        do {
            try await store.ingest(events: events, quotas: [], cursor: FileCursor(
                filePath: dbURL.path, provider: .opencode, dev: 0, ino: 0, byteOffset: fingerprintSize,
                fileSize: fingerprintSize, mtimeNs: mtimeNs, hasTUR: false), restated: false)
        } catch {
            return ProviderFetchResult(provider: .opencode, status: .stale, sourceLabel: "OpenCode 本地数据库",
                                       errorMessage: "用量未能保存", usageIssue: UsageLogSummary.issue(tool: "OpenCode", errors: [error.localizedDescription]))
        }
        return ProviderFetchResult(provider: .opencode, status: .normal, sourceLabel: "OpenCode 本地数据库", diagnosticsDetail: "同步 \(events.count) 条消息事件。")
    }
}

// MARK: - Command Code Adapter (whoami?limits=1 -> billing/credits + local JSONL)

public struct CommandCodeProviderAdapter: ProviderAdapter {
    public let providerID: ProviderID = .commandCode
    public let store: PulseSQLiteStore
    public let http: any HTTPClientProtocol
    public let credentials: any CredentialStoreProtocol
    public let commandRunner: any CommandRunnerProtocol
    public let disclosedEndpoints: [NetworkEndpointDisclosure] = NetworkDisclosures.all.filter { $0.provider == .commandCode }

    public init(store: PulseSQLiteStore, http: any HTTPClientProtocol, credentials: any CredentialStoreProtocol, commandRunner: any CommandRunnerProtocol) {
        self.store = store
        self.http = http
        self.credentials = credentials
        self.commandRunner = commandRunner
    }

    public func fetchQuota(now: Date) async -> ProviderFetchResult {
        // Sync local Command Code JSONL if present
        let files = CommandCodeJSONLParser.discoverFiles()
        let sync = await UsageLogSync.read(files, provider: .commandCode, store: store) { try CommandCodeJSONLParser().parseFile(at: $0) }
        return await readCredits(now: now, hasLogs: !files.isEmpty)
            .noting(usageIssue: UsageLogSummary.issue(tool: "Command Code", errors: sync.errors))
    }

    private func readCredits(now: Date, hasLogs: Bool) async -> ProviderFetchResult {

        let apiKey = commandRunner.environmentValue("COMMAND_CODE_API_KEY")
            ?? credentials.readSecret(account: "commandCode.apiKey")
            ?? readLocalAuthKey()
        guard let apiKey, !apiKey.isEmpty else {
            return ProviderFetchResult(provider: .commandCode, status: hasLogs ? .normal : .disconnected, sourceLabel: "Command Code", errorMessage: hasLogs ? nil : "未配置 Command Code API Key")
        }
        let headers = ["Authorization": "Bearer \(apiKey)", "Accept": "application/json", "User-Agent": "Pulse/2.0"]
        var orgQuery = ""
        if let whoamiURL = URL(string: "https://api.commandcode.ai/alpha/whoami?limits=1"),
           let wResp = try? await http.send(PulseHTTPRequest(method: "GET", url: whoamiURL, headers: headers, timeoutSeconds: 8)),
           (200..<300).contains(wResp.statusCode),
           let root = (try? JSONSerialization.jsonObject(with: wResp.body)) as? [String: Any],
           let org = root["org"] as? [String: Any],
           let orgId = org["id"] as? String, !orgId.isEmpty {
            orgQuery = "?orgId=\(orgId.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? orgId)"
        }
        guard let creditsURL = URL(string: "https://api.commandcode.ai/alpha/billing/credits\(orgQuery)") else {
            return ProviderFetchResult(provider: .commandCode, status: .stale, sourceLabel: "Command Code API", errorMessage: "无效的 API 地址")
        }
        do {
            let resp = try await http.send(PulseHTTPRequest(method: "GET", url: creditsURL, headers: headers))
            if (200..<300).contains(resp.statusCode) {
                let windows = AdditionalQuotaMappers.fromCommandCodeCredits(resp.body, accountHash: PulseCrypto.anonymousHash(apiKey), capturedAt: now)
                return ProviderFetchResult(provider: .commandCode, status: windows.isEmpty ? .stale : .normal, sourceLabel: "Command Code API", windows: windows, errorMessage: windows.isEmpty ? "响应格式无法解析" : nil)
            }
            if resp.statusCode == 401 || resp.statusCode == 403 {
                return ProviderFetchResult(provider: .commandCode, status: .permissionDenied, sourceLabel: "Command Code API", errorMessage: "授权无效（HTTP \(resp.statusCode)）")
            }
            return ProviderFetchResult(provider: .commandCode, status: .stale, sourceLabel: "Command Code API", errorMessage: "HTTP \(resp.statusCode)")
        } catch {
            return ProviderFetchResult(provider: .commandCode, status: .stale, sourceLabel: "Command Code API", errorMessage: error.localizedDescription)
        }
    }

    private func readLocalAuthKey() -> String? {
        let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".commandcode/auth.json")
        guard let data = try? Data(contentsOf: url),
              let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let key = root["apiKey"] as? String, !key.isEmpty else { return nil }
        return key
    }
}

// MARK: - Token Harbor Adapter (auto-auth + fixed schema)

public struct TokenHarborProviderAdapter: ProviderAdapter {
    public let providerID: ProviderID = .tokenHarbor
    public let http: any HTTPClientProtocol
    public let credentials: any CredentialStoreProtocol
    public let commandRunner: any CommandRunnerProtocol
    public let disclosedEndpoints: [NetworkEndpointDisclosure] = NetworkDisclosures.all.filter { $0.provider == .tokenHarbor }

    public init(http: any HTTPClientProtocol, credentials: any CredentialStoreProtocol, commandRunner: any CommandRunnerProtocol) {
        self.http = http
        self.credentials = credentials
        self.commandRunner = commandRunner
    }

    public func fetchQuota(now: Date) async -> ProviderFetchResult {
        let apiKey = commandRunner.environmentValue("TOKENHARBOR_API_KEY")
            ?? credentials.readSecret(account: "tokenHarbor.apiKey")
            ?? readLocalKey()
        guard let apiKey, !apiKey.isEmpty, let url = URL(string: "https://tokenharbor.ai/api/cli/free-tier") else {
            return ProviderFetchResult(provider: .tokenHarbor, status: .disconnected, sourceLabel: "Token Harbor API", errorMessage: "未配置 Token Harbor API Key")
        }
        do {
            let resp = try await http.send(PulseHTTPRequest(method: "GET", url: url, headers: ["Authorization": "Bearer \(apiKey)", "Accept": "application/json", "User-Agent": "Pulse/2.0"]))
            if (200..<300).contains(resp.statusCode) {
                let windows = AdditionalQuotaMappers.fromTokenHarborFreeTier(resp.body, accountHash: PulseCrypto.anonymousHash(apiKey), capturedAt: now)
                return ProviderFetchResult(provider: .tokenHarbor, status: windows.isEmpty ? .stale : .normal, sourceLabel: "Token Harbor API", windows: windows)
            }
            if resp.statusCode == 401 || resp.statusCode == 403 {
                return ProviderFetchResult(provider: .tokenHarbor, status: .permissionDenied, sourceLabel: "Token Harbor API", errorMessage: "授权无效（HTTP \(resp.statusCode)）")
            }
            return ProviderFetchResult(provider: .tokenHarbor, status: .stale, sourceLabel: "Token Harbor API", errorMessage: "HTTP \(resp.statusCode)")
        } catch {
            return ProviderFetchResult(provider: .tokenHarbor, status: .stale, sourceLabel: "Token Harbor API", errorMessage: error.localizedDescription)
        }
    }

    private func readLocalKey() -> String? {
        let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".tokenharbor/config.json")
        guard let data = try? Data(contentsOf: url),
              let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let key = root["key"] as? String, !key.isEmpty else { return nil }
        return key
    }
}

// MARK: - Muse Adapter (`muse usage --json`)

public struct MuseProviderAdapter: ProviderAdapter {
    public let providerID: ProviderID = .muse
    public let commandRunner: any CommandRunnerProtocol
    public let disclosedEndpoints: [NetworkEndpointDisclosure] = NetworkDisclosures.all.filter { $0.provider == .muse }

    public init(commandRunner: any CommandRunnerProtocol) {
        self.commandRunner = commandRunner
    }

    public func fetchQuota(now: Date) async -> ProviderFetchResult {
        guard let binary = commandRunner.findExecutable(named: "muse", extraDirectories: []) else {
            return ProviderFetchResult(provider: .muse, status: .disconnected, sourceLabel: "muse CLI", errorMessage: "本机未安装 muse CLI")
        }
        do {
            let result = try await commandRunner.run(executable: binary, arguments: ["usage", "--json"], timeoutSeconds: 10)
            if result.exitCode == 0 {
                let windows = AdditionalQuotaMappers.fromMuseUsageJSON(result.stdout, capturedAt: now)
                if !windows.isEmpty {
                    return ProviderFetchResult(provider: .muse, status: .normal, sourceLabel: "官方 muse CLI", windows: windows)
                }
            }
            return ProviderFetchResult(provider: .muse, status: .stale, sourceLabel: "官方 muse CLI", errorMessage: "muse usage 未返回有效额度窗口")
        } catch {
            return ProviderFetchResult(provider: .muse, status: .stale, sourceLabel: "官方 muse CLI", errorMessage: error.localizedDescription)
        }
    }
}

// MARK: - Custom Credits Gateway Adapter

public struct CustomCreditsGatewayConfig: Sendable {
    public let baseURL: String
    public let displayName: String
    public let dailyLimit: Double?
    public let weeklyLimit: Double?
    public let monthlyLimit: Double?
    public let deriveLimits: Bool
    public let weekStart: Int
    public let monthStart: Int
    public let timeZone: TimeZone

    public init(baseURL: String, displayName: String = "自定义积分网关", dailyLimit: Double? = nil, weeklyLimit: Double? = nil, monthlyLimit: Double? = nil,
                deriveLimits: Bool = false, weekStart: Int = 2, monthStart: Int = 1,
                timeZone: TimeZone = TimeZone(secondsFromGMT: 28800)!) {
        self.baseURL = baseURL
        self.displayName = displayName
        self.dailyLimit = dailyLimit
        self.weeklyLimit = weeklyLimit
        self.monthlyLimit = monthlyLimit
        self.deriveLimits = deriveLimits
        self.weekStart = (1...7).contains(weekStart) ? weekStart : 2
        self.monthStart = (1...28).contains(monthStart) ? monthStart : 1
        self.timeZone = timeZone
    }
}

public struct CustomCreditsProviderAdapter: ProviderAdapter {
    public let providerID: ProviderID = .customCredits
    public let http: any HTTPClientProtocol
    public let credentials: any CredentialStoreProtocol
    public let configProvider: @Sendable () -> CustomCreditsGatewayConfig
    public let disclosedEndpoints: [NetworkEndpointDisclosure] = NetworkDisclosures.all.filter { $0.provider == .customCredits }

    public init(
        http: any HTTPClientProtocol,
        credentials: any CredentialStoreProtocol,
        configProvider: @escaping @Sendable () -> CustomCreditsGatewayConfig
    ) {
        self.http = http
        self.credentials = credentials
        self.configProvider = configProvider
    }

    public func fetchQuota(now: Date) async -> ProviderFetchResult {
        let cfg = configProvider()
        let base = cfg.baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        guard !base.isEmpty,
              let apiKey = credentials.readSecret(account: "customCredits.apiKey"),
              !apiKey.isEmpty,
              let url = URL(string: "\(base)/v1/usage/by-model?window=today") else {
            return ProviderFetchResult(provider: .customCredits, status: .disconnected, sourceLabel: cfg.displayName, errorMessage: "请在 设置 → 数据源 配置网关地址与 API Key")
        }
        let headers = ["Authorization": "Bearer \(apiKey)", "Accept": "application/json"]
        let label = cfg.displayName + " · " + cfg.timeZone.identifier
        guard [cfg.dailyLimit, cfg.weeklyLimit, cfg.monthlyLimit].compactMap({ $0 }).allSatisfy({ $0.isFinite && $0 >= 0 }) else {
            return ProviderFetchResult(provider: .customCredits, status: .disconnected, sourceLabel: label, errorMessage: "预算须为非负数字或留空")
        }
        do {
            let resp = try await http.send(PulseHTTPRequest(url: url, headers: headers))
            guard (200..<300).contains(resp.statusCode) else {
                return ProviderFetchResult(provider: .customCredits, status: .stale, sourceLabel: label, errorMessage: "网关连接失败 · HTTP \(resp.statusCode)")
            }
            guard let root = try? JSONSerialization.jsonObject(with: resp.body) as? [String: Any],
                  root["mock"] as? Bool != true,
                  root["window"] == nil || root["window"] as? String == "today" else {
                return ProviderFetchResult(provider: .customCredits, status: .stale, sourceLabel: label, errorMessage: "无法确认网关返回的今日用量")
            }
            let today = GatewayBudget.today(root)
            var history: [String: Double] = [:]
            if cfg.weeklyLimit != nil || cfg.monthlyLimit != nil || (cfg.deriveLimits && cfg.dailyLimit != nil),
               let historyURL = URL(string: "\(base)/v1/usage/daily-credit?days=31"),
               let response = try? await http.send(PulseHTTPRequest(url: historyURL, headers: headers)),
               (200..<300).contains(response.statusCode) {
                history = GatewayBudget.history(response.body)
            }
            let windows = GatewayBudget.windows(config: cfg, now: now, account: PulseCrypto.anonymousHash(base + "|" + apiKey),
                today: today, reportedLimit: GatewayBudget.amount(root["limit"]), history: history)
            return ProviderFetchResult(provider: .customCredits, status: .normal, sourceLabel: label, windows: windows)
        } catch {
            return ProviderFetchResult(provider: .customCredits, status: .stale, sourceLabel: label, errorMessage: "网关连接失败 · " + error.localizedDescription)
        }
    }
}
