import Foundation

// MARK: - Claude Code Adapter (Local JSONL + Read-Only OAuth Usage API)

public actor ClaudeProviderAdapter: ProviderAdapter {
    public nonisolated let providerID: ProviderID = .claude
    public let store: PulseSQLiteStore
    public let http: any HTTPClientProtocol
    public let commandRunner: any CommandRunnerProtocol
    public let autoAuthEnabled: @Sendable () -> Bool
    public nonisolated let disclosedEndpoints: [NetworkEndpointDisclosure] = NetworkDisclosures.all.filter { $0.provider == .claude }

    private var lastOAuthAttempt: Date?
    private var backoffUntil: Date?
    private static let minOAuthInterval: TimeInterval = 15 * 60

    public init(
        store: PulseSQLiteStore,
        http: any HTTPClientProtocol,
        commandRunner: any CommandRunnerProtocol,
        autoAuthEnabled: @escaping @Sendable () -> Bool = { true }
    ) {
        self.store = store
        self.http = http
        self.commandRunner = commandRunner
        self.autoAuthEnabled = autoAuthEnabled
    }

    public func fetchQuota(now: Date) async -> ProviderFetchResult {
        // 1. Incrementally scan local ~/.claude/projects/**/*.jsonl
        let env: [String: String] = [
            "XDG_CONFIG_HOME": commandRunner.environmentValue("XDG_CONFIG_HOME") ?? "",
            "CLAUDE_CONFIG_DIR": commandRunner.environmentValue("CLAUDE_CONFIG_DIR") ?? ""
        ]
        let files = await Task.detached(priority: .utility) {
            ClaudeJSONLParser.discoverJSONLFiles(in: ClaudeJSONLParser.defaultProjectRoots(env: env))
        }.value
        let parser = ClaudeJSONLParser()
        var parsed = 0
        var ingested = 0
        for url in files {
            guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path) else { continue }
            let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
            let mtimeNs = Int64(((attrs[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0) * 1_000_000_000)
            if let prev = try? await store.fetchCursor(for: url.path), prev.fileSize == size, prev.mtimeNs == mtimeNs {
                continue
            }
            if let data = try? Data(contentsOf: url, options: [.mappedIfSafe]) {
                let sid = url.deletingPathExtension().lastPathComponent
                let events = parser.parse(data: data, sessionId: sid)
                parsed += 1
                if !events.isEmpty {
                    try? await store.upsertUsageEvents(events)
                    ingested += events.count
                }
                let cursor = FileCursor(filePath: url.path, provider: .claude, dev: 0, ino: 0, byteOffset: size, fileSize: size, mtimeNs: mtimeNs, hasTUR: false)
                try? await store.upsertCursor(cursor)
            }
        }
        let note = "本地 Claude 日志 \(files.count) 个，更新 \(parsed) 个（新增 \(ingested) 条）。"

        // 2. Read-only OAuth usage API (strict 15m floor, never rotates refresh token)
        if autoAuthEnabled() {
            if let b = backoffUntil, now < b {
                let cached = (try? await store.fetchLatestQuotaSnapshots(for: .claude)) ?? []
                return ProviderFetchResult(provider: .claude, status: cached.isEmpty ? .stale : .normal, sourceLabel: "Claude OAuth 缓存", windows: cached, retryAfter: b, errorMessage: "受速率限制退避中", diagnosticsDetail: note)
            }
            let canCallOAuth = lastOAuthAttempt.map { now.timeIntervalSince($0) >= Self.minOAuthInterval } ?? true
            if canCallOAuth, let token = await readClaudeAccessToken() {
                lastOAuthAttempt = now
                if let url = URL(string: "https://api.anthropic.com/api/oauth/usage?cedar_ember=1") {
                    if let resp = try? await http.send(PulseHTTPRequest(
                        method: "GET",
                        url: url,
                        headers: [
                            "Authorization": "Bearer \(token)",
                            "anthropic-beta": "oauth-2025-04-20",
                            "User-Agent": "claude-cli/2.1.318 (external, cli)",
                            "Accept": "application/json"
                        ],
                        timeoutSeconds: 10
                    )) {
                        if (200..<300).contains(resp.statusCode) {
                            let windows = AdditionalQuotaMappers.fromClaudeOAuthUsage(resp.body, capturedAt: now)
                            if !windows.isEmpty {
                                return ProviderFetchResult(provider: .claude, status: .normal, sourceLabel: "Claude OAuth + 本地日志", windows: windows, diagnosticsDetail: note)
                            }
                        } else if resp.statusCode == 429 {
                            let retry = resp.retryAfterDate(now: now) ?? now.addingTimeInterval(300)
                            backoffUntil = retry
                            let cached = (try? await store.fetchLatestQuotaSnapshots(for: .claude)) ?? []
                            return ProviderFetchResult(provider: .claude, status: .stale, sourceLabel: "Claude OAuth", windows: cached, retryAfter: retry, errorMessage: "请求频率受限（HTTP 429）", diagnosticsDetail: note)
                        } else if resp.statusCode == 401 || resp.statusCode == 403 {
                            return ProviderFetchResult(provider: .claude, status: .permissionDenied, sourceLabel: "Claude OAuth", errorMessage: "Claude 登录已过期（HTTP \(resp.statusCode)）", diagnosticsDetail: note)
                        }
                    }
                }
            }
        }

        if let cached = try? await store.fetchLatestQuotaSnapshots(for: .claude), !cached.isEmpty {
            return ProviderFetchResult(provider: .claude, status: .normal, sourceLabel: "Claude OAuth 缓存 + 本地日志", windows: cached, diagnosticsDetail: note)
        }
        if !files.isEmpty {
            return ProviderFetchResult(provider: .claude, status: .normal, sourceLabel: "Claude Code 本地日志", diagnosticsDetail: note)
        }
        return ProviderFetchResult(provider: .claude, status: .disconnected, sourceLabel: "Claude Code", errorMessage: "未检测到 ~/.claude 本地日志或登录凭据", diagnosticsDetail: note)
    }

    private func readClaudeAccessToken() async -> String? {
        if let raw = await commandRunner.readExternalKeychainPassword(service: "Claude Code-credentials", account: NSUserName()),
           let token = Self.extractAccessToken(from: raw) {
            return token
        }
        let credsURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/.credentials.json")
        if let text = try? String(contentsOf: credsURL, encoding: .utf8),
           let token = Self.extractAccessToken(from: text) {
            return token
        }
        return nil
    }

    private static func extractAccessToken(from raw: String) -> String? {
        guard let data = raw.data(using: .utf8),
              let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        let oauth = (root["claudeAiOauth"] as? [String: Any]) ?? root
        guard let token = oauth["accessToken"] as? String, !token.isEmpty else { return nil }
        return token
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
        let parser = GeminiCLISessionParser()
        var parsed = 0
        var ingested = 0
        for url in files {
            guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path) else { continue }
            let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
            let mtimeNs = Int64(((attrs[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0) * 1_000_000_000)
            if let prev = try? await store.fetchCursor(for: url.path), prev.fileSize == size, prev.mtimeNs == mtimeNs {
                continue
            }
            let events = parser.parseFile(at: url)
            parsed += 1
            if !events.isEmpty {
                try? await store.upsertUsageEvents(events)
                ingested += events.count
            }
            try? await store.upsertCursor(FileCursor(filePath: url.path, provider: .gemini, dev: 0, ino: 0, byteOffset: size, fileSize: size, mtimeNs: mtimeNs, hasTUR: false))
        }
        return ProviderFetchResult(
            provider: .gemini,
            status: .normal,
            sourceLabel: "Gemini CLI 本地日志",
            diagnosticsDetail: "已扫描 \(files.count) 个会话文件，更新 \(parsed) 个（新增 \(ingested) 条）。"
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
        if !events.isEmpty {
            try? await store.upsertUsageEvents(events)
        }
        try? await store.upsertCursor(FileCursor(filePath: dbURL.path, provider: .opencode, dev: 0, ino: 0, byteOffset: fingerprintSize, fileSize: fingerprintSize, mtimeNs: mtimeNs, hasTUR: false))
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
        if !files.isEmpty {
            let parser = CommandCodeJSONLParser()
            for url in files {
                guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path) else { continue }
                let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
                let mtimeNs = Int64(((attrs[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0) * 1_000_000_000)
                if let prev = try? await store.fetchCursor(for: url.path), prev.fileSize == size, prev.mtimeNs == mtimeNs { continue }
                let events = parser.parseFile(at: url)
                if !events.isEmpty { try? await store.upsertUsageEvents(events) }
                try? await store.upsertCursor(FileCursor(filePath: url.path, provider: .commandCode, dev: 0, ino: 0, byteOffset: size, fileSize: size, mtimeNs: mtimeNs, hasTUR: false))
            }
        }

        let apiKey = commandRunner.environmentValue("COMMAND_CODE_API_KEY")
            ?? credentials.readSecret(account: "commandCode.apiKey")
            ?? readLocalAuthKey()
        guard let apiKey, !apiKey.isEmpty else {
            return ProviderFetchResult(provider: .commandCode, status: files.isEmpty ? .disconnected : .normal, sourceLabel: "Command Code", errorMessage: files.isEmpty ? "未配置 Command Code API Key" : nil)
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
