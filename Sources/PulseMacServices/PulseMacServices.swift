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
        config.timeoutIntervalForRequest = request.timeoutSeconds
        config.timeoutIntervalForResource = request.timeoutSeconds + 5
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }

        var req = URLRequest(url: request.url)
        req.httpMethod = request.method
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

// MARK: - Bounded Subprocess Runner (agy, muse, zstd)

public struct SystemCommandRunner: CommandRunnerProtocol {
    public init() {}

    public func findExecutable(named name: String, extraDirectories: [String] = []) -> String? {
        let fm = FileManager.default
        let envPaths = (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map(String.init)
        for dir in extraDirectories + envPaths {
            let candidate = URL(fileURLWithPath: dir).appendingPathComponent(name).path
            if fm.isExecutableFile(atPath: candidate) {
                return candidate
            }
        }
        return nil
    }

    public func run(executable: String, arguments: [String], timeoutSeconds: TimeInterval) async throws -> CommandResult {
        try await withCheckedThrowingContinuation { continuation in
            let queue = DispatchQueue(label: "com.pulse.cmd.\(UUID().uuidString)")
            queue.async {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: executable)
                process.arguments = arguments
                let outPipe = Pipe()
                let errPipe = Pipe()
                process.standardOutput = outPipe
                process.standardError = errPipe

                final class State: @unchecked Sendable {
                    var completed = false
                    let lock = NSLock()
                }
                let state = State()
                let timeoutItem = DispatchWorkItem {
                    state.lock.lock()
                    defer { state.lock.unlock() }
                    if !state.completed && process.isRunning {
                        process.terminate()
                    }
                }
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeoutSeconds, execute: timeoutItem)

                do {
                    try process.run()
                    let stdout = outPipe.fileHandleForReading.readDataToEndOfFile()
                    let stderr = errPipe.fileHandleForReading.readDataToEndOfFile()
                    process.waitUntilExit()
                    timeoutItem.cancel()
                    state.lock.lock()
                    state.completed = true
                    state.lock.unlock()
                    continuation.resume(returning: CommandResult(exitCode: process.terminationStatus, stdout: stdout, stderr: stderr))
                } catch {
                    timeoutItem.cancel()
                    continuation.resume(throwing: error)
                }
            }
        }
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

    public init(directories: [URL], debounceSeconds: TimeInterval = 2.0, onChange: @escaping @Sendable () -> Void) {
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
            { _, info, _, _, _, _ in
                guard let info else { return }
                let watcher = Unmanaged<DirectoryFileWatcher>.fromOpaque(info).takeUnretainedValue()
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
    public static var isEnabled: Bool {
        SMAppService.mainApp.status == .enabled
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

public enum NotificationService {
    public static func authorizationStatus() async -> String {
        guard Bundle.main.bundleIdentifier != nil else { return "unavailable" }
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        switch settings.authorizationStatus {
        case .authorized, .provisional: return "已授权"
        case .denied: return "已拒绝"
        case .notDetermined: return "未请求"
        default: return "未知"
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

    public static func deliver(_ alerts: [AlertNotificationPayload]) async {
        guard !alerts.isEmpty, Bundle.main.bundleIdentifier != nil else { return }
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        guard settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional else {
            return
        }
        for alert in alerts {
            let content = UNMutableNotificationContent()
            content.title = alert.title
            content.body = alert.body
            content.sound = .default
            let req = UNNotificationRequest(identifier: alert.id, content: content, trigger: nil)
            try? await center.add(req)
        }
    }
}
