import Foundation

/// A presentation identity. Only the existing non-reversible account key is persisted by Pulse.
public struct CodexAccount: Identifiable, Equatable, Sendable {
    public let id: String
    public var name: String
    public var email: String?
    public var color: String?
    public var desktopProfiles: [UUID]

    public var shortID: String { String(id.suffix(4)).uppercased() }
    public var fallbackName: String {
        if !name.isEmpty { return name == CodexAccountSource.manualName ? L("手动配置") : name }
        if let email, let local = email.split(separator: "@").first {
            if email.lowercased().hasSuffix("@privaterelay.appleid.com") { return "Apple · \(shortID)" }
            return String(local.prefix(22))
        }
        return L("账号 \(shortID)")
    }

    public func displayName(notes: [String: String]) -> String {
        if let note = notes[id], !note.isEmpty { return note }
        return fallbackName
    }

    public static func cleanNote(_ input: String) -> String {
        let text = input.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return String(text.prefix(32))
    }
}

public struct CodexAccountDirectory: Equatable, Sendable {
    public var accounts: [CodexAccount] = []
    public var standardID: String?
    public var recentID: String?
    public var customID: String?

    public init() {}
    public func contains(_ key: String?) -> Bool { accounts.contains { $0.id == key } }

    /// Preference and the currently focused desktop are deliberately separate.
    public func selectedID(pin: String?, active: String?) -> String? {
        for id in [pin, active, standardID, customID, recentID] where contains(id) { return id }
        return accounts.first?.id
    }

    public func account(for profile: UUID) -> String? {
        accounts.first { $0.desktopProfiles.contains(profile) }?.id
    }
}

public struct CodexAccountReport: Sendable {
    public let directory: CodexAccountDirectory
    public let states: [String: ProviderQuotaState]
}

/// Authentication material never leaves the adapter. No passwords or tokens in UI, preferences or SQLite.
struct CodexLogin: Sendable {
    let token: String
    let accountID: String?
    var id: String { PulseCrypto.anonymousHash(accountID ?? token) }
}

struct CodexLogins: Sendable {
    var directory = CodexAccountDirectory()
    var byID: [String: CodexLogin] = [:]

    mutating func add(_ login: CodexLogin, email: String? = nil, name: String = "",
                      color: String? = nil, desktop: UUID? = nil, prefer: Bool = false) {
        let id = login.id
        if prefer || byID[id] == nil { byID[id] = login }
        if let i = directory.accounts.firstIndex(where: { $0.id == id }) {
            if directory.accounts[i].email == nil { directory.accounts[i].email = email }
            if let desktop {
                directory.accounts[i].desktopProfiles.append(desktop)
                if directory.accounts[i].name.isEmpty { directory.accounts[i].name = name }
                if directory.accounts[i].color == nil { directory.accounts[i].color = color }
            }
        } else {
            directory.accounts.append(CodexAccount(id: id, name: name, email: email, color: color,
                                                   desktopProfiles: desktop.map { [$0] } ?? []))
        }
    }
}

/// Discover actual signed-in profiles only. The Switcher profile registry is an allow-list,
/// never evidence of a login by itself. Historical quotas and stale process environments are not logins.
public struct CodexAccountSource: Sendable {
    /// Stored with the account, so it stays in the source language; `displayName` translates it.
    static let manualName = "手动配置"

    public let home: URL
    public let customHome: URL?
    public var switcher: URL { home.appendingPathComponent("Library/Application Support/AI Switcher") }
    public var profileRoot: URL { home.appendingPathComponent(".aisw") }
    public var standard: URL { home.appendingPathComponent(".codex") }
    public var alternate: URL { home.appendingPathComponent(".config/codex") }
    public var standardDesktop: URL { home.appendingPathComponent("Library/Application Support/Codex") }

    public init(home: URL = FileManager.default.homeDirectoryForCurrentUser,
                environmentHome: String? = ProcessInfo.processInfo.environment["CODEX_HOME"]) {
        self.home = home.standardizedFileURL
        if let path = environmentHome, path.hasPrefix("/"), path.count > 1 {
            let url = URL(fileURLWithPath: path).standardizedFileURL
            let managed = home.appendingPathComponent(".aisw").standardizedFileURL.path + "/"
            customHome = url.path.hasPrefix(managed) || url.resolvingSymlinksInPath().path.hasPrefix(managed) ? nil : url
        } else { customHome = nil }
    }

    public func desktopData(_ id: UUID) -> URL {
        switcher.appendingPathComponent("Desktop/\(id.uuidString)/UserData")
    }

    private static func object(_ url: URL, limit: Int = 128 * 1024) -> [String: Any]? {
        guard let attr = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              attr.isRegularFile == true, let n = attr.fileSize, n > 0, n <= limit,
              let data = try? Data(contentsOf: url), data.count <= limit else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    private static func text(_ value: Any?) -> String? {
        guard let v = value as? String else { return nil }
        let trimmed = v.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    // Only presentation metadata from the local identity token. It never authorizes a request.
    private static func identity(_ token: String?) -> (id: String?, email: String?) {
        guard let token else { return (nil, nil) }
        let pieces = token.split(separator: ".", omittingEmptySubsequences: false)
        guard pieces.count == 3 else { return (nil, nil) }
        var s = String(pieces[1]).replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        s.append(String(repeating: "=", count: (4 - s.utf8.count % 4) % 4))
        guard let data = Data(base64Encoded: s),
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return (nil, nil) }
        let auth = obj["https://api.openai.com/auth"] as? [String: Any]
        return (text(auth?["chatgpt_account_id"]), text(obj["email"]))
    }

    private static func read(_ root: URL) -> (CodexLogin, String?)? {
        guard let obj = object(root.appendingPathComponent("auth.json")) else { return nil }
        let tokens = obj["tokens"] as? [String: Any] ?? obj
        guard let access = text(tokens["access_token"]) else { return nil }
        let claims = identity(text(tokens["id_token"]))
        let id = text(tokens["account_id"]) ?? claims.id
        let email = claims.id == nil || id == claims.id ? claims.email : nil
        return (CodexLogin(token: access, accountID: id), email)
    }

    private func addManaged(to result: inout CodexLogins) {
        let fm = FileManager.default
        guard let manifest = Self.object(switcher.appendingPathComponent("accounts.json"), limit: 2_097_152),
              let records = manifest["accounts"] as? [[String: Any]],
              let roots = try? fm.contentsOfDirectory(at: profileRoot,
                                                       includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                                                       options: .skipsHiddenFiles) else { return }
        var homes: [UUID: URL] = [:]
        for root in roots {
            guard let values = try? root.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
                  values.isDirectory == true, values.isSymbolicLink != true,
                  let marker = Self.object(root.appendingPathComponent("ai-switcher-profile.json")),
                  marker["root"] as? String == switcher.standardizedFileURL.path,
                  let value = marker["id"] as? String, let uuid = UUID(uuidString: value) else { continue }
            homes[uuid] = root
        }
        let lastOpened = (manifest["lastOpenedID"] as? String).flatMap(UUID.init(uuidString:))
        for item in records {
            guard let value = item["id"] as? String, let uuid = UUID(uuidString: value),
                  let root = homes[uuid], item["desktopSignInPending"] as? Bool != true,
                  let connection = item["desktopCodexConnection"] as? [String: Any],
                  let identity = connection["identity"] as? [String: Any],
                  let confirmed = Self.text(identity["accountId"]),
                  let (login, email) = Self.read(root), login.accountID == confirmed else { continue }
            let label = CodexAccount.cleanNote(Self.text(item["name"]) ?? "")
            result.add(login, email: email ?? Self.text(identity["email"]), name: label,
                       color: Self.text(item["color"]), desktop: uuid)
            if uuid == lastOpened { result.directory.recentID = login.id }
        }
    }

    func discover(allowLocal: Bool, credentials: (any CredentialStoreProtocol)?) -> CodexLogins {
        var result = CodexLogins()
        if allowLocal {
            addManaged(to: &result)
            // Deduplicate shared workspaces by account, not by profile name or mail address.
            var visited = Set<String>()
            for root in [standard, alternate, customHome].compactMap({ $0 }) {
                guard visited.insert(root.path).inserted, let (login, email) = Self.read(root) else { continue }
                let primary = root.path == standard.path
                result.add(login, email: email, prefer: primary)
                if primary { result.directory.standardID = login.id }
                else if result.directory.customID == nil || root.path == customHome?.path {
                    result.directory.customID = login.id
                }
            }
        }
        if let token = Self.text(credentials?.readSecret(account: "codex.oauth.accessToken")) {
            let claims = Self.identity(token)
            let id = Self.text(credentials?.readSecret(account: "codex.oauth.accountId")) ?? claims.id
            let login = CodexLogin(token: token, accountID: id)
            result.add(login, email: claims.id == id ? claims.email : nil, name: Self.manualName, prefer: true)
            if result.directory.customID == nil { result.directory.customID = login.id }
        }
        return result
    }
}
