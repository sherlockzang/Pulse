import Foundation

// MARK: - Abstract Platform-Independent I/O Protocols

public struct PulseHTTPRequest: Sendable {
    public let method: String
    public let url: URL
    public let headers: [String: String]
    public let timeoutSeconds: TimeInterval

    public init(method: String = "GET", url: URL, headers: [String: String] = [:], timeoutSeconds: TimeInterval = 15) {
        self.method = method
        self.url = url
        self.headers = headers
        self.timeoutSeconds = timeoutSeconds
    }
}

public struct PulseHTTPResponse: Sendable {
    public let statusCode: Int
    public let headers: [String: String]
    public let body: Data

    public init(statusCode: Int, headers: [String: String] = [:], body: Data = Data()) {
        self.statusCode = statusCode
        self.headers = headers
        self.body = body
    }

    public func retryAfterDate(now: Date) -> Date? {
        guard let raw = headers.first(where: { $0.key.lowercased() == "retry-after" })?.value else {
            return nil
        }
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        if let seconds = Double(trimmed), seconds > 0 {
            return now.addingTimeInterval(min(seconds, 3600))
        }
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.timeZone = TimeZone(secondsFromGMT: 0)
        df.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return df.date(from: trimmed)
    }
}

public protocol HTTPClientProtocol: Sendable {
    func send(_ request: PulseHTTPRequest) async throws -> PulseHTTPResponse
}

public struct CommandResult: Sendable {
    public let exitCode: Int32
    public let stdout: Data
    public let stderr: Data

    public init(exitCode: Int32, stdout: Data, stderr: Data = Data()) {
        self.exitCode = exitCode
        self.stdout = stdout
        self.stderr = stderr
    }
}

public protocol CommandRunnerProtocol: Sendable {
    func findExecutable(named name: String, extraDirectories: [String]) -> String?
    func run(executable: String, arguments: [String], timeoutSeconds: TimeInterval) async throws -> CommandResult
}

public protocol CredentialStoreProtocol: Sendable {
    func readSecret(account: String) -> String?
    func writeSecret(_ value: String, account: String) -> Bool
    func deleteSecret(account: String) -> Bool
}

public struct ProviderFetchResult: Sendable {
    public let provider: ProviderID
    public let status: ProviderHealthStatus
    public let sourceLabel: String
    public let windows: [QuotaWindowSnapshot]
    public let retryAfter: Date?
    public let errorMessage: String?
    public let diagnosticsDetail: String?

    public init(
        provider: ProviderID,
        status: ProviderHealthStatus,
        sourceLabel: String,
        windows: [QuotaWindowSnapshot] = [],
        retryAfter: Date? = nil,
        errorMessage: String? = nil,
        diagnosticsDetail: String? = nil
    ) {
        self.provider = provider
        self.status = status
        self.sourceLabel = sourceLabel
        self.windows = windows
        self.retryAfter = retryAfter
        self.errorMessage = errorMessage
        self.diagnosticsDetail = diagnosticsDetail
    }
}

public protocol ProviderAdapter: Sendable {
    var providerID: ProviderID { get }
    var disclosedEndpoints: [NetworkEndpointDisclosure] { get }
    func fetchQuota(now: Date) async -> ProviderFetchResult
}

// MARK: - Complete Network Transparency Registry

public enum NetworkDisclosures {
    public static let all: [NetworkEndpointDisclosure] = [
        NetworkEndpointDisclosure(
            provider: .codex,
            endpoint: "本地 ~/.codex/sessions/**/*.jsonl(.zst)",
            purpose: "增量读取 token_usage_record 用量与 rate_limits 额度快照",
            nature: "仅本地（默认）",
            requiresOptIn: false
        ),
        NetworkEndpointDisclosure(
            provider: .codex,
            endpoint: "GET https://chatgpt.com/backend-api/wham/usage",
            purpose: "实时刷新 5h/7d、Spark 池及可用积分",
            nature: "内部端点（可选授权）",
            requiresOptIn: true
        ),
        NetworkEndpointDisclosure(
            provider: .codex,
            endpoint: "GET https://chatgpt.com/backend-api/wham/rate-limit-reset-credits",
            purpose: "只读获取额外重置次数与过期时间（绝不触发兑换）",
            nature: "内部端点（可选授权）",
            requiresOptIn: true
        ),
        NetworkEndpointDisclosure(
            provider: .antigravity,
            endpoint: "本机官方 agy usage --json / 状态栏快照",
            purpose: "读取独立模型组配额（Gemini / Claude 池 / Argon）",
            nature: "官方 CLI（仅本机）",
            requiresOptIn: false
        ),
        NetworkEndpointDisclosure(
            provider: .commandCode,
            endpoint: "GET https://api.commandcode.ai/alpha/billing/credits",
            purpose: "查询 Command Code 5h/7d 滚动额度或积分余额",
            nature: "CLI Alpha 接口",
            requiresOptIn: true
        ),
        NetworkEndpointDisclosure(
            provider: .tokenHarbor,
            endpoint: "GET https://tokenharbor.ai/api/cli/free-tier",
            purpose: "查询 Token Harbor 免费额度余量",
            nature: "官方 CLI 文档接口",
            requiresOptIn: true
        ),
        NetworkEndpointDisclosure(
            provider: .deepseek,
            endpoint: "GET https://api.deepseek.com/user/balance",
            purpose: "查询 DeepSeek 按量 API 余额",
            nature: "官方公开 API",
            requiresOptIn: true
        ),
        NetworkEndpointDisclosure(
            provider: .customCredits,
            endpoint: "GET <用户配置网关>/v1/usage/by-model",
            purpose: "读取用户自定义网关积分用量",
            nature: "用户自定义网关",
            requiresOptIn: true
        ),
        NetworkEndpointDisclosure(
            provider: .muse,
            endpoint: "本机官方 muse usage --json",
            purpose: "读取 Muse 用量与额度",
            nature: "官方 CLI（仅本机）",
            requiresOptIn: false
        ),
        NetworkEndpointDisclosure(
            provider: .claude,
            endpoint: "本地 ~/.claude/projects/**/*.jsonl + 状态栏 hook",
            purpose: "按消息 ID 去重统计本地用量与状态栏额度",
            nature: "仅本地",
            requiresOptIn: false
        )
    ]
}

// MARK: - Concrete Adapters

public struct AntigravityProviderAdapter: ProviderAdapter {
    public let providerID: ProviderID = .antigravity
    public let commandRunner: any CommandRunnerProtocol
    public let store: PulseSQLiteStore
    public let disclosedEndpoints: [NetworkEndpointDisclosure] = NetworkDisclosures.all.filter { $0.provider == .antigravity }

    public init(commandRunner: any CommandRunnerProtocol, store: PulseSQLiteStore) {
        self.commandRunner = commandRunner
        self.store = store
    }

    public func fetchQuota(now: Date) async -> ProviderFetchResult {
        let extraDirs = [
            FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin").path,
            "/opt/homebrew/bin",
            "/usr/local/bin"
        ]
        if let binary = commandRunner.findExecutable(named: "agy", extraDirectories: extraDirs) {
            do {
                let help = try await commandRunner.run(executable: binary, arguments: ["usage", "--help"], timeoutSeconds: 3)
                let helpText = String(data: help.stdout + help.stderr, encoding: .utf8) ?? ""
                if help.exitCode == 0 && helpText.localizedCaseInsensitiveContains("usage") {
                    let result = try await commandRunner.run(executable: binary, arguments: ["usage", "--json"], timeoutSeconds: 12)
                    if result.exitCode == 0 {
                        let windows = AntigravityQuotaMapper.fromOfficialCLIJSON(result.stdout, capturedAt: now)
                        if !windows.isEmpty {
                            return ProviderFetchResult(
                                provider: .antigravity,
                                status: .normal,
                                sourceLabel: "官方 agy CLI",
                                windows: windows
                            )
                        }
                    }
                    return ProviderFetchResult(
                        provider: .antigravity,
                        status: .disconnected,
                        sourceLabel: "官方 agy CLI",
                        errorMessage: "agy usage 未返回有效配额（可能未登录或无可用窗口）"
                    )
                }
            } catch {
                return ProviderFetchResult(
                    provider: .antigravity,
                    status: .stale,
                    sourceLabel: "官方 agy CLI",
                    errorMessage: "agy 查询超时或执行失败：\(error.localizedDescription)"
                )
            }
        }

        // Fallback to any previously imported statusline / user-export snapshot stored in Pulse DB
        if let cached = try? await store.fetchLatestQuotaSnapshots(for: .antigravity), !cached.isEmpty {
            let newest = cached.map(\.capturedAt).max() ?? now
            let isOld = now.timeIntervalSince(newest) > 30 * 60
            return ProviderFetchResult(
                provider: .antigravity,
                status: isOld ? .stale : .normal,
                sourceLabel: "状态栏快照 / 手动导入",
                windows: cached,
                errorMessage: isOld ? "未检测到官方 agy CLI，当前为历史快照" : nil,
                diagnosticsDetail: "本机未安装官方 agy CLI，可通过 `Pulse --antigravity-statusline` 或手动导入 JSON 更新。"
            )
        }

        return ProviderFetchResult(
            provider: .antigravity,
            status: .disconnected,
            sourceLabel: "官方 agy CLI",
            errorMessage: "未检测到官方 agy CLI（当前不探测未公开本机端口）",
            diagnosticsDetail: "请安装官方 Antigravity CLI 并登录后刷新，或使用状态栏 hook / JSON 导入。"
        )
    }
}

public struct APIKeyQuotaAdapter: ProviderAdapter {
    public let providerID: ProviderID
    public let credentialAccount: String
    public let url: URL
    public let sourceLabel: String
    public let http: any HTTPClientProtocol
    public let credentials: any CredentialStoreProtocol
    public let mapper: @Sendable (Data, String, Date) -> [QuotaWindowSnapshot]
    public let disclosedEndpoints: [NetworkEndpointDisclosure]

    public init(
        providerID: ProviderID,
        credentialAccount: String,
        url: URL,
        sourceLabel: String,
        http: any HTTPClientProtocol,
        credentials: any CredentialStoreProtocol,
        mapper: @escaping @Sendable (Data, String, Date) -> [QuotaWindowSnapshot]
    ) {
        self.providerID = providerID
        self.credentialAccount = credentialAccount
        self.url = url
        self.sourceLabel = sourceLabel
        self.http = http
        self.credentials = credentials
        self.mapper = mapper
        self.disclosedEndpoints = NetworkDisclosures.all.filter { $0.provider == providerID }
    }

    public func fetchQuota(now: Date) async -> ProviderFetchResult {
        guard let apiKey = credentials.readSecret(account: credentialAccount), !apiKey.isEmpty else {
            return ProviderFetchResult(
                provider: providerID,
                status: .disconnected,
                sourceLabel: sourceLabel,
                errorMessage: "未配置 API Key（可在 设置 → 数据源 中安全存入钥匙串）"
            )
        }
        let accountHash = PulseCrypto.anonymousHash(apiKey)
        do {
            let resp = try await http.send(PulseHTTPRequest(
                method: "GET",
                url: url,
                headers: [
                    "Authorization": "Bearer \(apiKey)",
                    "Accept": "application/json",
                    "User-Agent": "Pulse/1.0"
                ]
            ))
            switch resp.statusCode {
            case 200..<300:
                let windows = mapper(resp.body, accountHash, now)
                if windows.isEmpty {
                    return ProviderFetchResult(provider: providerID, status: .stale, sourceLabel: sourceLabel, errorMessage: "响应格式无法解析")
                }
                return ProviderFetchResult(provider: providerID, status: .normal, sourceLabel: sourceLabel, windows: windows)
            case 401, 403:
                return ProviderFetchResult(provider: providerID, status: .permissionDenied, sourceLabel: sourceLabel, errorMessage: "授权无效或已撤销（HTTP \(resp.statusCode)）")
            case 429:
                return ProviderFetchResult(provider: providerID, status: .stale, sourceLabel: sourceLabel, retryAfter: resp.retryAfterDate(now: now) ?? now.addingTimeInterval(300), errorMessage: "请求受限（HTTP 429），已退避重试")
            default:
                return ProviderFetchResult(provider: providerID, status: .stale, sourceLabel: sourceLabel, errorMessage: "服务返回异常（HTTP \(resp.statusCode)）")
            }
        } catch {
            return ProviderFetchResult(provider: providerID, status: .stale, sourceLabel: sourceLabel, errorMessage: "网络请求失败：\(error.localizedDescription)")
        }
    }
}

public struct CLIOnlyProviderAdapter: ProviderAdapter {
    public let providerID: ProviderID
    public let binaryName: String
    public let sourceLabel: String
    public let commandRunner: any CommandRunnerProtocol
    public let disclosedEndpoints: [NetworkEndpointDisclosure]

    public init(providerID: ProviderID, binaryName: String, sourceLabel: String, commandRunner: any CommandRunnerProtocol) {
        self.providerID = providerID
        self.binaryName = binaryName
        self.sourceLabel = sourceLabel
        self.commandRunner = commandRunner
        self.disclosedEndpoints = NetworkDisclosures.all.filter { $0.provider == providerID }
    }

    public func fetchQuota(now: Date) async -> ProviderFetchResult {
        let extra = [FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin").path, "/opt/homebrew/bin", "/usr/local/bin"]
        guard commandRunner.findExecutable(named: binaryName, extraDirectories: extra) != nil else {
            return ProviderFetchResult(provider: providerID, status: .disconnected, sourceLabel: sourceLabel, errorMessage: "本机未安装 \(binaryName) CLI")
        }
        return ProviderFetchResult(provider: providerID, status: .disconnected, sourceLabel: sourceLabel, errorMessage: "已检测到 \(binaryName)，尚未完成实测验证")
    }
}

public struct LocalOnlyPlaceholderAdapter: ProviderAdapter {
    public let providerID: ProviderID
    public let status: ProviderHealthStatus
    public let sourceLabel: String
    public let message: String
    public let disclosedEndpoints: [NetworkEndpointDisclosure]

    public init(providerID: ProviderID, status: ProviderHealthStatus, sourceLabel: String, message: String) {
        self.providerID = providerID
        self.status = status
        self.sourceLabel = sourceLabel
        self.message = message
        self.disclosedEndpoints = NetworkDisclosures.all.filter { $0.provider == providerID }
    }

    public func fetchQuota(now: Date) async -> ProviderFetchResult {
        ProviderFetchResult(provider: providerID, status: status, sourceLabel: sourceLabel, errorMessage: message)
    }
}
