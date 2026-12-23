import AppKit
import CoreServices
import Darwin
import Foundation
import Network
import PulseCore
import Security
import ServiceManagement
import UserNotifications

// MARK: - Keychain Secret Store (macOS only; never writes plaintext secrets to disk)

public struct MacKeychainStore: CredentialStoreProtocol {
    public let service: String

    public init(service: String = "com.pulse.menubar") {
        self.service = service
    }

    public func readSecret(account: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    public func writeSecret(_ value: String, account: String) -> Bool {
        let data = Data(value.utf8)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]
        let updateStatus = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if updateStatus == errSecSuccess { return true }
        var addQuery = query
        addQuery[kSecValueData as String] = data
        addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(addQuery as CFDictionary, nil) == errSecSuccess
    }

    public func deleteSecret(account: String) -> Bool {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        let status = SecItemDelete(query as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound
    }
}

// MARK: - URLSession HTTP Client

public struct URLSessionHTTPClient: HTTPClientProtocol {
    public init() {}

    public func send(_ request: PulseHTTPRequest) async throws -> PulseHTTPResponse {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        config.timeoutIntervalForRequest = request.timeoutSeconds
        config.timeoutIntervalForResource = request.timeoutSeconds + 5
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }

        var req = URLRequest(url: request.url)
        req.httpMethod = request.method
        req.httpBody = request.body
        for (k, v) in request.headers {
            req.setValue(v, forHTTPHeaderField: k)
        }
        let (data, response) = try await session.data(for: req)
        guard let http = response as? HTTPURLResponse else {
            throw URLError(.badServerResponse)
        }
        var headers: [String: String] = [:]
        for (k, v) in http.allHeaderFields {
            headers[String(describing: k)] = String(describing: v)
        }
        return PulseHTTPResponse(statusCode: http.statusCode, headers: headers, body: data)
    }
}

// MARK: - Login Shell Environment Capture

public final class LoginShellEnvironment: @unchecked Sendable {
    public static let shared = LoginShellEnvironment()

    private let lock = NSLock()
    private var captured: [String: String]?

    private static let trackedKeys: Set<String> = [
        "PATH", "CODEX_HOME", "DSH_HOME", "TOKENTRACKER_DSH_HOME",
        "CLAUDE_CONFIG_DIR", "DEEPSEEK_API_KEY", "COMMAND_CODE_API_KEY",
        "TOKENHARBOR_API_KEY", "ZAI_API_KEY", "XDG_CONFIG_HOME", "XDG_DATA_HOME"
    ]

    public func prewarm() {
        _ = allValues()
    }

    public func value(for key: String) -> String? {
        if let v = allValues()[key], !v.isEmpty {
            return v
        }
        let env = ProcessInfo.processInfo.environment[key]
        return env?.isEmpty == false ? env : nil
    }

    public func allValues() -> [String: String] {
        lock.lock()
        if let captured {
            lock.unlock()
            return captured
        }
        lock.unlock()

        let result = Self.captureFromLoginShell()
        lock.lock()
        captured = result
        lock.unlock()
        return result
    }

    private static func captureFromLoginShell() -> [String: String] {
        let shell = ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"
        let begin = "__PULSE_ENV_BEGIN__"
        let end = "__PULSE_ENV_END__"
        let script = "printf '%s' '\(begin)'; env -0; printf '%s' '\(end)'"

        let process = Process()
        process.executableURL = URL(fileURLWithPath: shell)
        process.arguments = ["-ilc", script]
        let outPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = FileHandle.nullDevice

        let timer = DispatchWorkItem {
            if process.isRunning {
                process.terminate()
            }
        }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 3.0, execute: timer)

        guard (try? process.run()) != nil else {
            timer.cancel()
            return [:]
        }
        let data = outPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        timer.cancel()

        guard let bRange = data.range(of: Data(begin.utf8)),
              let eRange = data.range(of: Data(end.utf8), in: bRange.upperBound..<data.endIndex) else {
            return [:]
        }
        let slice = data[bRange.upperBound..<eRange.lowerBound]
        var dict: [String: String] = [:]
        for entry in slice.split(separator: 0) {
            guard let text = String(bytes: entry, encoding: .utf8),
                  let eq = text.firstIndex(of: "=") else { continue }
            let k = String(text[..<eq])
            if trackedKeys.contains(k) {
                dict[k] = String(text[text.index(after: eq)...])
            }
        }
        return dict
    }
}

// MARK: - Bounded Subprocess Runner (deadlock-free stdout/stderr + process-tree timeout kill)

public struct SystemCommandRunner: CommandRunnerProtocol {
    public init() {}

    public func environmentValue(_ key: String) -> String? {
        LoginShellEnvironment.shared.value(for: key)
    }

    public func findExecutable(named name: String, extraDirectories: [String] = []) -> String? {
        let fm = FileManager.default
        let shellPath = LoginShellEnvironment.shared.value(for: "PATH") ?? ProcessInfo.processInfo.environment["PATH"] ?? ""
        let envPaths = shellPath.split(separator: ":").map(String.init)
        let home = fm.homeDirectoryForCurrentUser.path
        let common = ["\(home)/.local/bin", "/opt/homebrew/bin", "/usr/local/bin"]
        for dir in extraDirectories + envPaths + common {
            let candidate = URL(fileURLWithPath: dir).appendingPathComponent(name).path
            if fm.isExecutableFile(atPath: candidate) {
                return candidate
            }
        }
        return nil
    }

    public func readExternalKeychainPassword(service: String, account: String) async -> String? {
        do {
            let result = try await run(
                executable: "/usr/bin/security",
                arguments: ["find-generic-password", "-s", service, "-a", account, "-w"],
                timeoutSeconds: 8
            )
            // 44 = errSecItemNotFound
            guard result.exitCode == 0 else { return nil }
            let raw = String(data: result.stdout, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
            return raw?.isEmpty == false ? raw : nil
        } catch {
            return nil
        }
    }

    public func run(executable: String, arguments: [String], timeoutSeconds: TimeInterval) async throws -> CommandResult {
        try await withCheckedThrowingContinuation { continuation in
            let queue = DispatchQueue(label: "com.pulse.cmd.\(UUID().uuidString)")
            queue.async {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: executable)
                process.arguments = arguments
                process.standardInput = FileHandle.nullDevice
                if arguments == ["usage", "--json"] && URL(fileURLWithPath: executable).lastPathComponent == "agy" {
                    // Read-only CLI in a neutral directory. Never show a browser on a timer.
                    process.currentDirectoryURL = URL(fileURLWithPath: executable).deletingLastPathComponent()
                    var environment = ProcessInfo.processInfo.environment
                    environment["BROWSER"] = "/usr/bin/false"
                    environment["NO_COLOR"] = "1"
                    process.environment = environment
                    process.qualityOfService = .utility
                }
                let outPipe = Pipe()
                let errPipe = Pipe()
                process.standardOutput = outPipe
                process.standardError = errPipe

                final class State: @unchecked Sendable {
                    var completed = false
                    var outData = Data()
                    var errData = Data()
                    let lock = NSLock()
                }
                let state = State()
                let timeoutItem = DispatchWorkItem {
                    state.lock.lock()
                    let shouldKill = !state.completed && process.isRunning
                    state.lock.unlock()
                    if shouldKill {
                        Self.killProcessTree(pid: process.processIdentifier)
                    }
                }
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeoutSeconds, execute: timeoutItem)

                do {
                    try process.run()
                    // Drain stdout and stderr concurrently to eliminate pipe-buffer deadlocks.
                    let group = DispatchGroup()
                    group.enter()
                    DispatchQueue.global(qos: .utility).async {
                        let d = outPipe.fileHandleForReading.readDataToEndOfFile()
                        state.lock.lock(); state.outData = d; state.lock.unlock()
                        group.leave()
                    }
                    group.enter()
                    DispatchQueue.global(qos: .utility).async {
                        let d = errPipe.fileHandleForReading.readDataToEndOfFile()
                        state.lock.lock(); state.errData = d; state.lock.unlock()
                        group.leave()
                    }
                    group.wait()
                    process.waitUntilExit()
                    timeoutItem.cancel()
                    state.lock.lock()
                    state.completed = true
                    let out = state.outData
                    let err = state.errData
                    state.lock.unlock()
                    continuation.resume(returning: CommandResult(exitCode: process.terminationStatus, stdout: out, stderr: err))
                } catch {
                    timeoutItem.cancel()
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private static func killProcessTree(pid: Int32) {
        guard pid > 1 else { return }
        let children = childPIDs(of: pid)
        for child in children {
            killProcessTree(pid: child)
        }
        Darwin.kill(pid, SIGTERM)
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.2) {
            Darwin.kill(pid, SIGKILL)
        }
    }

    private static func childPIDs(of pid: Int32) -> [Int32] {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
        p.arguments = ["-P", "\(pid)"]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return [] }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard let text = String(data: data, encoding: .utf8) else { return [] }
        return text.split(whereSeparator: \.isWhitespace).compactMap { Int32($0) }
    }
}

// MARK: - Memory Pressure Reclaimer

public enum PulseMemoryReclaimer {
    public static func releaseUnusedMemory() {
        malloc_zone_pressure_relief(nil, 0)
    }
}

// MARK: - Streaming Zstandard Decompressor (constant 64 KB buffer; never expands files to disk)

public struct SystemZstdDecompressor: ZstdDecompressing {
    public init() {}

    public func streamChunks(url: URL, onChunk: (UnsafeBufferPointer<UInt8>) -> Void) throws {
        let candidates = ["/opt/homebrew/bin/zstd", "/usr/local/bin/zstd", "/usr/bin/zstd"]
        guard let binary = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else {
            throw CocoaError(.fileNoSuchFile, userInfo: [NSLocalizedDescriptionKey: "未找到 zstd 工具，无法读取 .jsonl.zst 归档日志"])
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: binary)
        process.arguments = ["--decompress", "--stdout", "--quiet", "--", url.path]
        let outPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = FileHandle.nullDevice
        try process.run()

        let readFD = outPipe.fileHandleForReading.fileDescriptor
        var chunkBuf = [UInt8](repeating: 0, count: 65_536)
        chunkBuf.withUnsafeMutableBufferPointer { rawBuf in
            guard let base = rawBuf.baseAddress else { return }
            while true {
                let bytesRead = Darwin.read(readFD, base, 65_536)
                if bytesRead > 0 {
                    onChunk(UnsafeBufferPointer(start: base, count: bytesRead))
                } else if bytesRead == 0 {
                    break
                } else if errno == EINTR {
                    continue
                } else {
                    break
                }
            }
        }
        try? outPipe.fileHandleForReading.close()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw NSError(domain: "SystemZstdDecompressor", code: Int(process.terminationStatus), userInfo: [NSLocalizedDescriptionKey: "zstd 解压失败"])
        }
    }
}

// MARK: - Low-Power Recursive FSEvents File Watcher (near-zero idle CPU)

public final class DirectoryFileWatcher: @unchecked Sendable {
    private var stream: FSEventStreamRef?
    private let queue = DispatchQueue(label: "com.pulse.filewatcher", qos: .utility)
    private let lock = NSLock()
    private var isStopped = false
    fileprivate let onChange: @Sendable () -> Void

    private let accepts: (@Sendable (String) -> Bool)?

    public init(directories: [URL], debounceSeconds: TimeInterval = 2.0,
                accepts: (@Sendable (String) -> Bool)? = nil, onChange: @escaping @Sendable () -> Void) {
        self.accepts = accepts
        self.onChange = onChange
        let existingPaths = directories
            .map(\.path)
            .filter { FileManager.default.fileExists(atPath: $0) }
        guard !existingPaths.isEmpty else { return }

        var context = FSEventStreamContext(
            version: 0,
            info: Unmanaged.passUnretained(self).toOpaque(),
            retain: nil,
            release: nil,
            copyDescription: nil
        )

        let flags = FSEventStreamCreateFlags(
            kFSEventStreamCreateFlagUseCFTypes |
            kFSEventStreamCreateFlagFileEvents |
            kFSEventStreamCreateFlagNoDefer
        )

        guard let created = FSEventStreamCreate(
            kCFAllocatorDefault,
            { _, info, _, eventPaths, _, _ in
                guard let info else { return }
                let watcher = Unmanaged<DirectoryFileWatcher>.fromOpaque(info).takeUnretainedValue()
                if let accepts = watcher.accepts {
                    let paths = Unmanaged<NSArray>.fromOpaque(eventPaths).takeUnretainedValue()
                    guard paths.contains(where: { ($0 as? String).map(accepts) == true }) else { return }
                }
                watcher.onChange()
            },
            &context,
            existingPaths as CFArray,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
            debounceSeconds,
            flags
        ) else { return }

        FSEventStreamSetDispatchQueue(created, queue)
        FSEventStreamStart(created)
        self.stream = created
    }

    public func stop() {
        lock.lock()
        guard !isStopped else {
            lock.unlock()
            return
        }
        isStopped = true
        let ref = stream
        stream = nil
        lock.unlock()

        guard let ref else { return }
        FSEventStreamStop(ref)
        FSEventStreamInvalidate(ref)
        FSEventStreamRelease(ref)
    }

    deinit {
        stop()
    }
}

// MARK: - Sleep/Wake & Network Reachability Monitor

public final class SystemLifecycleMonitor: @unchecked Sendable {
    private let pathMonitor = NWPathMonitor()
    private let queue = DispatchQueue(label: "com.pulse.lifecycle", qos: .utility)
    private var wakeObserver: NSObjectProtocol?
    private var lastOnline: Bool = true
    public var isOnline: Bool { lastOnline }

    private let onWake: @Sendable () -> Void
    private let onNetworkRestored: @Sendable () -> Void
    private let onConnectivityChanged: @Sendable (Bool) -> Void

    public init(
        onWake: @escaping @Sendable () -> Void,
        onNetworkRestored: @escaping @Sendable () -> Void,
        onConnectivityChanged: @escaping @Sendable (Bool) -> Void = { _ in }
    ) {
        self.onWake = onWake
        self.onNetworkRestored = onNetworkRestored
        self.onConnectivityChanged = onConnectivityChanged
    }

    public func start() {
        pathMonitor.pathUpdateHandler = { [weak self] path in
            guard let self else { return }
            let nowOnline = path.status == .satisfied
            let restored = !self.lastOnline && nowOnline
            self.lastOnline = nowOnline
            self.onConnectivityChanged(nowOnline)
            if restored {
                self.onNetworkRestored()
            }
        }
        pathMonitor.start(queue: queue)

        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.onWake()
        }
    }

    public func stop() {
        pathMonitor.cancel()
        if let wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver)
            self.wakeObserver = nil
        }
    }

    deinit {
        stop()
    }
}

// MARK: - Launch at Login (SMAppService.mainApp)

public enum LaunchAtLoginService {
    public static var status: SMAppService.Status {
        SMAppService.mainApp.status
    }

    public static var isEnabled: Bool {
        SMAppService.mainApp.status == .enabled
    }

    public static var requiresApproval: Bool {
        SMAppService.mainApp.status == .requiresApproval
    }

    public static func setEnabled(_ enabled: Bool) throws {
        if enabled {
            if SMAppService.mainApp.status != .enabled {
                try SMAppService.mainApp.register()
            }
        } else {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            }
        }
    }
}

// MARK: - Native Notifications (UNUserNotificationCenter)

public enum NotificationPermission: Sendable {
    case allowed, denied, notAsked, unknown
    public var title: String {
        switch self {
        case .allowed: L("已授权")
        case .denied: L("已拒绝")
        case .notAsked: L("未请求")
        case .unknown: L("未知")
        }
    }
}

public enum NotificationService {
    public static func permission() async -> NotificationPermission {
        guard Bundle.main.bundleIdentifier != nil else { return .unknown }
        switch await UNUserNotificationCenter.current().notificationSettings().authorizationStatus {
        case .authorized, .provisional: return .allowed
        case .denied: return .denied
        case .notDetermined: return .notAsked
        default: return .unknown
        }
    }

    public static func requestPermissionIfNeeded() async -> Bool {
        guard Bundle.main.bundleIdentifier != nil else { return false }
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        if settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional {
            return true
        }
        guard settings.authorizationStatus == .notDetermined else { return false }
        return (try? await center.requestAuthorization(options: [.alert, .sound])) ?? false
    }

    /// True when macOS accepted every notification.
    @discardableResult
    public static func deliver(_ alerts: [AlertNotificationPayload]) async -> Bool {
        guard !alerts.isEmpty, await permission() == .allowed else { return false }
        var accepted = true
        for alert in alerts {
            let content = UNMutableNotificationContent()
            content.title = alert.title
            content.body = alert.body
            content.sound = .default
            content.userInfo = ["kind": alert.kind, "provider": alert.provider.rawValue]
            do { try await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: alert.id, content: content, trigger: nil)) }
            catch { accepted = false }
        }
        return accepted
    }
}

/// Shows notifications while Pulse is in front, and opens the matching page when one is clicked.
public final class NotificationClicks: NSObject, UNUserNotificationCenterDelegate {
    private let open: @MainActor @Sendable (_ kind: String, _ provider: ProviderID?) -> Void

    public init(open: @escaping @MainActor @Sendable (_ kind: String, _ provider: ProviderID?) -> Void) {
        self.open = open
        super.init()
        if Bundle.main.bundleIdentifier != nil { UNUserNotificationCenter.current().delegate = self }
    }

    public func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }

    public func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let info = response.notification.request.content.userInfo
        await open(info["kind"] as? String ?? "", (info["provider"] as? String).flatMap(ProviderID.init(rawValue:)))
    }
}
