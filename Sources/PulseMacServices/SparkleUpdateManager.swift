import AppKit
import Foundation
import Observation
import PulseCore
import Sparkle

public enum UpdateChannel: String, CaseIterable, Identifiable, Sendable {
    case stable
    case beta

    public var id: String { rawValue }
    public var displayName: String {
        switch self {
        case .stable: L("稳定版（Stable）")
        case .beta: L("测试版（Beta）")
        }
    }
    public var summary: String {
        switch self {
        case .stable: L("仅接收正式稳定版本")
        case .beta: L("包含提前体验的 Beta 预发布版本")
        }
    }
}

public enum UpdateCheckInterval: Double, CaseIterable, Identifiable, Sendable {
    case twelveHours = 43_200
    case daily = 86_400
    case threeDays = 259_200
    case weekly = 604_800

    public var id: Double { rawValue }
    public var displayName: String {
        switch self {
        case .twelveHours: L("每 12 小时")
        case .daily: L("每 24 小时（默认）")
        case .threeDays: L("每 3 天")
        case .weekly: L("每周")
        }
    }
}

@MainActor
@Observable
public final class PulseUpdateManager: NSObject, SPUUpdaterDelegate {
    private let defaults: UserDefaults

    public private(set) var isAvailableInCurrentBundle = false
    public private(set) var canCheckForUpdates = false
    public private(set) var isChecking = false
    public private(set) var availableVersion: String?
    public private(set) var availableBuild: String?
    public private(set) var lastUpdateCheckDate: Date?
    public private(set) var lastErrorMessage: String?

    public var checkOnLaunch: Bool {
        didSet { defaults.set(checkOnLaunch, forKey: "updates.checkOnLaunch") }
    }

    public var automaticallyChecksForUpdates: Bool {
        didSet {
            defaults.set(automaticallyChecksForUpdates, forKey: "updates.automaticallyChecks")
            updaterController?.updater.automaticallyChecksForUpdates = automaticallyChecksForUpdates
        }
    }

    public var checkIntervalSeconds: Double {
        didSet {
            defaults.set(checkIntervalSeconds, forKey: "updates.intervalSeconds")
            updaterController?.updater.updateCheckInterval = checkIntervalSeconds
        }
    }

    public var automaticallyDownloadsUpdates: Bool {
        didSet {
            defaults.set(automaticallyDownloadsUpdates, forKey: "updates.automaticallyDownloads")
            updaterController?.updater.automaticallyDownloadsUpdates = automaticallyDownloadsUpdates
        }
    }

    public var channel: UpdateChannel {
        didSet {
            defaults.set(channel.rawValue, forKey: "updates.channel")
            if availableVersion != nil {
                availableVersion = nil
                availableBuild = nil
            }
        }
    }

    @ObservationIgnored
    private var updaterController: SPUStandardUpdaterController?
    @ObservationIgnored
    private var canCheckObservation: NSKeyValueObservation?
    @ObservationIgnored
    private var lastCheckObservation: NSKeyValueObservation?
    @ObservationIgnored
    private var launchCheckPerformed = false
    @ObservationIgnored
    private var updaterStarted = false
    @ObservationIgnored
    private var probeCompletion: ((_ found: Bool, _ version: String?, _ build: String?, _ error: String?) -> Void)?

    public var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0.0"
    }

    public var currentBuild: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "1"
    }

    public var bundleIdentifier: String {
        Bundle.main.bundleIdentifier ?? "com.pulse.menubar"
    }

    public var feedURLString: String {
        if let override = ProcessInfo.processInfo.environment["PULSE_UPDATE_FEED_URL"], !override.isEmpty {
            return override
        }
        return Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") as? String ?? L("未配置")
    }

    public var hasEdDSAPublicKey: Bool {
        guard let key = Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") as? String else { return false }
        return !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !key.contains("REPLACE_ME")
    }

    public init(defaults: UserDefaults = .standard, startingUpdater: Bool = true) {
        self.defaults = defaults
        self.checkOnLaunch = defaults.object(forKey: "updates.checkOnLaunch") as? Bool ?? true
        self.automaticallyChecksForUpdates = defaults.object(forKey: "updates.automaticallyChecks") as? Bool ?? true
        let savedInterval = defaults.double(forKey: "updates.intervalSeconds")
        self.checkIntervalSeconds = savedInterval >= 3600 ? savedInterval : UpdateCheckInterval.daily.rawValue
        self.automaticallyDownloadsUpdates = defaults.object(forKey: "updates.automaticallyDownloads") as? Bool ?? false
        self.channel = UpdateChannel(rawValue: defaults.string(forKey: "updates.channel") ?? "") ?? .stable
        super.init()

        let isAppBundle = Bundle.main.bundleURL.pathExtension == "app" && Bundle.main.bundleIdentifier != nil
        self.isAvailableInCurrentBundle = isAppBundle
        guard isAppBundle else { return }

        let controller = SPUStandardUpdaterController(
            startingUpdater: startingUpdater,
            updaterDelegate: self,
            userDriverDelegate: nil
        )
        self.updaterController = controller
        self.updaterStarted = startingUpdater

        let updater = controller.updater
        updater.automaticallyChecksForUpdates = self.automaticallyChecksForUpdates
        updater.updateCheckInterval = self.checkIntervalSeconds
        updater.automaticallyDownloadsUpdates = self.automaticallyDownloadsUpdates

        self.canCheckForUpdates = updater.canCheckForUpdates
        self.lastUpdateCheckDate = updater.lastUpdateCheckDate

        self.canCheckObservation = updater.observe(\.canCheckForUpdates, options: [.new]) { [weak self] upd, _ in
            Task { @MainActor in
                self?.canCheckForUpdates = upd.canCheckForUpdates
            }
        }
        self.lastCheckObservation = updater.observe(\.lastUpdateCheckDate, options: [.new]) { [weak self] upd, _ in
            Task { @MainActor in
                self?.lastUpdateCheckDate = upd.lastUpdateCheckDate
            }
        }
    }

    public func performLaunchCheckIfNeeded() {
        guard isAvailableInCurrentBundle, checkOnLaunch, !launchCheckPerformed else { return }
        launchCheckPerformed = true
        guard let updater = updaterController?.updater else { return }
        isChecking = true
        lastErrorMessage = nil
        updater.checkForUpdateInformation()
    }

    public func checkForUpdates() {
        guard isAvailableInCurrentBundle, let controller = updaterController else { return }
        isChecking = true
        lastErrorMessage = nil
        NSApp.activate(ignoringOtherApps: true)
        controller.checkForUpdates(nil)
    }

    public func resetSkippedVersions() {
        // Sparkle stores skipped versions under SUSkippedVersion in UserDefaults
        defaults.removeObject(forKey: "SUSkippedVersion")
        if isAvailableInCurrentBundle {
            performBackgroundCheck()
        }
    }

    public func performBackgroundCheck() {
        guard isAvailableInCurrentBundle, let updater = updaterController?.updater else { return }
        isChecking = true
        lastErrorMessage = nil
        updater.checkForUpdateInformation()
    }

    /// Headless probe used by `--verify-sparkle-feed` E2E verification.
    public func probeFeed(
        feedURL: String,
        channel: UpdateChannel,
        completion: @escaping @MainActor (_ found: Bool, _ version: String?, _ build: String?, _ error: String?) -> Void
    ) {
        guard isAvailableInCurrentBundle, let updater = updaterController?.updater else {
            completion(false, nil, nil, L("当前不是 .app 包，无法启动 Sparkle"))
            return
        }
        self.channel = channel
        self.probeCompletion = completion
        self.isChecking = true
        self.lastErrorMessage = nil
        if !updaterStarted {
            do {
                try updater.start()
                updaterStarted = true
            } catch {
                self.isChecking = false
                self.probeCompletion = nil
                completion(false, nil, nil, L("Sparkle 启动失败：\(error.localizedDescription)"))
                return
            }
        }
        updater.checkForUpdateInformation()
    }

    // MARK: - SPUUpdaterDelegate

    nonisolated public func feedURLString(for updater: SPUUpdater) -> String? {
        if let override = ProcessInfo.processInfo.environment["PULSE_UPDATE_FEED_URL"], !override.isEmpty {
            return override
        }
        return Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") as? String
    }

    nonisolated public func allowedChannels(for updater: SPUUpdater) -> Set<String> {
        let raw = UserDefaults.standard.string(forKey: "updates.channel") ?? UpdateChannel.stable.rawValue
        return raw == UpdateChannel.beta.rawValue ? Set(["beta"]) : Set()
    }

    nonisolated public func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
        let version = item.displayVersionString
        let build = item.versionString
        Task { @MainActor in
            self.availableVersion = version
            self.availableBuild = build
            self.isChecking = false
            self.lastErrorMessage = nil
            self.lastUpdateCheckDate = Date()
            if let cb = self.probeCompletion {
                self.probeCompletion = nil
                cb(true, version, build, nil)
            }
        }
    }

    nonisolated public func updaterDidNotFindUpdate(_ updater: SPUUpdater) {
        Task { @MainActor in
            self.availableVersion = nil
            self.availableBuild = nil
            self.isChecking = false
            self.lastErrorMessage = nil
            self.lastUpdateCheckDate = Date()
            if let cb = self.probeCompletion {
                self.probeCompletion = nil
                cb(false, nil, nil, nil)
            }
        }
    }

    nonisolated public func updater(_ updater: SPUUpdater, didAbortWithError error: any Error) {
        let message = error.localizedDescription
        Task { @MainActor in
            self.isChecking = false
            self.lastErrorMessage = message
            if let cb = self.probeCompletion {
                self.probeCompletion = nil
                cb(false, nil, nil, message)
            }
        }
    }
}
