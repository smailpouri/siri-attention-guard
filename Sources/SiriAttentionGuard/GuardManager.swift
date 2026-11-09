import Foundation
import AppKit
import ServiceManagement
#if canImport(AttentionGuard)
import AttentionGuard
#endif

/// Manages guard configuration and the login items for the menu bar UI.
///
/// Two modern `SMAppService` registrations make the app self-contained:
/// - `.agent` runs the background guard from the plist inside the app bundle.
/// - `.mainApp` starts the menu bar UI at login.
///
/// A legacy `~/Library/LaunchAgents` plist from older builds is removed on
/// start/stop so macOS never shows two background entries.
@MainActor
class GuardManager: ObservableObject {
    @Published var isRunning = false
    @Published var loginServiceInstalled = false
    @Published var loginServiceStatus = "not registered"
    @Published var menuBarLoginItemInstalled = false
    /// Why the last start failed (from the diagnostic log), shown in the menu.
    @Published var statusDetail: String?
    @Published var targetBundleID: String = defaultTargetID
    @Published var notifyOnHide: Bool = false

    static let knownApps: [(name: String, bundleID: String)] = knownTargets.map {
        ($0.name, $0.bundleID)
    }

    private var agentService: SMAppService {
        SMAppService.agent(plistName: guardAgentPlistName)
    }

    private var mainAppService: SMAppService {
        .mainApp
    }

    init() {
        loadConfig()
        refreshState()
    }

    private func loadConfig() {
        targetBundleID = readConfigTarget()
        notifyOnHide = readConfigNotifyOnHide()
    }

    func saveConfig(_ bundleID: String) {
        let trimmed = bundleID.trimmingCharacters(in: .whitespacesAndNewlines)
        if writeConfigTarget(trimmed) {
            targetBundleID = trimmed
        }
    }

    /// Reads the lock file and the login items to work out what is running.
    func refreshState() {
        isRunning = guardRunningPID() != nil
        if isRunning { statusDetail = nil }

        let agentStatus = agentService.status
        loginServiceStatus = agentStatusDescription(agentStatus)
        loginServiceInstalled = agentStatus == .enabled || agentStatus == .requiresApproval
        menuBarLoginItemInstalled = mainAppService.status == .enabled
    }

    func toggleGuard() {
        if isRunning {
            stopGuard()
        } else {
            startGuard()
        }
    }

    func startGuard() {
        saveConfig(targetBundleID)
        removeLegacyLoginService()

        let service = agentService
        switch service.status {
        case .notRegistered, .notFound:
            do {
                try service.register()
            } catch {
                statusDetail = "login item: \(error.localizedDescription)"
            }
        default:
            break
        }

        if service.status == .requiresApproval {
            // The guard cannot launch until the user allows it in Login Items.
            statusDetail = "allow Siri Attention Guard in Login Items"
            SMAppService.openSystemSettingsLoginItems()
        }

        // launchd starts the service asynchronously; wait for the lock file.
        for _ in 0..<100 {
            if guardRunningPID() != nil { break }
            usleep(100_000)
        }

        // If it never came up, surface why (from the diagnostic log) in the menu.
        if guardRunningPID() == nil {
            statusDetail = failureReason(fromLog: recentLog(lines: 20))
                ?? statusDetail
                ?? "unknown failure (see log)"
        }

        refreshState()
    }

    func stopGuard() {
        let service = agentService
        switch service.status {
        case .enabled, .requiresApproval:
            try? service.unregister()
        default:
            break
        }
        removeLegacyLoginService()

        // A guard may still be running if it was started by `./guard.sh run`
        // or by an older version of this UI.
        if let pid = guardRunningPID(), pid != getpid() {
            kill(pid, SIGTERM)
        }

        for _ in 0..<60 {
            if guardRunningPID() == nil { break }
            usleep(50_000)
        }

        refreshState()
    }

    /// Toggles whether the menu bar UI itself starts at login.
    func toggleMenuBarLoginItem() {
        let service = mainAppService
        switch service.status {
        case .enabled, .requiresApproval:
            try? service.unregister()
        default:
            do {
                try service.register()
            } catch {
                statusDetail = "menu bar login item: \(error.localizedDescription)"
            }
        }

        if service.status == .requiresApproval {
            statusDetail = "allow Siri Attention Guard in Login Items"
            SMAppService.openSystemSettingsLoginItems()
        }

        refreshState()
    }

    /// Toggles per-hide notifications. The guard reads the same config key on
    /// every hide, so no restart is needed.
    func setNotifyOnHide(_ enabled: Bool) {
        if writeConfigNotifyOnHide(enabled) {
            notifyOnHide = enabled
            // Prove it works right away with a test notification.
            if enabled { postNotificationBanner(message: notifyOnHideEnabledMessage) }
        }
    }

    func setTarget(_ bundleID: String) {
        let trimmed = bundleID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        saveConfig(trimmed)
        targetBundleID = trimmed

        // The target is read at process start, so restart the guard to apply it.
        if isRunning {
            stopGuard()
            startGuard()
        }
    }

    var runningPID: Int32? {
        guardRunningPID()
    }

    var targetAppDisplayName: String {
        if let app = NSRunningApplication.runningApplications(withBundleIdentifier: targetBundleID).first {
            return app.localizedName ?? targetBundleID
        }
        if let known = Self.knownApps.first(where: { $0.bundleID == targetBundleID }) {
            return known.name
        }
        return targetBundleID
    }

    // MARK: - Legacy launchd migration

    /// Removes a pre-SMAppService login service so only one background item
    /// (the modern agent) is registered with macOS.
    private func removeLegacyLoginService() {
        let path = guardAgentPath()
        guard FileManager.default.fileExists(atPath: path) else { return }
        runLaunchctl(["bootout", "gui/\(getuid())/\(guardAgentLabel)"])
        try? FileManager.default.removeItem(atPath: path)
    }

    @discardableResult
    private func runLaunchctl(_ arguments: [String]) -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        process.arguments = arguments
        process.standardOutput = Pipe()
        process.standardError = Pipe()
        do {
            try process.run()
            process.waitUntilExit()
            return process.terminationStatus == 0
        } catch {
            return false
        }
    }
}
