import AppKit
import Foundation
import PulseCore

/// A profile's Chromium lock links the user-data directory to the owning desktop PID.
/// Listen for activation changes instead of polling processes, window titles or session content.
@MainActor
public final class CodexDesktopFocus: NSObject {
    private let source: CodexAccountSource
    private var focusedPID: pid_t?
    private var hasMultipleDesktops = false
    private let changed: @MainActor () -> Void

    public init(source: CodexAccountSource, changed: @escaping @MainActor () -> Void) {
        self.source = source
        self.changed = changed
        super.init()
    }

    public func start() {
        let workspace = NSWorkspace.shared
        for notification in [NSWorkspace.didActivateApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            workspace.notificationCenter.addObserver(self, selector: #selector(activity(_:)), name: notification, object: nil)
        }
        focusedPID = desktopPID()
    }

    public func stop() {
        NSWorkspace.shared.notificationCenter.removeObserver(self)
    }

    private func desktopPID() -> pid_t? {
        let apps = NSRunningApplication.runningApplications(withBundleIdentifier: "com.openai.codex")
            .filter { !$0.isTerminated }
        hasMultipleDesktops = apps.count > 1
        if let active = apps.first(where: \.isActive) { return active.processIdentifier }
        if apps.count == 1 { return apps.first?.processIdentifier }
        // At login a background launch can happen before any activation notification.
        // Only use owner PID and layer from the existing window order, never capture the screen.
        if hasMultipleDesktops,
           let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
             as? [[String: Any]] {
            let running = Set(apps.map(\.processIdentifier))
            for window in windows {
                guard window[kCGWindowLayer as String] as? Int == 0,
                      let owner = window[kCGWindowOwnerPID as String] as? NSNumber else { continue }
                if running.contains(owner.int32Value) { return owner.int32Value }
            }
        }
        return nil
    }

    @objc private func activity(_ notification: Notification) {
        guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
              app.bundleIdentifier == "com.openai.codex" else { return }
        if notification.name == NSWorkspace.didTerminateApplicationNotification {
            guard focusedPID == app.processIdentifier else { return }
            focusedPID = desktopPID()
        } else {
            focusedPID = app.processIdentifier
        }
        changed()
    }

    private func owner(_ folder: URL) -> pid_t? {
        let file = folder.appendingPathComponent("SingletonLock")
        guard let target = try? FileManager.default.destinationOfSymbolicLink(atPath: file.path),
              let part = target.split(separator: "-").last else { return nil }
        return pid_t(part)
    }

    public func focusedAccount(in directory: CodexAccountDirectory) -> String? {
        guard let pid = focusedPID ?? desktopPID() else {
            return hasMultipleDesktops ? directory.recentID : nil
        }
        if owner(source.standardDesktop) == pid { return directory.standardID }
        for account in directory.accounts {
            for uuid in account.desktopProfiles where owner(source.desktopData(uuid)) == pid {
                return account.id
            }
        }
        return nil
    }
}

public extension CodexAccountSource {
    /// Session files are noisy and already have a separate, throttled ingestion stream.
    func watchLogins(changed: @escaping @Sendable () -> Void) -> DirectoryFileWatcher {
        let roots = [standard, alternate, profileRoot, switcher, standardDesktop, customHome].compactMap { $0 }
        let registry = switcher.appendingPathComponent("accounts.json").path
        let profilePrefix = profileRoot.path + "/"
        let watched = Set([standard, alternate, customHome].compactMap { $0?.appendingPathComponent("auth.json").path })
        return DirectoryFileWatcher(directories: roots, debounceSeconds: 0.6, accepts: { path in
            if path == registry || watched.contains(path) || path.hasSuffix("/SingletonLock") { return true }
            guard path.hasPrefix(profilePrefix) else { return false }
            let parts = path.dropFirst(profilePrefix.count).split(separator: "/")
            return parts.count == 1 || (parts.count == 2 && (parts.last == "auth.json" || parts.last == "ai-switcher-profile.json"))
        }, onChange: changed)
    }
}
