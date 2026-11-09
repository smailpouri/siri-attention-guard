import AppKit
import ApplicationServices
import CoreGraphics
import Darwin
import Foundation
import ServiceManagement
import os

/// Bundle identifier for the app we guard from Siri Beta context requests.
/// Default: MacParakeet. Can be overridden via guard.conf config file.
public nonisolated let defaultTargetID = "com.macparakeet.MacParakeet"

/// Bundle identifier for the macOS Siri beta app.
public nonisolated let siriID = "com.apple.campo"

/// What owns the pixels under a mouse-down. Only Siri-owned targets justify
/// hiding the guarded app; a click anywhere else must pass through untouched.
public enum ClickTarget: String, Equatable, Sendable {
    case siriAccessibility = "siri-accessibility"
    case siriWindow = "siri-window-geometry"
    case dock
    case targetWindow = "target-window"
    case otherWindow = "other-window"
    case unknown

    public var isSiri: Bool {
        self == .siriAccessibility || self == .siriWindow
    }
}

/// Pure classification from the Accessibility element PID and the topmost
/// window PID under the cursor. Accessibility wins because it also knows about
/// menu bar extras and other non-window UI.
public nonisolated func classifyClickTarget(accessibilityPID: pid_t?,
                                            siriPID: pid_t,
                                            targetPID: pid_t?,
                                            dockPID: pid_t?,
                                            windowPID: pid_t?) -> ClickTarget {
    if accessibilityPID == siriPID { return .siriAccessibility }
    if let dockPID, accessibilityPID == dockPID { return .dock }
    guard let windowPID else { return .unknown }
    if windowPID == siriPID { return .siriWindow }
    if let dockPID, windowPID == dockPID { return .dock }
    if let targetPID, windowPID == targetPID { return .targetWindow }
    return .otherWindow
}

/// True when the Accessibility hit test can be skipped for a click.
///
/// A click inside the frontmost app's own normal window cannot reach Siri, so
/// the expensive hit test is not needed. Everything else (Siri's own windows,
/// the guarded app's overlay, menu bar items, background windows, or no window
/// at all) still needs it.
public nonisolated func skipAccessibilityHitTest(windowLayer: Int?,
                                                 windowPID: pid_t?,
                                                 frontmostPID: pid_t?,
                                                 targetPID: pid_t?,
                                                 siriPID: pid_t) -> Bool {
    guard let layer = windowLayer, layer == 0, let pid = windowPID else { return false }
    guard let frontmostPID, pid == frontmostPID else { return false }
    if pid == siriPID { return false }
    if let targetPID, pid == targetPID { return false }
    return true
}

/// The only inputs that justify hiding the guarded app.
public enum InputTrigger: String, Equatable, Sendable {
    case siriClick = "siri-click"
    case siriReturn = "siri-return"
}

public nonisolated func inputTrigger(type: CGEventType,
                                     keycode: Int64?,
                                     frontmostBundleID: String?,
                                     clickTarget: ClickTarget) -> InputTrigger? {
    switch type {
    case .leftMouseDown:
        return clickTarget.isSiri ? .siriClick : nil
    case .keyDown:
        guard keycode == 36 || keycode == 76 else { return nil }
        return frontmostBundleID == siriID ? .siriReturn : nil
    default:
        return nil
    }
}

/// While a temporary hide is active, any known non-Siri input restores the
/// guarded app before it is delivered. An unknown mouse target keeps the lease
/// so a slow Accessibility lookup cannot flash the app back on screen.
public nonisolated func shouldRestoreBeforeInput(hasLease: Bool,
                                                 trigger: InputTrigger?,
                                                 unknownMouse: Bool) -> Bool {
    hasLease && trigger == nil && !unknownMouse
}

/// A selectable guard target shown in the menu bar UI.
public struct GuardTarget: Equatable, Sendable {
    public let name: String
    public let bundleID: String
}

/// Known apps the user can pick from in the UI. Only ONE target is guarded
/// at a time, so there is no conflict handling between apps. Only locally
/// verified bundle IDs belong here.
public nonisolated let knownTargets: [GuardTarget] = [
    GuardTarget(name: "MacParakeet", bundleID: "com.macparakeet.MacParakeet"),
]

/// True when launchd started us from the SMAppService agent plist. The plist
/// cannot carry ProgramArguments, so it selects guard mode with an env var.
private let agentLaunch = ProcessInfo.processInfo.environment["SIRI_GUARD_AGENT"] == "1"

/// Mode passed via command line: --run, --observe, or --status
private let mode = CommandLine.arguments.dropFirst().first ?? (agentLaunch ? "--run" : "--observe")
private let forceMode = CommandLine.arguments.contains("--force") || ProcessInfo.processInfo.environment["SIRI_GUARD_FORCE"] == "1"
/// Suppresses the "ready" confirmation dialog (used by the menu bar UI, which
/// already shows its own status). Missing-permission guidance is still shown.
private let quietMode = agentLaunch || CommandLine.arguments.contains("--quiet")

/// Path to the config file that specifies which app to guard.
public nonisolated let guardConfigPath = NSTemporaryDirectory() + "siri-attention-guard-\(getuid()).conf"

/// Path to the lock file used to prevent duplicate guard instances.
public nonisolated let guardLockPath = NSTemporaryDirectory() + "attention-siri-guard-\(getuid()).lock"

private let configPath = guardConfigPath
private let lockPath = guardLockPath
private let healthPath = NSTemporaryDirectory() + "attention-siri-guard-\(getuid()).health.json"

/// Reads the configured target bundle ID, falling back to the default.
public nonisolated func readConfigTarget(at path: String = guardConfigPath) -> String {
    if let json = readConfigJSON(at: path),
       let id = json["targetBundleID"] as? String, !id.isEmpty {
        return id
    }
    return defaultTargetID
}

/// Writes the target bundle ID to the config file. Returns true on success.
/// Other keys (for example `notifyOnHide`) are preserved.
public nonisolated func writeConfigTarget(_ bundleID: String, at path: String = guardConfigPath) -> Bool {
    let trimmed = bundleID.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return false }
    return updateConfigJSON(at: path) { $0["targetBundleID"] = trimmed }
}

/// Config key for the optional "notify when something is hidden" feature.
public nonisolated let notifyOnHideConfigKey = "notifyOnHide"

/// Whether the guard should post a notification each time it hides the target.
/// Off by default.
public nonisolated func readConfigNotifyOnHide(at path: String = guardConfigPath) -> Bool {
    readConfigJSON(at: path)?[notifyOnHideConfigKey] as? Bool ?? false
}

/// Sets `notifyOnHide`. Other keys are preserved. Returns true on success.
public nonisolated func writeConfigNotifyOnHide(_ enabled: Bool, at path: String = guardConfigPath) -> Bool {
    updateConfigJSON(at: path) { $0[notifyOnHideConfigKey] = enabled }
}

private nonisolated func readConfigJSON(at path: String) -> [String: Any]? {
    guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
          let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
    return json
}

private nonisolated func updateConfigJSON(at path: String, mutate: (inout [String: Any]) -> Void) -> Bool {
    var json = readConfigJSON(at: path) ?? [:]
    mutate(&json)
    guard let data = try? JSONSerialization.data(withJSONObject: json) else { return false }
    do {
        try data.write(to: URL(fileURLWithPath: path))
        return true
    } catch {
        return false
    }
}

/// Returns the PID of a running guard instance from the lock file, or nil.
public nonisolated func guardRunningPID() -> Int32? {
    guard let text = try? String(contentsOfFile: guardLockPath, encoding: .utf8),
          let pid = Int32(text.trimmingCharacters(in: .whitespacesAndNewlines)),
          pid > 1 else {
        return nil
    }
    // kill(pid, 0) returns 0 when the process exists.
    return kill(pid, 0) == 0 ? pid : nil
}

/// Single-instance lock for the menu bar UI. The guard and the UI share one
/// executable, so a PID file is not enough to tell them apart.
public nonisolated let guardUILockPath = NSTemporaryDirectory() + "siri-attention-guard-ui-\(getuid()).lock"

/// True when another process holds the menu bar UI lock.
public nonisolated func menuBarUIRunning() -> Bool {
    let fd = open(guardUILockPath, O_RDWR | O_CREAT, 0o644)
    if fd < 0 { return false }
    defer { close(fd) }
    if flock(fd, LOCK_EX | LOCK_NB) == 0 {
        flock(fd, LOCK_UN)
        return false
    }
    return true
}

/// Acquires the menu bar UI lock. Returns the open descriptor (keep it for the
/// process lifetime) or nil when another UI instance already holds it.
public nonisolated func acquireMenuBarUILock() -> Int32? {
    let fd = open(guardUILockPath, O_RDWR | O_CREAT, 0o644)
    if fd < 0 { return nil }
    if flock(fd, LOCK_EX | LOCK_NB) != 0 {
        close(fd)
        return nil
    }
    ftruncate(fd, 0)
    let text = "\(getpid())\n"
    _ = text.withCString { write(fd, $0, strlen($0)) }
    return fd
}

/// Opens a separate menu bar UI instance. `createsNewApplicationInstance` is
/// required because the running guard is the same bundle and would otherwise
/// just receive the open event instead of showing the UI.
public nonisolated func openMenuBarUI() {
    let configuration = NSWorkspace.OpenConfiguration()
    configuration.createsNewApplicationInstance = true
    // The guard runs with SIRI_GUARD_AGENT=1 and child processes inherit the
    // environment. Strip it so the new instance starts in menu bar UI mode,
    // and mark it explicitly so an inherited environment cannot flip it back.
    var environment = ProcessInfo.processInfo.environment
    environment.removeValue(forKey: "SIRI_GUARD_AGENT")
    environment["SIRI_GUARD_UI"] = "1"
    configuration.environment = environment
    NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: configuration) { _, error in
        if let error {
            log("menu bar launch failed: \(error.localizedDescription)")
        }
    }
}

/// The guard is an accessory app with no windows. When the user double-clicks
/// the app, macOS sends a reopen event here; show the menu bar UI.
final class GuardAppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !menuBarUIRunning() {
            openMenuBarUI()
        }
        return true
    }
}

/// Label of the launchd login service that keeps the guard running.
public nonisolated let guardAgentLabel = "com.github.siri-attention-guard"

/// Modern (SMAppService) registration: the agent plist ships inside the app
/// bundle at Contents/Library/LaunchAgents and points at the executable with a
/// BundleProgram path relative to the bundle.
public nonisolated let guardAgentPlistName = "com.github.siri-attention-guard.plist"
public nonisolated let bundleAgentPlistRelativePath = "Contents/Library/LaunchAgents/" + guardAgentPlistName
/// The guard runs the same executable as the menu bar app, so the app's TCC
/// grants apply to the background process. Double-clicking the app while the
/// guard is running is handled by the guard's reopen handler, which opens the
/// menu bar UI as a separate instance.
public nonisolated let bundleProgramRelativePath = "Contents/MacOS/SiriAttentionGuard"

/// Human-readable SMAppService status, used by the CLI and the menu bar UI.
public nonisolated func agentStatusDescription(_ status: SMAppService.Status) -> String {
    switch status {
    case .enabled: return "enabled"
    case .requiresApproval: return "requires approval"
    case .notRegistered: return "not registered"
    case .notFound: return "not found"
    @unknown default: return "unknown"
    }
}

/// Path of the LaunchAgent plist for the guard login service.
public nonisolated func guardAgentPath() -> String {
    NSHomeDirectory() + "/Library/LaunchAgents/" + guardAgentLabel + ".plist"
}

/// Path of the guard's diagnostic log. Lives in ~/Library/Logs so it stays
/// writable and stable no matter where the app bundle is installed.
public nonisolated let guardLogPath = NSHomeDirectory() + "/Library/Logs/siri-attention-guard.log"

/// Unified-logging handle. The file log is what the menu bar UI reads; the
/// same events also go to the system log for `log show` and Console.
private let guardLogger = Logger(subsystem: "com.github.siri-attention-guard", category: "guard")

/// Serializes appends so concurrent tap/main-thread logging cannot interleave.
private let guardLogQueue = DispatchQueue(label: "com.github.siri-attention-guard.log")

/// Distinct exit code for "event tap could not be created" so the front-end
/// can report a launchd/permissions problem instead of a plain stop.
public nonisolated let eventTapFailureExitCode: Int32 = 65

/// Bound on event tap creation retries before the guard gives up and exits.
/// With KeepAlive the guard is respawned forever otherwise.
public nonisolated let eventTapRetryLimit = 5

/// Exponential backoff (1 s, 2 s, 4 s, … capped at 8 s) for event tap retries.
public nonisolated func eventTapRetryDelay(attempt: Int) -> Double {
    min(pow(2.0, Double(max(1, attempt) - 1)), 8.0)
}

/// Which event tap domain the guard listens on. Diagnostic override via the
/// SIRI_GUARD_TAP_DOMAIN environment variable; defaults to the HID tap.
public enum TapDomain: Equatable {
    case hid
    case session
}

public nonisolated func tapDomain(override: String?) -> TapDomain {
    override == "session" ? .session : .hid
}

/// Where in the event pipeline the tap inserts (diagnostic override via
/// SIRI_GUARD_TAP_PLACE; some macOS releases refuse head-insert from
/// launchd-spawned processes).
public enum TapPlace: Equatable {
    case head
    case tail
}

public nonisolated func tapPlace(override: String?) -> TapPlace {
    override == "tail" ? .tail : .head
}

/// Diagnostic gate: when SIRI_GUARD_LISTEN_REQUEST=1, the guard calls
/// CGRequestListenEventAccess() before tapCreate so TCC attributes the grant
/// for this process instead of relying on preflight.
public nonisolated func shouldRequestListenAccess(_ envValue: String?) -> Bool {
    envValue == "1"
}

/// One-line summary of the system event tap state for failure diagnostics.
public nonisolated func eventTapSystemSummary() -> String {
    var count: UInt32 = 0
    guard CGGetEventTapList(0, nil, &count) == .success, count > 0 else {
        return "system-taps=unknown"
    }
    var taps = [CGEventTapInformation](repeating: CGEventTapInformation(), count: Int(count))
    guard CGGetEventTapList(count, &taps, &count) == .success else {
        return "system-taps=unknown"
    }
    return "system-taps=\(count)"
}

/// Human-readable reason for the latest guard failure found in the log, used
/// by the menu bar status line. Nil when the log shows no known failure.
public nonisolated func failureReason(fromLog text: String) -> String? {
    if text.contains("failed to create event tap") {
        return "event tap unavailable"
    }
    if text.contains("Permissions missing") {
        return "permissions missing"
    }
    if text.contains("another guard instance is running") {
        return "another guard instance running"
    }
    return nil
}

/// Polls `check` with exponential backoff until it returns an empty list, so
/// the user has time to grant permissions in System Settings. The guard stays
/// alive while waiting instead of exiting (exiting made launchd KeepAlive
/// respawn endlessly, re-prompting faster than any human could authorize).
/// Shows the guidance exactly once via `onFirstMissing`. Returns true when
/// granted, false only after `maxPolls` attempts.
public nonisolated func waitForPermissions(check: () -> [String],
                                           sleep: (Double) -> Void,
                                           onFirstMissing: ([String]) -> Void,
                                           maxPolls: Int) -> Bool {
    var attempt = 0
    var shownMissing = false
    while attempt < maxPolls {
        let missing = check()
        if missing.isEmpty { return true }
        if !shownMissing {
            shownMissing = true
            onFirstMissing(missing)
        }
        attempt += 1
        if attempt < maxPolls {
            sleep(eventTapRetryDelay(attempt: attempt))
        }
    }
    return false
}

/// How many backoff polls the guard waits before replacing its own process
/// image so macOS re-evaluates a fresh TCC grant: a process that started
/// before the grant never sees it (macOS shows "quit and reopen to apply").
public nonisolated let permissionWaitPollsPerCycle = 5

/// Environment marker set by the guard's self-restart so the restarted
/// process does not repeat the "missing permissions" guidance.
public nonisolated let permissionRestartEnvKey = "SIRI_GUARD_ALREADY_PROMPTED"

public nonisolated func shouldShowMissingGuidance(_ alreadyPrompted: String?) -> Bool {
    alreadyPrompted != "1"
}

/// Permissions required by the guard. An active event tap (`.defaultTap`)
/// needs Accessibility; Input Monitoring alone only allows a listen-only tap.
/// Missing Accessibility makes `tapCreate` fail while preflight for the other
/// two permissions still reports "granted".
public nonisolated func missingPermissions(accessibility: Bool,
                                           screenRecording: Bool,
                                           inputMonitoring: Bool) -> [String] {
    var missing: [String] = []
    if !accessibility { missing.append("Accessibility") }
    if !inputMonitoring { missing.append("Input Monitoring") }
    if !screenRecording { missing.append("Screen Recording") }
    return missing
}

/// Only prompt (and register the app in the Accessibility list) for an
/// interactive start; quiet launchd starts stay silent.
public nonisolated func shouldPromptForAccessibility(_ missing: [String], quietMode: Bool) -> Bool {
    !quietMode && missing.contains("Accessibility")
}

public nonisolated func permissionSettingsURL(_ permission: String) -> String? {
    switch permission {
    case "Accessibility":
        return "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
    case "Input Monitoring":
        return "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent"
    case "Screen Recording":
        return "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"
    default:
        return nil
    }
}

/// AppleScript that posts a notification banner (not a modal dialog) with
/// `title` and `message`. Quotes are escaped so arbitrary text stays inside
/// the string literal.
public nonisolated func osascriptNotificationScript(message: String, title: String) -> String {
    func escaped(_ text: String) -> String { text.replacingOccurrences(of: "\"", with: "\\\"") }
    return "display notification \"\(escaped(message))\" with title \"\(escaped(title))\""
}

/// Title used for per-hide notifications.
public nonisolated let hideNotificationTitle = "Siri Attention Guard"

/// Body of the per-hide notification, e.g. "Hid MacParakeet".
public nonisolated func hideNotificationMessage(appName: String) -> String { "Hid \(appName)" }

/// Message shown when the user turns notifications on, to prove it works.
public nonisolated let notifyOnHideEnabledMessage = "Notifications on"

/// Posts a notification banner via osascript. `runner` is injectable so tests
/// can capture the script. With no runner it launches osascript without
/// waiting, on the caller's context.
public nonisolated func postNotificationBanner(message: String,
                                               title: String = hideNotificationTitle,
                                               runner: ((String) -> Void)? = nil) {
    let script = osascriptNotificationScript(message: message, title: title)
    if let runner {
        runner(script)
        return
    }
    let proc = Process()
    proc.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
    proc.arguments = ["-e", script]
    try? proc.run()
}

/// Whether to post a per-hide notification. Only a fresh hide counts; a lease
/// renewal or a skipped hide does not.
public nonisolated func shouldNotifyOnHide(enabled: Bool, freshHide: Bool) -> Bool {
    enabled && freshHide
}

/// AppleScript that shows a dialog with `title` and `message`. Quotes are
/// escaped so arbitrary text stays inside the string literal.
public nonisolated func osascriptDialogScript(title: String, message: String) -> String {
    let safeTitle = title.replacingOccurrences(of: "\"", with: "\\\"")
    let safeMessage = message.replacingOccurrences(of: "\"", with: "\\\"")
    return "display dialog \"\(safeTitle)\n\n\(safeMessage)\" buttons {\"OK\"} default button 1 with icon caution"
}

/// Trailing lines of the diagnostic log at `path` (default: guardLogPath).
public nonisolated func recentLog(lines: Int, from path: String = guardLogPath) -> String {
    let text = (try? String(contentsOfFile: path, encoding: .utf8)) ?? ""
    return text.split(separator: "\n", omittingEmptySubsequences: false)
        .suffix(lines)
        .joined(separator: "\n")
}

/// LaunchAgent plist for this process. Printed via `--print-agent-plist` so
/// guard-control.py and the menu bar UI write exactly the same plist from this
/// one generator.
public nonisolated func agentPlistXMLForCurrentProcess(executablePath: String) -> String {
    guardAgentPlistXML(executablePath: executablePath)
}

private func plistEscape(_ value: String) -> String {
    var out = ""
    for character in value {
        switch character {
        case "&": out += "&amp;"
        case "<": out += "&lt;"
        case ">": out += "&gt;"
        default: out.append(character)
        }
    }
    return out
}

/// XML plist for the guard login service. Mirrors what guard-control.py writes,
/// with --quiet so the menu bar UI does not get a "Ready" dialog on every start.
/// The guard writes its own log, so no per-user path is baked into the plist.
public nonisolated func guardAgentPlistXML(executablePath: String) -> String {
    """
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>Label</key>
	<string>\(plistEscape(guardAgentLabel))</string>
	<key>ProgramArguments</key>
	<array>
		<string>\(plistEscape(executablePath))</string>
		<string>--run</string>
		<string>--quiet</string>
	</array>
	<key>RunAtLoad</key>
	<true/>
	<key>KeepAlive</key>
	<true/>
	<key>ThrottleInterval</key>
	<integer>10</integer>
	<key>ProcessType</key>
	<string>Interactive</string>
</dict>
</plist>
"""
}

/// LaunchAgent plist for SMAppService.agent(plistName:). SMAppService requires
/// the plist inside the app bundle and a BundleProgram path relative to it.
/// This plist is written at build time and shipped to other machines, so it
/// must not contain absolute paths such as the builder's home directory.
public nonisolated func guardAgentPlistXML(bundleProgram: String) -> String {
    """
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>Label</key>
	<string>\(plistEscape(guardAgentLabel))</string>
	<key>BundleProgram</key>
	<string>\(plistEscape(bundleProgram))</string>
	<key>EnvironmentVariables</key>
	<dict>
		<key>SIRI_GUARD_AGENT</key>
		<string>1</string>
	</dict>
	<key>RunAtLoad</key>
	<true/>
	<key>KeepAlive</key>
	<true/>
	<key>ThrottleInterval</key>
	<integer>10</integer>
	<key>ProcessType</key>
	<string>Interactive</string>
</dict>
</plist>
"""
}

/// The bundle ID of the app to guard, loaded from config or default.
public nonisolated let targetID: String = {
    let url = URL(fileURLWithPath: configPath)
    if let data = try? Data(contentsOf: url),
       let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
       let id = json["targetBundleID"] as? String, !id.isEmpty {
        return id
    }
    return defaultTargetID
}()

private func log(_ message: String) {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    let line = "\(formatter.string(from: Date())) \(message)"
    print(line)
    fflush(stdout)
    guardLogger.notice("\(message, privacy: .public)")
    appendLogLine(line)
}

/// Appends one line to the diagnostic log, creating the directory and file on
/// first use. The LaunchAgent plist shipped inside the app bundle cannot name a
/// per-user path (it is generated at build time and sealed by the signature),
/// so the guard writes the log itself instead of relying on launchd's
/// StandardOutPath redirection.
public nonisolated func appendLogLine(_ line: String, to path: String = guardLogPath) {
    guard let data = "\(line)\n".data(using: .utf8) else { return }
    let url = URL(fileURLWithPath: path)
    guardLogQueue.sync {
        let directory = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true
        )
        guard let handle = try? FileHandle(forWritingTo: url) else {
            // First write: let Foundation create the file.
            try? data.write(to: url, options: .atomic)
            return
        }
        defer { try? handle.close() }
        do {
            try handle.seekToEnd()
            try handle.write(contentsOf: data)
        } catch {
            // Logging must never take the guard down.
        }
    }
}

public struct WindowState {
    public var hub = false
    public var status = false
    /// True when the app has an ordinary on-screen window (normal, floating,
    /// or overlay). Menu bar extras and Dock-level windows are excluded because
    /// they stay visible when the app itself is hidden.
    public var anyWindow = false
    /// True when the window server shared window names. Without Screen
    /// Recording the names are withheld, so the guard cannot tell an open
    /// main window from a floating overlay and must not guess.
    public var titlesAvailable = false
}

/// Decides whether the target must be hidden before forwarding Siri input.
///
/// Only the floating overlay is hidden, and only while the app's main window
/// is closed. A window the user opened stays visible, and without readable
/// window titles the guard cannot tell the two apart, so it does nothing.
public nonisolated func shouldHideForSiriInput(_ state: WindowState) -> Bool {
    guard state.titlesAvailable else { return false }
    return state.status && !state.hub
}

/// Inspects windows owned by `pid` and reports whether the target app's hub and/or
/// status (overlay) window are present.
///
/// MacParakeet exposes a single floating overlay window (empty title, layer 3)
/// rather than a separate layer-0 hub window like Wispr Flow does.
public func windows(pid: pid_t) -> WindowState {
    let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
        as? [[String: Any]] ?? []
    return windowsFromRows(info, pid: pid)
}

/// Internal helper used by tests to evaluate window rows without querying the window server.
internal func windowsFromRows(_ rows: [[String: Any]], pid: pid_t) -> WindowState {
    var result = WindowState()
    for row in rows where (row[kCGWindowOwnerPID as String] as? Int) == Int(pid) {
        let nameValue = row[kCGWindowName as String]
        if nameValue != nil { result.titlesAvailable = true }
        let title = nameValue as? String ?? ""
        let layer = row[kCGWindowLayer as String] as? Int ?? -1
        if !title.isEmpty, layer == 0 { result.hub = true }
        if title.isEmpty, layer == 3 { result.status = true }
        if layer >= 0, layer < 20 { result.anyWindow = true }
    }
    return result
}

public final class PreinputGuard {
    public init() {}
    public var tap: CFMachPort?
    public var tapSource: CFRunLoopSource?
    public var guardedApp: NSRunningApplication?
    public var leasePID: pid_t?
    public var deadline: TimeInterval = 0
    public var latestTrigger: TimeInterval = 0
    public var restoreTimer: Timer?
    public var signals: [DispatchSourceSignal] = []
    public var lockFD: Int32 = -1
    public var stopping = false
    public var pendingRestore: String?
    public var restoreAttempts = 0
    public var nextRestore: TimeInterval = 0
    public var callbackCount: UInt64 = 0
    public var callbackTotalNS: UInt64 = 0
    public var callbackMaximumNS: UInt64 = 0
    public var healthTimer: Timer?
    public let healthQueue = DispatchQueue(label: "attention-siri-guard.health")
    let notificationQueue = DispatchQueue(label: "attention-siri-guard.notify")
    public let system = AXUIElementCreateSystemWide()

    public func start() {
        guard ["--run", "--observe", "--status"].contains(mode) || forceMode else {
            fputs("Usage: SiriAttentionGuard [--observe|--run|--status] [--force]\n", stderr); exit(64)
        }
        let ax = AXIsProcessTrusted(), screen = CGPreflightScreenCaptureAccess(), input = CGPreflightListenEventAccess()
        if mode == "--status" {
            log("accessibility=\(ax) screen-recording=\(screen) input-monitoring=\(input)")
            if let app = NSRunningApplication.runningApplications(withBundleIdentifier: targetID).first {
                let state = windows(pid: app.processIdentifier)
                log("guarded-app=\(app.processIdentifier) hidden=\(app.isHidden) Hub=\(state.hub) Status=\(state.status)")
            }
            if let text = try? String(contentsOfFile: lockPath, encoding: .utf8),
               let owner = Int32(text.trimmingCharacters(in: .whitespacesAndNewlines)) {
                var count: UInt32 = 0
                if CGGetEventTapList(0, nil, &count) == .success, count > 0 {
                    var taps = [CGEventTapInformation](repeating: CGEventTapInformation(), count: Int(count))
                    if CGGetEventTapList(count, &taps, &count) == .success {
                        for item in taps.prefix(Int(count)) where item.tappingProcess == owner {
                            log("guard-pid=\(owner) tap-enabled=\(item.enabled) average-latency-us=\(Int(item.avgUsecLatency)) maximum-latency-us=\(Int(item.maxUsecLatency))")
                        }
                    }
                }
                if let data = try? Data(contentsOf: URL(fileURLWithPath: healthPath)),
                   let state = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                   (state["pid"] as? Int) == Int(owner),
                   let updated = state["updated"] as? Double {
                    let age = ProcessInfo.processInfo.systemUptime - updated
                    log("guard-health pid=\(owner) age-s=\(Int(age)) callbacks=\(state["callbacks"] ?? 0) callback-average-ms=\(state["callbackAverageMs"] ?? 0) callback-max-ms=\(state["callbackMaxMs"] ?? 0)")
                }
            }
            exit(0)
        }

        // Take the instance lock first, so `start`/the menu can see the guard
        // as running while it waits for permissions to be granted.
        lockFD = open(lockPath, O_RDWR | O_CREAT, 0o644)
        if lockFD < 0 {
            log("ERROR: could not create lock file \(lockPath)"); exit(1)
        }
        if flock(lockFD, LOCK_EX | LOCK_NB) != 0 {
            if let text = try? String(contentsOfFile: lockPath, encoding: .utf8) {
                log("ERROR: another guard instance is running (lock owner wrote \(text.trimmingCharacters(in: .whitespacesAndNewlines)))")
            }
            exit(1)
        }
        try? "\(getpid())".write(toFile: lockPath, atomically: true, encoding: .utf8)

        for sig in [SIGTERM, SIGINT, SIGHUP] {
            let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            source.setEventHandler { [weak self] in
                self?.stop()
            }
            source.resume()
            signals.append(source)
        }

        if !forceMode {
            waitForPermissionsAndConfirm()
        }

        // Create the tap slightly after NSApplication is fully engaged: under
        // macOS 26+/27 attribution, tap creation may only succeed from inside
        // a live application run loop rather than right at process start.
        Timer.scheduledTimer(withTimeInterval: 0.1, repeats: false) { [weak self] _ in
            self?.installTapAndRun()
        }
        NSApplication.shared.delegate = GuardAppDelegate()
        NSApplication.shared.run()
    }

    private func installTapAndRun() {
        // Bound Accessibility queries so a slow app cannot stall the event tap.
        AXUIElementSetMessagingTimeout(system, 0.025)
        var tap: CFMachPort?
        var attempt = 0
        let domain = tapDomain(override: ProcessInfo.processInfo.environment["SIRI_GUARD_TAP_DOMAIN"])
        let tapLocation: CGEventTapLocation = domain == .hid ? .cghidEventTap : .cgSessionEventTap
        let place = tapPlace(override: ProcessInfo.processInfo.environment["SIRI_GUARD_TAP_PLACE"])
        let tapPlacement: CGEventTapPlacement = place == .head ? .headInsertEventTap : .tailAppendEventTap
        if shouldRequestListenAccess(ProcessInfo.processInfo.environment["SIRI_GUARD_LISTEN_REQUEST"]) {
            let requested = CGRequestListenEventAccess()
            log("listen-event access requested=\(requested)")
        }
        repeat {
            attempt += 1
            tap = CGEvent.tapCreate(
                tap: tapLocation,
                place: tapPlacement,
                options: .defaultTap,
                eventsOfInterest: CGEventMask((1 << CGEventType.leftMouseDown.rawValue) |
                                              (1 << CGEventType.rightMouseDown.rawValue) |
                                              (1 << CGEventType.otherMouseDown.rawValue) |
                                              (1 << CGEventType.keyDown.rawValue) |
                                              (1 << CGEventType.flagsChanged.rawValue)),
                callback: { (_, type, event, refcon) -> Unmanaged<CGEvent>? in
                    guard let refcon = refcon else { return Unmanaged.passUnretained(event) }
                    let guardPtr = Unmanaged<PreinputGuard>.fromOpaque(refcon).takeUnretainedValue()
                    return guardPtr.handleEvent(type: type, event: event)
                },
                userInfo: Unmanaged<PreinputGuard>.passUnretained(self).toOpaque()
            )
            if tap != nil { break }
            log("ERROR: failed to create event tap (attempt \(attempt)/\(eventTapRetryLimit); accessibility=\(AXIsProcessTrusted()) input-monitoring=\(CGPreflightListenEventAccess()) \(eventTapSystemSummary()))")
            if attempt < eventTapRetryLimit {
                Thread.sleep(forTimeInterval: eventTapRetryDelay(attempt: attempt))
            }
        } while attempt < eventTapRetryLimit

        guard let tap = tap else {
            log("ERROR: giving up on event tap after \(eventTapRetryLimit) attempts")
            exit(eventTapFailureExitCode)
        }
        self.tap = tap

        let runLoopSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        self.tapSource = runLoopSource
        CFRunLoopAddSource(CFRunLoopGetMain(), runLoopSource, .defaultMode)
        CGEvent.tapEnable(tap: tap, enable: true)

        log("guard started; mode=\(mode) tap=\(domain == .hid ? "hid" : "session")")

        // Restore outside the input callback so a successful hide always ends
        // after the short lease instead of staying hidden forever.
        restoreTimer = Timer.scheduledTimer(withTimeInterval: 0.025, repeats: true) { [weak self] _ in
            guard let self, self.leasePID != nil else { return }
            let now = ProcessInfo.processInfo.systemUptime
            if self.pendingRestore != nil {
                if now >= self.nextRestore { self.restore(reason: "retry") }
            } else if now >= self.deadline {
                self.restore(reason: "timer")
            }
        }

        healthTimer = Timer.scheduledTimer(withTimeInterval: 5.0, repeats: true) { [weak self] _ in
            self?.writeHealth()
        }
    }

    private func checkPermissions() -> [String] {
        missingPermissions(
            accessibility: AXIsProcessTrusted(),
            screenRecording: CGPreflightScreenCaptureAccess(),
            inputMonitoring: CGPreflightListenEventAccess()
        )
    }
    private func openSystemSettings(for permissions: [String]) {
        for permission in permissions {
            if let urlString = permissionSettingsURL(permission), let url = URL(string: urlString) {
                NSWorkspace.shared.open(url)
            }
        }
    }

    /// Shows the dialog via osascript. `runner` is injectable so tests can
    /// capture the script instead of displaying a dialog.
    func notifyUser(_ message: String, _ title: String = "Siri Attention Guard",
                    runner: ((String) -> Void)? = nil) {
        let run = runner ?? { script in
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            proc.arguments = ["-e", script]
            try? proc.run()
            proc.waitUntilExit()
        }
        run(osascriptDialogScript(title: title, message: message))
    }

    /// Posts a notification banner. `runner` is injectable so tests can
    /// capture the script instead of displaying it. With no runner, runs
    /// osascript on a background queue and does not block.
    func notifyOnHide(_ appName: String, runner: ((String) -> Void)? = nil) {
        let script = osascriptNotificationScript(message: hideNotificationMessage(appName: appName),
                                                  title: hideNotificationTitle)
        if let runner {
            runner(script)
            return
        }
        notificationQueue.async {
            postNotificationBanner(message: hideNotificationMessage(appName: appName))
        }
    }

    private func waitForPermissionsAndConfirm() {
        let granted = waitForPermissions(
            check: { [weak self] in self?.checkPermissions() ?? ["internal error"] },
            sleep: { Thread.sleep(forTimeInterval: $0) },
            onFirstMissing: { [weak self] missing in
                guard let self else { return }
                let permList = missing.map { "  • \($0)" }.joined(separator: "\n")
                log("waiting for permissions — grant in System Settings: \(missing); the guard starts on its own")
                if shouldPromptForAccessibility(missing, quietMode: quietMode) {
                    let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
                    _ = AXIsProcessTrustedWithOptions(options)
                }
                self.openSystemSettings(for: missing)
                if !quietMode {
                    self.notifyUser(
                        "Permissions missing. System Settings opened — please enable:\n\(permList)\n\nNo need to hurry: the guard will pick them up by itself (macOS may ask to quit and reopen — we handle that too).",
                        "Siri Attention Guard — Waiting for Permissions"
                    )
                }
            },
            maxPolls: permissionWaitPollsPerCycle
        )
        if !granted {
            log("permissions not seen yet in this process; restarting to re-evaluate macOS security checks (same PID)")
            restartSelf()
        }
        log("Permission check: accessibility=\(AXIsProcessTrusted()) input-monitoring=\(CGPreflightListenEventAccess()), screen-recording=\(CGPreflightScreenCaptureAccess()), missing=[]")
        if quietMode {
            log("permissions granted; guard ready")
            return
        }
        notifyUser(
            "All permissions granted ✓\nSiri Attention Guard is now running.\n\nOpen Siri and try dictating to make sure your target app stays hidden.\n\nRun: ./guard.sh status for status.",
            "Siri Attention Guard — Ready"
        )
    }

    /// Replaces the process image with itself (same PID, no launchd churn) so
    /// that permissions granted after this process started become visible.
    private func restartSelf() -> Never {
        let arguments = CommandLine.arguments
        let executablePath = URL(fileURLWithPath: arguments[0]).resolvingSymlinksInPath().path
        setenv(permissionRestartEnvKey, "1", 1)
        var argv: [UnsafeMutablePointer<CChar>?] = arguments.map { strdup($0)! }
        argv.append(nil)
        log("self-restart to pick up fresh permission evaluation")
        execv(executablePath, &argv)
        log("ERROR: self-restart failed; exiting")
        exit(1)
    }

    private func handleEvent(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        callbackCount += 1
        let began = ProcessInfo.processInfo.systemUptime

        defer {
            let elapsed = ProcessInfo.processInfo.systemUptime - began
            callbackTotalNS += UInt64(elapsed * 1_000_000_000)
            let maxSeconds = callbackMaximumNS / 1_000_000_000
            if elapsed > TimeInterval(maxSeconds) {
                callbackMaximumNS = UInt64(elapsed * 1_000_000_000)
            }
        }

        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            restore(reason: "tap-disabled")
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            log("event tap re-enabled; previous lease restored")
            return Unmanaged.passUnretained(event)
        }

        guard !stopping else { return Unmanaged.passUnretained(event) }

        let siri = NSRunningApplication.runningApplications(withBundleIdentifier: siriID).first
        var clickTarget = ClickTarget.unknown
        if type == .leftMouseDown, let siri {
            clickTarget = mouseTarget(event.location, siriPID: siri.processIdentifier)
            if leasePID != nil || clickTarget.isSiri {
                log("mouse target=\(clickTarget.rawValue)")
            }
        }

        let keycode = type == .keyDown ? event.getIntegerValueField(.keyboardEventKeycode) : nil
        let frontmost = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        let trigger = inputTrigger(type: type, keycode: keycode,
                                   frontmostBundleID: frontmost, clickTarget: clickTarget)

        if type == .keyDown, keycode == 36 || keycode == 76, trigger == nil {
            log("return ignored: front=\(frontmost ?? "nil")")
        }

        if let trigger {
            prepare(trigger: trigger.rawValue)
        } else if shouldRestoreBeforeInput(hasLease: leasePID != nil,
                                           trigger: trigger,
                                           unknownMouse: type == .leftMouseDown && clickTarget == .unknown) {
            restore(reason: "before-input")
        }
        return Unmanaged.passUnretained(event)
    }

    /// Hides the guarded app for a Siri input, renews an active lease, or logs
    /// why the input was left alone.
    private func prepare(trigger: String) {
        if pendingRestore != nil {
            restore(reason: "retry-before-input")
            if pendingRestore != nil { return }
        }
        if leasePID != nil {
            latestTrigger = ProcessInfo.processInfo.systemUptime
            deadline = ProcessInfo.processInfo.systemUptime + 0.5
            log("lease renewed by \(trigger)")
            return
        }

        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: targetID).first,
              !app.isHidden else { return }

        let before = windows(pid: app.processIdentifier)

        guard shouldHideForSiriInput(before) else {
            log("\(trigger) skipped: Hub=\(before.hub) Status=\(before.status) anyWindow=\(before.anyWindow) titles=\(before.titlesAvailable)")
            return
        }

        if mode == "--observe" {
            log("WOULD-HIDE for \(trigger); Hub=\(before.hub) Status=\(before.status) anyWindow=\(before.anyWindow) titles=\(before.titlesAvailable)")
            return
        }

        guardedApp = app
        leasePID = app.processIdentifier
        restoreAttempts = 0
        latestTrigger = ProcessInfo.processInfo.systemUptime
        deadline = ProcessInfo.processInfo.systemUptime + 0.5

        let hideBegan = ProcessInfo.processInfo.systemUptime
        _ = app.hide()
        // Best-effort banner, off the tap callback; only on a fresh hide.
        if shouldNotifyOnHide(enabled: readConfigNotifyOnHide(), freshHide: true) {
            notifyOnHide(app.localizedName ?? targetID)
        }
        while ProcessInfo.processInfo.systemUptime - hideBegan < 0.06 {
            if !windows(pid: app.processIdentifier).anyWindow {
                latestTrigger = ProcessInfo.processInfo.systemUptime
                log("\(trigger) pre-hidden elapsed-ms=\(Int((ProcessInfo.processInfo.systemUptime-hideBegan)*1000))")
                return
            }
            Thread.sleep(forTimeInterval: 0.002)
        }
        log("\(trigger) hide not confirmed within 60 ms; restoring and passing input")
        restore(reason: "hide-timeout")
    }

    /// Classifies what the user clicked. Accessibility is authoritative for
    /// menu bar extras; window geometry covers normal windows.
    private func mouseTarget(_ point: CGPoint, siriPID: pid_t) -> ClickTarget {
        let targetPID = NSRunningApplication.runningApplications(withBundleIdentifier: targetID).first?.processIdentifier
        let frontmostPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let under = windowUnderCursor(at: point, excludingStatusOverlayOf: targetPID)
        if skipAccessibilityHitTest(windowLayer: under.layer, windowPID: under.pid,
                                    frontmostPID: frontmostPID, targetPID: targetPID, siriPID: siriPID) {
            return .otherWindow
        }
        var element: AXUIElement?
        var accessibilityPID: pid_t = 0
        if AXUIElementCopyElementAtPosition(system, Float(point.x), Float(point.y), &element) == .success,
           let element {
            _ = AXUIElementGetPid(element, &accessibilityPID)
        }
        let dockPID = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first?.processIdentifier
        return classifyClickTarget(
            accessibilityPID: accessibilityPID == 0 ? nil : accessibilityPID,
            siriPID: siriPID,
            targetPID: targetPID,
            dockPID: dockPID,
            windowPID: under.pid
        )
    }

    /// The topmost window under `point`, skipping the guarded app's floating
    /// overlay so a click that visually lands on Siri is not credited to the
    /// overlay. The layer is reported alongside the owner because a click in a
    /// normal window is handled differently from a click on a panel or a menu
    /// bar item.
    private func windowUnderCursor(at point: CGPoint, excludingStatusOverlayOf targetPID: pid_t?) -> (pid: pid_t?, layer: Int?) {
        let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] ?? []
        for row in info {
            guard let pid = row[kCGWindowOwnerPID as String] as? Int,
                  let bounds = row[kCGWindowBounds as String] as? [String: Double],
                  let x = bounds["X"], let y = bounds["Y"],
                  let width = bounds["Width"], let height = bounds["Height"],
                  (row[kCGWindowAlpha as String] as? Double ?? 1) > 0,
                  CGRect(x: x, y: y, width: width, height: height).contains(point) else { continue }
            let layer = row[kCGWindowLayer as String] as? Int ?? -1
            if let targetPID, pid == Int(targetPID),
               (row[kCGWindowName as String] as? String ?? "").isEmpty,
               layer == 3 {
                continue
            }
            if pid > 0 { return (pid_t(pid), layer) }
        }
        return (nil, nil)
    }

    private func restore(reason: String) {
        guard let pid = leasePID else { return }
        if reason.hasPrefix("before-") {
            let remaining = 0.15 - (ProcessInfo.processInfo.systemUptime - latestTrigger)
            if remaining > 0 {
                log("minimum-hide remaining-ms=\(Int(remaining * 1000))")
                Thread.sleep(forTimeInterval: min(remaining, 0.15))
            }
        }
        guard let app = guardedApp, !app.isTerminated, app.processIdentifier == pid else {
            guardedApp = nil; leasePID = nil; pendingRestore = nil; return
        }
        if pendingRestore == nil { pendingRestore = reason }
        restoreAttempts += 1
        _ = app.unhide()
        let began = ProcessInfo.processInfo.systemUptime
        while ProcessInfo.processInfo.systemUptime - began < 0.06 {
            if windows(pid: pid).anyWindow { break }
            Thread.sleep(forTimeInterval: 0.002)
        }
        let after = windows(pid: pid)
        if after.anyWindow || !app.isHidden {
            log("restored reason=\(pendingRestore ?? reason) attempts=\(restoreAttempts) Hub=\(after.hub) Status=\(after.status)")
            guardedApp = nil; leasePID = nil; pendingRestore = nil
        } else {
            log("restore pending attempt=\(restoreAttempts); no new hides until restored")
            nextRestore = ProcessInfo.processInfo.systemUptime + (restoreAttempts < 5 ? 0.1 : 1.0)
            if restoreAttempts == 5 {
                log("WARNING: macOS delayed unhide; continuing one bounded retry per second")
            }
        }
    }

    private func writeHealth() {
        let data: [String: Any] = [
            "pid": getpid(),
            "updated": ProcessInfo.processInfo.systemUptime,
            "callbacks": callbackCount,
            "callbackAverageMs": callbackCount > 0 ? Double(callbackTotalNS) / Double(callbackCount) / 1_000_000 : 0,
            "callbackMaxMs": Double(callbackMaximumNS) / 1_000_000,
        ]
        if let json = try? JSONSerialization.data(withJSONObject: data) {
            try? json.write(to: URL(fileURLWithPath: healthPath))
        }
    }

    public func stop() {
        stopping = true
        if let tap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
        }
        restore(reason: "stop")
        for _ in 0..<5 where leasePID != nil {
            RunLoop.current.run(until: Date().addingTimeInterval(0.03))
            restore(reason: "stop-retry")
        }
        restoreTimer?.invalidate()
        healthTimer?.invalidate()
        if lockFD >= 0 { close(lockFD) }
        if leasePID != nil {
            log("ERROR: stopped but unhide could not be confirmed; open the guarded app from Dock to restore it")
            exit(1)
        }
        log("stopped; any owned temporary hide restored"); exit(0)
    }
}

