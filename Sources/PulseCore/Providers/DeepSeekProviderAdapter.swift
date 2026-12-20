import Foundation

public struct DshSyncSummary: Sendable {
    public let filesDiscovered: Int
    public let filesParsed: Int
    public let eventsIngested: Int
}

/// Unified DeepSeek adapter:
/// 1. Incrementally scans DeepSeek Harness (`~/.dsh/sessions/**/session[.vN].jsonl[.zstd]`) into SQLite.
/// 2. Optionally queries `GET https://api.deepseek.com/user/balance` when API key exists in Pulse Keychain OR `DEEPSEEK_API_KEY`.
public actor DeepSeekProviderAdapter: ProviderAdapter {
    public nonisolated let providerID: ProviderID = .deepseek
    public let store: PulseSQLiteStore
    public let zstd: (any ZstdDecompressing)?
    public let http: any HTTPClientProtocol
    public let credentials: any CredentialStoreProtocol
    public let commandRunner: any CommandRunnerProtocol
    public nonisolated let disclosedEndpoints: [NetworkEndpointDisclosure] = NetworkDisclosures.all.filter { $0.provider == .deepseek }

    public init(
        store: PulseSQLiteStore,
        zstd: (any ZstdDecompressing)?,
        http: any HTTPClientProtocol,
        credentials: any CredentialStoreProtocol,
        commandRunner: any CommandRunnerProtocol
    ) {
        self.store = store
        self.zstd = zstd
        self.http = http
        self.credentials = credentials
        self.commandRunner = commandRunner
    }

    public func syncLocalDshSessions() async -> DshSyncSummary {
        let env: [String: String] = [
            "TOKENTRACKER_DSH_HOME": commandRunner.environmentValue("TOKENTRACKER_DSH_HOME") ?? "",
            "DSH_HOME": commandRunner.environmentValue("DSH_HOME") ?? ""
        ]
        let dshHome = DeepSeekHarnessParser.defaultDshHome(env: env)
        let files = await Task.detached(priority: .utility) {
            DeepSeekHarnessParser.discoverSessionFiles(dshHome: dshHome)
        }.value

        guard !files.isEmpty else {
            return DshSyncSummary(filesDiscovered: 0, filesParsed: 0, eventsIngested: 0)
        }

        let parser = DeepSeekHarnessParser(zstd: zstd)
        var owners = (try? await store.fetchDshMessageOwners()) ?? [:]
        var parsed = 0
        var ingested = 0
        var newOwners: [String: String] = [:]

        for url in files {
            do {
                let prev = try await store.fetchCursor(for: url.path)
                let snapshotOwners = owners
                let batch = try await Task.detached(priority: .utility) {
                    try parser.parseFile(at: url, previousCursor: prev, existingMessageOwners: snapshotOwners)
                }.value
                guard let batch else { continue }
                parsed += 1
                if !batch.events.isEmpty {
                    try await store.upsertUsageEvents(batch.events)
                    ingested += batch.events.count
                }
                for (k, v) in batch.claimedMessageOwners {
                    owners[k] = v
                    newOwners[k] = v
                }
                try await store.upsertCursor(batch.updatedCursor)
            } catch {
                // Skip corrupt or unreadable session safely
            }
        }
        if !newOwners.isEmpty {
            try? await store.upsertDshMessageOwners(newOwners)
        }
        return DshSyncSummary(filesDiscovered: files.count, filesParsed: parsed, eventsIngested: ingested)
    }

    public func fetchQuota(now: Date) async -> ProviderFetchResult {
        let sync = await syncLocalDshSessions()
        let syncNote = "DSH 本地会话 \(sync.filesDiscovered) 个，本次更新 \(sync.filesParsed) 个（新增 \(sync.eventsIngested) 条事件）。"

        let apiKey = credentials.readSecret(account: "deepseek.apiKey")
            ?? commandRunner.environmentValue("DEEPSEEK_API_KEY")

        if let apiKey, !apiKey.isEmpty, let url = URL(string: "https://api.deepseek.com/user/balance") {
            let accountHash = PulseCrypto.anonymousHash(apiKey)
            do {
                let resp = try await http.send(PulseHTTPRequest(
                    method: "GET",
                    url: url,
                    headers: ["Authorization": "Bearer \(apiKey)", "Accept": "application/json", "User-Agent": "Pulse/2.0"]
                ))
                if (200..<300).contains(resp.statusCode) {
                    let windows = AdditionalQuotaMappers.fromDeepSeekBalance(resp.body, accountHash: accountHash, capturedAt: now)
                    if !windows.isEmpty {
                        return ProviderFetchResult(
                            provider: .deepseek,
                            status: .normal,
                            sourceLabel: sync.filesDiscovered > 0 ? "DeepSeek API + DSH 本地日志" : "DeepSeek 官方余额 API",
                            windows: windows,
                            diagnosticsDetail: syncNote
                        )
                    }
                } else if resp.statusCode == 401 || resp.statusCode == 403 {
                    return ProviderFetchResult(
                        provider: .deepseek,
                        status: .permissionDenied,
                        sourceLabel: "DeepSeek 官方余额 API",
                        errorMessage: "API Key 无效或已失效（HTTP \(resp.statusCode)）",
                        diagnosticsDetail: syncNote
                    )
                }
            } catch {
                // Fall back to local DSH status cleanly
            }
        }

        if sync.filesDiscovered > 0 {
            return ProviderFetchResult(
                provider: .deepseek,
                status: .normal,
                sourceLabel: "DeepSeek Harness (dsh) 本地日志",
                windows: [],
                diagnosticsDetail: syncNote
            )
        }

        return ProviderFetchResult(
            provider: .deepseek,
            status: .disconnected,
            sourceLabel: "DeepSeek",
            errorMessage: "未检测到 ~/.dsh 会话且未配置 DeepSeek API Key",
            diagnosticsDetail: syncNote
        )
    }
}
