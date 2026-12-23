import Foundation

// MARK: - Abstract Platform-Independent I/O Protocols

public struct PulseHTTPRequest: Sendable {
    public let method: String
    public let url: URL
    public let headers: [String: String]
    public let body: Data?
    public let timeoutSeconds: TimeInterval

    public init(
        method: String = "GET",
        url: URL,
        headers: [String: String] = [:],
        body: Data? = nil,
        timeoutSeconds: TimeInterval = 15
    ) {
        self.method = method
        self.url = url
        self.headers = headers
        self.body = body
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
    func readExternalKeychainPassword(service: String, account: String) async -> String?
    func environmentValue(_ key: String) -> String?
}

public extension CommandRunnerProtocol {
    func readExternalKeychainPassword(service: String, account: String) async -> String? { nil }
    func environmentValue(_ key: String) -> String? { ProcessInfo.processInfo.environment[key] }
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
    public let codexAccounts: CodexAccountReport?
    /// Set when some local logs could not be read, so the recorded usage may be too low.
    public var usageIssue: String?
    /// The adapter spaces out its own requests, so an old reading must not also slow down the local refresh.
    public var pacesItself = false

    public init(
        provider: ProviderID,
        status: ProviderHealthStatus,
        sourceLabel: String,
        windows: [QuotaWindowSnapshot] = [],
        retryAfter: Date? = nil,
        errorMessage: String? = nil,
        diagnosticsDetail: String? = nil,
        codexAccounts: CodexAccountReport? = nil,
        usageIssue: String? = nil
    ) {
        self.provider = provider
        self.status = status
        self.sourceLabel = sourceLabel
        self.windows = windows
        self.retryAfter = retryAfter
        self.errorMessage = errorMessage
        self.diagnosticsDetail = diagnosticsDetail
        self.codexAccounts = codexAccounts
        self.usageIssue = usageIssue
    }

    func pacingItself() -> Self {
        var copy = self
        copy.pacesItself = true
        return copy
    }

    func noting(usageIssue: String?) -> Self {
        var copy = self
        copy.usageIssue = usageIssue
        return copy
    }
}

public protocol ProviderAdapter: Sendable {
    var providerID: ProviderID { get }
    var disclosedEndpoints: [NetworkEndpointDisclosure] { get }
    func fetchQuota(now: Date) async -> ProviderFetchResult
}

// MARK: - Complete Network Transparency Registry

public enum NetworkDisclosures {
    public static var all: [NetworkEndpointDisclosure] { [
        NetworkEndpointDisclosure(
            provider: .codex,
            endpoint: L("Codex 登录目录、AI Switcher/accounts.json 与已关联的 .aisw 配置"),
            purpose: L("识别已登录账号和前台配置，备注仅保存在本机；不修改登录状态"),
            nature: L("本机只读，可关闭自动复用"),
            requiresOptIn: false
        ),
        NetworkEndpointDisclosure(
            provider: .codex,
            endpoint: L("本地 ~/.codex/sessions/**/*.jsonl(.zst)"),
            purpose: L("增量读取 token_usage_record 用量与 rate_limits 额度快照"),
            nature: L("仅本地（默认）"),
            requiresOptIn: false
        ),
        NetworkEndpointDisclosure(
            provider: .codex,
            endpoint: "GET https://chatgpt.com/backend-api/wham/usage",
            purpose: L("按已登录账号分别刷新 5 小时、周额度、Spark、积分和重置卡数"),
            nature: L("内部端点（可选授权）"),
            requiresOptIn: true
        ),
        NetworkEndpointDisclosure(
            provider: .codex,
            endpoint: "GET https://chatgpt.com/backend-api/wham/rate-limit-reset-credits",
            purpose: L("只读查询重置卡到期时间（有卡时按需获取，通常缓存 1 小时，不兑换）"),
            nature: L("内部端点（可选授权）"),
            requiresOptIn: true
        ),
        NetworkEndpointDisclosure(
            provider: .codex,
            endpoint: "GET https://chatgpt.com/backend-api/wham/profiles/me",
            purpose: L("可选读取跨设备累计 Token 与连续活跃天数"),
            nature: L("内部端点（可选授权）"),
            requiresOptIn: true
        ),
        NetworkEndpointDisclosure(
            provider: .antigravity,
            endpoint: "POST https://cloudcode-pa.googleapis.com/v1internal:loadCodeAssist",
            purpose: L("读取套餐名称（如 Google AI Pro）与所属 Cloud 项目（缓存 1 小时）"),
            nature: L("官方 Cloud Code 接口（读本机钥匙串）"),
            requiresOptIn: true
        ),
        NetworkEndpointDisclosure(
            provider: .antigravity,
            endpoint: "POST https://daily-cloudcode-pa.googleapis.com/v1internal:retrieveUserQuotaSummary",
            purpose: L("读取 Gemini、Claude / GPT 和 Argon 的独立配额窗口"),
            nature: L("官方 Cloud Code 接口（读本机钥匙串）"),
            requiresOptIn: true
        ),
        NetworkEndpointDisclosure(
            provider: .antigravity,
            endpoint: L("本地 ~/.gemini/antigravity*/brain/**/transcript.jsonl + conversation_summaries.db"),
            purpose: L("增量读取 Antigravity Token 用量与工作区归属（绝不存储对话内容）"),
            nature: L("仅本地（默认）"),
            requiresOptIn: false
        ),
        NetworkEndpointDisclosure(
            provider: .antigravity,
            endpoint: L("本机官方 agy usage --json / 状态栏快照"),
            purpose: L("读取独立模型组配额（回退方案）"),
            nature: L("官方 CLI（仅本机）"),
            requiresOptIn: false
        ),
        NetworkEndpointDisclosure(
            provider: .deepseek,
            endpoint: L("本地 ~/.dsh/sessions/**/session[.vN].jsonl[.zstd]"),
            purpose: L("增量读取 DeepSeek Harness (dsh) Token 用量与 TTFT/吞吐（不含正文）"),
            nature: L("仅本地（默认）"),
            requiresOptIn: false
        ),
        NetworkEndpointDisclosure(
            provider: .deepseek,
            endpoint: "GET https://api.deepseek.com/user/balance",
            purpose: L("查询 DeepSeek 按量 API 余额（赠送/充值分项）"),
            nature: L("官方公开 API"),
            requiresOptIn: true
        ),
        NetworkEndpointDisclosure(
            provider: .claude,
            endpoint: L("本地 ~/.claude/projects/**/*.jsonl（及 CLAUDE_CONFIG_DIR / 用户添加的目录）"),
            purpose: L("按消息 ID/requestId 去重统计用量（区分 5m/1h 缓存写入）"),
            nature: L("仅本地（默认）"),
            requiresOptIn: false
        ),
        NetworkEndpointDisclosure(
            provider: .claude,
            endpoint: L("本地 ~/.claude.json 和 ~/Library/Application Support/Claude/plan-usage-history.json"),
            purpose: L("校验 CLI 账号或桌面版组织后读取近期订阅额度"),
            nature: L("仅本地（需在设置中开启）"),
            requiresOptIn: true
        ),
        NetworkEndpointDisclosure(
            provider: .claude,
            endpoint: L("本地 ~/Library/Application Support/Claude/claude-code-sessions/**/local_*.json"),
            purpose: L("仅读取 cliSessionId，判断 Claude Desktop 内置 Claude Code 的日志是否可用（不读凭据与正文）"),
            nature: L("仅本地（需在设置中开启）"),
            requiresOptIn: true
        ),
        NetworkEndpointDisclosure(
            provider: .claude,
            endpoint: "GET https://api.anthropic.com/api/oauth/usage",
            purpose: L("只读读取 5h / 7d / Sonnet / Fable / 超额消费（最少 1 分钟间隔）"),
            nature: L("官方 OAuth 接口（读本机凭据）"),
            requiresOptIn: true
        ),
        NetworkEndpointDisclosure(
            provider: .gemini,
            endpoint: L("本地 ~/.gemini/tmp/*/chats/session-*.json[l]"),
            purpose: L("增量读取 Gemini CLI 会话 Token 用量"),
            nature: L("仅本地（默认）"),
            requiresOptIn: false
        ),
        NetworkEndpointDisclosure(
            provider: .opencode,
            endpoint: L("本地 ~/.local/share/opencode/opencode.db"),
            purpose: L("只读查询 OpenCode Token 用量"),
            nature: L("仅本地（默认）"),
            requiresOptIn: false
        ),
        NetworkEndpointDisclosure(
            provider: .commandCode,
            endpoint: "GET https://api.commandcode.ai/alpha/whoami?limits=1 & /alpha/billing/credits",
            purpose: L("查询 Command Code 5h/7d 滚动额度或积分余额"),
            nature: L("CLI Alpha 接口"),
            requiresOptIn: true
        ),
        NetworkEndpointDisclosure(
            provider: .tokenHarbor,
            endpoint: "GET https://tokenharbor.ai/api/cli/free-tier",
            purpose: L("查询 Token Harbor 免费/套餐额度余量"),
            nature: L("官方 CLI 文档接口"),
            requiresOptIn: true
        ),
        NetworkEndpointDisclosure(
            provider: .customCredits,
            endpoint: L("GET <用户配置网关>/v1/usage/by-model & /v1/usage/daily-credit"),
            purpose: L("读取用户自定义网关积分用量"),
            nature: L("用户自定义网关"),
            requiresOptIn: true
        ),
        NetworkEndpointDisclosure(
            provider: .muse,
            endpoint: L("本机官方 muse usage --json & ~/.local/share/muse/sessions"),
            purpose: L("读取 Muse 用量与额度"),
            nature: L("官方 CLI / 仅本地"),
            requiresOptIn: false
        ),
        NetworkEndpointDisclosure(
            provider: .codex,
            endpoint: "GET https://openrouter.ai/api/v1/models & https://open.er-api.com/v6/latest/USD",
            purpose: L("可选按日更新回退模型价格与实时汇率（失败时回退内置表）"),
            nature: L("公开只读目录"),
            requiresOptIn: false
        ),
        NetworkEndpointDisclosure(
            provider: .codex,
            endpoint: "GET status.openai.com / status.claude.com / status.deepseek.com / status.cloud.google.com",
            purpose: L("读取上游服务状态与故障公告（5 分钟缓存）"),
            nature: L("公开状态页"),
            requiresOptIn: false
        )
    ] }
}

// MARK: - Concrete Adapters
// (`AntigravityProviderAdapter`, `CodexProviderAdapter`, `DeepSeekProviderAdapter`, and others live in dedicated files.)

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
