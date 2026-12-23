import Foundation

// MARK: - Claude Code data-source discovery (CLI + Claude Desktop)
//
// Local usage statistics and online subscription quota are kept strictly apart:
// this file only discovers *local* sources and classifies why they may be missing.
// Nothing here reads credentials, tokens or conversation content.
//
// Known layouts (evidence: References/codex-token-meter, References/TokenTracker):
//   - CLI transcripts: `~/.claude/projects/<encoded-cwd>/<session>.jsonl`,
//     `$XDG_CONFIG_HOME/claude/projects`, `$CLAUDE_CONFIG_DIR/projects`.
//   - Claude Desktop session metadata (no token usage):
//     `~/Library/Application Support/Claude/claude-code-sessions/<account>/<org>/local_*.json`
//     with a `cliSessionId` field that names the matching CLI transcript.
/// User-controlled options. Anything outside the long-standing CLI roots is opt-in.
public struct ClaudeSourceOptions: Sendable, Equatable {
    /// Read the local quota response only when explicitly enabled.
    public var readUsageCache: Bool
    public var detectDesktop: Bool
    /// Directories the user picked explicitly (a Claude config dir or a `projects` dir).
    public var extraRoots: [String]

    public init(detectDesktop: Bool = false, readUsageCache: Bool = false, extraRoots: [String] = []) {
        self.detectDesktop = detectDesktop
        self.readUsageCache = readUsageCache
        self.extraRoots = extraRoots
    }
}

/// Why local Claude Code usage is (un)available. Never says anything about online quota.
public enum ClaudeLocalSourceState: Sendable, Equatable {
    /// At least one transcript JSONL was found.
    case ready
    /// Claude Code looks installed (config dir or Desktop sessions), but no transcript yet.
    case noLogs
    /// Claude Desktop has Claude Code sessions, but none of their transcripts are in a known root.
    case desktopTranscriptsNotFound
    /// A root exists but cannot be read.
    case permissionDenied(path: String)
    /// Neither the CLI config dir nor (when allowed to look) Claude Desktop was found.
    case notInstalled
}

public struct ClaudeSourceProbe: Sendable, Equatable {
    public var scannedRoots: [String] = []
    public var unreadableRoots: [String] = []
    public var jsonlFiles: [URL] = []
    public var cliConfigFound = false
    public var desktopChecked = false
    public var desktopAppFound = false
    public var desktopSessionCount = 0
    /// Desktop sessions whose `cliSessionId` has no transcript in any scanned root.
    public var desktopSessionsWithoutTranscript = 0

    public var state: ClaudeLocalSourceState {
        if !jsonlFiles.isEmpty { return .ready }
        if let denied = unreadableRoots.first { return .permissionDenied(path: denied) }
        if desktopSessionCount > 0 && desktopSessionsWithoutTranscript > 0 { return .desktopTranscriptsNotFound }
        if cliConfigFound || desktopAppFound || desktopSessionCount > 0 { return .noLogs }
        return .notInstalled
    }

    /// One-line, user-facing summary of the local side (Chinese, matching the app's UI language).
    public var summary: String {
        var parts = ["本地日志 \(jsonlFiles.count) 个"]
        if desktopChecked {
            if desktopAppFound || desktopSessionCount > 0 {
                parts.append("Claude Desktop 会话 \(desktopSessionCount) 个")
            } else {
                parts.append("未发现 Claude Desktop")
            }
        }
        if !unreadableRoots.isEmpty {
            parts.append("无法读取 \(unreadableRoots.count) 个目录")
        }
        return parts.joined(separator: " · ")
    }
}

public enum ClaudeSourceDiscovery {
    /// Long-standing CLI roots plus the user's explicit extra roots.
    public static func projectRoots(
        env: [String: String],
        options: ClaudeSourceOptions,
        home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> [URL] {
        var roots = ClaudeJSONLParser.defaultProjectRoots(env: env, home: home)
        let fm = FileManager.default
        for raw in options.extraRoots {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let base = URL(fileURLWithPath: (trimmed as NSString).expandingTildeInPath, isDirectory: true)
            // Accept either a Claude config dir (containing `projects/`) or a `projects` dir itself.
            let projects = base.appendingPathComponent("projects", isDirectory: true)
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: projects.path, isDirectory: &isDir), isDir.boolValue {
                roots.append(projects)
            } else {
                roots.append(base)
            }
        }
        return roots
    }

    /// Claude Desktop's Claude Code session metadata directory.
    public static func desktopSessionsRoot(home: URL) -> URL {
        home.appendingPathComponent("Library/Application Support/Claude/claude-code-sessions", isDirectory: true)
    }

    public static func desktopAppCandidates(home: URL) -> [URL] {
        [
            URL(fileURLWithPath: "/Applications/Claude.app", isDirectory: true),
            home.appendingPathComponent("Applications/Claude.app", isDirectory: true)
        ]
    }

    public static func probe(
        env: [String: String],
        options: ClaudeSourceOptions,
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        desktopApps: [URL]? = nil
    ) -> ClaudeSourceProbe {
        let fm = FileManager.default
        var result = ClaudeSourceProbe()

        // CLI config dir (existence only).
        var configDirs = [home.appendingPathComponent(".claude", isDirectory: true)]
        if let custom = env["CLAUDE_CONFIG_DIR"], !custom.isEmpty {
            configDirs += custom.split(separator: ",").map {
                URL(fileURLWithPath: $0.trimmingCharacters(in: .whitespaces), isDirectory: true)
            }
        }
        result.cliConfigFound = configDirs.contains { isDirectory($0, fm: fm) }

        // Transcript roots.
        var readableRoots: [URL] = []
        var seenRoots = Set<String>()
        for root in projectRoots(env: env, options: options, home: home) {
            let resolved = root.resolvingSymlinksInPath()
            guard seenRoots.insert(resolved.path).inserted, isDirectory(resolved, fm: fm) else { continue }
            if fm.isReadableFile(atPath: resolved.path) {
                readableRoots.append(resolved)
                result.scannedRoots.append(resolved.path)
            } else {
                result.unreadableRoots.append(resolved.path)
            }
        }
        result.jsonlFiles = ClaudeJSONLParser.discoverJSONLFiles(in: readableRoots)

        // Claude Desktop: only when the user opted in.
        if options.detectDesktop {
            result.desktopChecked = true
            let apps = desktopApps ?? desktopAppCandidates(home: home)
            result.desktopAppFound = apps.contains { isDirectory($0, fm: fm) }
            let sessionsRoot = desktopSessionsRoot(home: home)
            if isDirectory(sessionsRoot, fm: fm) {
                if !fm.isReadableFile(atPath: sessionsRoot.path) {
                    result.unreadableRoots.append(sessionsRoot.path)
                } else {
                    let ids = desktopCLISessionIDs(in: sessionsRoot)
                    result.desktopSessionCount = ids.count
                    let transcriptIDs = Set(result.jsonlFiles.map { $0.deletingPathExtension().lastPathComponent })
                    result.desktopSessionsWithoutTranscript = ids.filter { id in
                        guard let id else { return false }  // no CLI id yet: nothing to match
                        return !transcriptIDs.contains(id)
                    }.count
                }
            }
        }
        return result
    }

    /// Reads only the `cliSessionId` field of each `local_*.json` metadata file.
    /// Returns one entry per Desktop session (nil when the session has no CLI id yet).
    static func desktopCLISessionIDs(in root: URL) -> [String?] {
        let fm = FileManager.default
        var ids: [String?] = []
        let accounts = (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
        for account in accounts {
            let orgs = (try? fm.contentsOfDirectory(at: account, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
            for org in orgs {
                let entries = (try? fm.contentsOfDirectory(at: org, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
                for entry in entries where entry.lastPathComponent.hasPrefix("local_") && entry.pathExtension == "json" {
                    ids.append(parseDesktopCLISessionID(at: entry))
                }
            }
        }
        return ids
    }

    static func parseDesktopCLISessionID(at url: URL) -> String? {
        guard let data = try? Data(contentsOf: url),
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let id = object["cliSessionId"] as? String, !id.isEmpty else { return nil }
        return id
    }

    private static func isDirectory(_ url: URL, fm: FileManager) -> Bool {
        var isDir: ObjCBool = false
        return fm.fileExists(atPath: url.path, isDirectory: &isDir) && isDir.boolValue
    }
}

// MARK: - Online quota outcome (official OAuth usage endpoint only)

public enum ClaudeQuotaOutcome: Sendable, Equatable {
    case disabled
    case noCredential
    /// The stored login has run out. Only Claude Code itself renews it.
    case expired(at: Date)
    case throttled(until: Date)
    case rateLimited(until: Date)
    case unauthorized(status: Int)
    case httpError(status: Int)
    case networkError
    case unrecognizedPayload
    case success

    /// User-facing reason. Online quota is never derived from local token counts.
    public var message: String {
        switch self {
        case .disabled:
            "在线查询未开启，只能等 Claude 写入新的本地记录"
        case .noCredential:
            "未找到 Claude Code CLI 登录。桌面版会话日志不含订阅额度，可在设置中启用额度缓存或登录 CLI。"
        case .expired(let date):
            "Claude Code 登录凭据已于 \(PulseDateHelpers.formatLocalClock(date)) 过期，在终端使用一次 Claude Code 即可续期"
        case .throttled(let until):
            "在线额度 1 分钟内已查询过，下次 \(PulseDateHelpers.formatLocalClock(until))"
        case .rateLimited(let until):
            "额度接口限流（HTTP 429），\(PulseDateHelpers.formatLocalClock(until)) 后重试"
        case .unauthorized(let status):
            "Claude 登录已过期或无权限（HTTP \(status)），请重新登录 Claude Code"
        case .httpError(let status):
            "额度接口返回 HTTP \(status)"
        case .networkError:
            "无法连接额度接口（网络错误或超时）"
        case .unrecognizedPayload:
            "额度接口返回格式无法识别（待验证）"
        case .success:
            "在线额度已更新"
        }
    }
}

/// Maps local source state + quota outcome to the provider status shown in the UI.
public enum ClaudeStatusResolver {
    /// Cached official quota older than this is reported as stale, never as live.
    public static let cacheFreshness: TimeInterval = 30 * 60

    public static func unavailable(
        probe: ClaudeSourceProbe,
        quota: ClaudeQuotaOutcome,
        options: ClaudeSourceOptions
    ) -> (status: ProviderHealthStatus, message: String) {
        switch probe.state {
        case .ready:
            return (.normal, quota.message)
        case .permissionDenied(let path):
            return (.permissionDenied, "无法读取 \(abbreviate(path))（权限不足）。请检查该目录权限，或在系统设置 › 隐私与安全性中允许 Pulse 访问")
        case .desktopTranscriptsNotFound:
            return (.unsupported, "检测到 Claude Desktop 内置 Claude Code 会话，但在已知目录中未找到对应日志。可在设置 › 数据源 › Claude Code 中添加日志目录")
        case .noLogs:
            return (.disconnected, "已检测到 Claude Code，但还没有本地会话日志。\(quota.message)")
        case .notInstalled:
            let hint = options.detectDesktop
                ? "未检测到 Claude Code CLI 或 Claude Desktop"
                : "未检测到 Claude Code CLI（~/.claude）。如使用 Claude Desktop，请在设置 › 数据源 › Claude Code 中开启桌面版检测"
            return (.disconnected, hint)
        }
    }

    public static func abbreviate(_ path: String) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return path.hasPrefix(home) ? "~" + path.dropFirst(home.count) : path
    }
}

/// Picks the best reading for each window out of everything that is known.
enum ClaudeQuotaMerge {
    /// The newest valid reading per window, whichever source it came from. How old it is decides only how it is labelled.
    /// Sources name the one signed-in account differently, so all results share a single account id.
    static func newest(_ readings: [QuotaWindowSnapshot], now: Date) -> [QuotaWindowSnapshot] {
        let groups = Dictionary(grouping: readings.filter { isCurrent($0, now: now) }) { $0.poolId + ":" + $0.windowId }
        return groups.values.compactMap { group -> QuotaWindowSnapshot? in
            let sorted = group.sorted { $0.capturedAt > $1.capturedAt }
            guard let best = sorted.first, best.resetsAt == nil else { return sorted.first }
            return sorted.dropFirst().lazy.compactMap { borrowReset(from: $0, for: best) }.first ?? best
        }
        .map { $0.accountHash == "default" ? $0 : copy($0, resetsAt: $0.resetsAt, startsAt: $0.startsAt, plan: $0.planName) }
        .sorted { ($0.poolId != "claude" ? 1 : 0, $0.windowMinutes ?? 0, $0.poolId) < ($1.poolId != "claude" ? 1 : 0, $1.windowMinutes ?? 0, $1.poolId) }
    }

    /// False once the window must have reset since the reading was taken.
    private static func isCurrent(_ window: QuotaWindowSnapshot, now: Date) -> Bool {
        guard window.usedPercent != nil, window.capturedAt <= now else { return false }
        if let reset = window.resetsAt { return reset > now }
        return now.timeIntervalSince(window.capturedAt) < Double(window.windowMinutes ?? 0) * 60
    }

    /// The desktop app records percentages without reset times. An earlier reading supplies the time when both
    /// fall in the same window: that window is still running, and use only grew in between.
    private static func borrowReset(from earlier: QuotaWindowSnapshot, for window: QuotaWindowSnapshot) -> QuotaWindowSnapshot? {
        guard let reset = earlier.resetsAt, let minutes = window.windowMinutes, let used = window.usedPercent, let before = earlier.usedPercent,
              case let start = reset.addingTimeInterval(-Double(minutes) * 60),
              start <= window.capturedAt, used >= before - 1 else { return nil }
        return copy(window, resetsAt: reset, startsAt: start, plan: window.planName ?? earlier.planName)
    }

    private static func copy(_ w: QuotaWindowSnapshot, resetsAt: Date?, startsAt: Date?, plan: String?) -> QuotaWindowSnapshot {
        QuotaWindowSnapshot(provider: w.provider, accountHash: "default", poolId: w.poolId, poolName: w.poolName, windowId: w.windowId,
            windowLabel: w.windowLabel, windowMinutes: w.windowMinutes, usedPercent: w.usedPercent, resetsAt: resetsAt, planName: plan,
            sourceKind: w.sourceKind, capturedAt: w.capturedAt, startsAt: startsAt, billingKind: w.billingKind, billingUsed: w.billingUsed,
            billingLimit: w.billingLimit, billingCurrency: w.billingCurrency)
    }
}

/// Never persist this optional cache as a live API observation. Revalidate it on every refresh.
enum ClaudeUsageCache {
    static func windows(data: Data, now: Date) -> [QuotaWindowSnapshot] {
        guard let config = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let profile = config["oauthAccount"] as? [String: Any],
              let account = profile["accountUuid"] as? String, !account.isEmpty,
              let cache = config["cachedUsageUtilization"] as? [String: Any],
              cache["accountUuid"] as? String == account,
              let milliseconds = cache["fetchedAtMs"] as? Double,
              let body = cache["utilization"] as? [String: Any],
              let payload = try? JSONSerialization.data(withJSONObject: body) else { return [] }
        let captured = Date(timeIntervalSince1970: milliseconds / 1000)
        guard captured <= now else { return [] }
        return AdditionalQuotaMappers.fromClaudeOAuthUsage(payload, capturedAt: captured, sourceKind: "claude_usage_cache")
            .filter { window in
                guard let reset = window.resetsAt, let used = window.usedPercent else { return false }
                return reset > now && (0...100).contains(used)
            }
    }
}

/// Only the documented subscription windows cross the process boundary.
public enum ClaudeStatusLine {
    private struct Window: Codable {
        let used: Double
        let reset: Double
    }
    private struct Snapshot: Codable {
        let captured: Double
        var fiveHour: Window?
        var sevenDay: Window?
    }
    private struct InputWindow: Decodable {
        let used_percentage: Double
        let resets_at: Double
    }
    public static func directory(home: URL) -> URL {
        home.appendingPathComponent("Library/Application Support/Pulse/ClaudeStatusLine", isDirectory: true)
    }
    private static func file(_ home: URL) -> URL {
        directory(home: home).appendingPathComponent("quota.json")
    }

    public static func capture(_ input: Data, home: URL, now: Date) throws -> String {
        guard let object = try JSONSerialization.jsonObject(with: input) as? [String: Any] else { return "" }
        let limits = object["rate_limits"] as? [String: Any] ?? [:]
        func read(_ name: String) -> Window? {
            guard let value = limits[name] as? [String: Any],
                  let payload = try? JSONSerialization.data(withJSONObject: value),
                  let w = try? JSONDecoder().decode(InputWindow.self, from: payload),
                  (0...100).contains(w.used_percentage), w.resets_at > now.timeIntervalSince1970 else { return nil }
            return Window(used: w.used_percentage, reset: w.resets_at)
        }
        let snapshot = Snapshot(captured: now.timeIntervalSince1970, fiveHour: read("five_hour"), sevenDay: read("seven_day"))
        try FileManager.default.createDirectory(at: directory(home: home), withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try JSONEncoder().encode(snapshot).write(to: file(home), options: .atomic)
        return [("5h", snapshot.fiveHour), ("7d", snapshot.sevenDay)].compactMap { label, window in
            window.map { label + " " + String(format: "%.1f%%", 100 - $0.used) }
        }.joined(separator: " · ")
    }

    public static func windows(home: URL, now: Date) -> [QuotaWindowSnapshot] {
        guard let data = try? Data(contentsOf: file(home)), data.count < 4096,
              let snapshot = try? JSONDecoder().decode(Snapshot.self, from: data),
              snapshot.captured <= now.timeIntervalSince1970 else { return [] }
        func map(_ value: Window?, id: String, label: String, minutes: Int) -> QuotaWindowSnapshot? {
            guard let value, (0...100).contains(value.used), value.reset > now.timeIntervalSince1970 else { return nil }
            let reset = Date(timeIntervalSince1970: value.reset)
            return QuotaWindowSnapshot(provider: .claude, accountHash: "statusline", poolId: "claude",
                poolName: "Claude", windowId: id, windowLabel: label, windowMinutes: minutes,
                usedPercent: value.used, resetsAt: reset, sourceKind: "claude_statusline",
                capturedAt: Date(timeIntervalSince1970: snapshot.captured),
                startsAt: reset.addingTimeInterval(-Double(minutes) * 60))
        }
        return [map(snapshot.fiveHour, id: "session", label: "5 小时窗口", minutes: 300),
                map(snapshot.sevenDay, id: "weekly", label: "周窗口", minutes: 10080)].compactMap { $0 }
    }
}

/// Desktop v2 records percentages but no reset times. Never infer a reset from sample time.
enum ClaudeDesktopUsage {
    private struct Profile: Decodable {
        struct Account: Decodable { let organizationUuid: String }
        let oauthAccount: Account
    }
    private struct History: Decodable {
        struct Sample: Decodable {
            struct Usage: Decodable { let fh: Double?; let sd: Double? }
            let t: Double
            let org: String
            let u: Usage
        }
        let version: Int
        let samples: [Sample]
    }

    static func windows(home: URL, profile: Data, now: Date) -> [QuotaWindowSnapshot] {
        let url = home.appendingPathComponent("Library/Application Support/Claude/plan-usage-history.json")
        let decoder = JSONDecoder()
        guard let org = try? decoder.decode(Profile.self, from: profile).oauthAccount.organizationUuid,
              !org.isEmpty, let data = try? Data(contentsOf: url, options: .mappedIfSafe),
              data.count <= 4_194_304, let history = try? decoder.decode(History.self, from: data),
              history.version == 2,
              let sample = history.samples.filter({ $0.org == org && $0.t <= now.timeIntervalSince1970 * 1000 })
                .max(by: { $0.t < $1.t }) else { return [] }
        let captured = Date(timeIntervalSince1970: sample.t / 1000)
        func window(_ used: Double?, _ id: String, _ label: String, _ minutes: Int) -> QuotaWindowSnapshot? {
            guard let used, (0...100).contains(used), now.timeIntervalSince(captured) < Double(minutes) * 60 else { return nil }
            return QuotaWindowSnapshot(provider: .claude, accountHash: "desktop", poolId: "claude",
                poolName: "Claude", windowId: id, windowLabel: label, windowMinutes: minutes,
                usedPercent: used, sourceKind: "claude_desktop_history", capturedAt: captured)
        }
        return [window(sample.u.fh, "session", "5 小时窗口", 300),
                window(sample.u.sd, "weekly", "周窗口", 10080)].compactMap { $0 }
    }
}
