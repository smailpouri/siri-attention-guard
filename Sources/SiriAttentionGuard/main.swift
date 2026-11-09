import Foundation
#if canImport(AttentionGuard)
import AttentionGuard
#endif
import AppKit
import ServiceManagement

let cliMode = CommandLine.arguments.dropFirst().first ?? ""

/// Modern login-item services. `agent` is the background guard (registered
/// from Contents/Library/LaunchAgents); `mainApp` is the menu bar UI.
let agentService = SMAppService.agent(plistName: guardAgentPlistName)
let mainAppService = SMAppService.mainApp

func reportStatus(_ service: SMAppService, label: String) -> Never {
    print("\(label)=\(agentStatusDescription(service.status))")
    exit(0)
}

func registerService(_ service: SMAppService, label: String) -> Never {
    if service.status == .enabled {
        print("\(label)=enabled")
        exit(0)
    }
    do {
        try service.register()
    } catch {
        FileHandle.standardError.write(Data("\(label)-error: \(error.localizedDescription)\n".utf8))
        exit(1)
    }
    print("\(label)=\(agentStatusDescription(service.status))")
    exit(0)
}

func unregisterService(_ service: SMAppService, label: String) -> Never {
    switch service.status {
    case .notRegistered, .notFound:
        print("\(label)=\(agentStatusDescription(service.status))")
        exit(0)
    default:
        break
    }
    do {
        try service.unregister()
    } catch {
        FileHandle.standardError.write(Data("\(label)-error: \(error.localizedDescription)\n".utf8))
        exit(1)
    }
    print("\(label)=\(agentStatusDescription(service.status))")
    exit(0)
}

switch cliMode {
case "--print-agent-plist":
    // Legacy LaunchAgent plist (absolute ProgramArguments). Kept as a
    // fallback for systems where SMAppService is unavailable.
    let executable = Bundle.main.executableURL?.path ?? CommandLine.arguments[0]
    print(agentPlistXMLForCurrentProcess(executablePath: executable))
    exit(0)

case "--print-bundle-agent-plist":
    // Modern SMAppService agent plist written into the app bundle by guard.sh.
    print(guardAgentPlistXML(bundleProgram: bundleProgramRelativePath))
    exit(0)

case "--agent-register":
    registerService(agentService, label: "agent")

case "--agent-unregister":
    unregisterService(agentService, label: "agent")

case "--agent-status":
    reportStatus(agentService, label: "agent")

case "--login-item-register":
    registerService(mainAppService, label: "login-item")

case "--login-item-unregister":
    unregisterService(mainAppService, label: "login-item")

case "--login-item-status":
    reportStatus(mainAppService, label: "login-item")

case "--ui-status":
    print(menuBarUIRunning() ? "ui=running" : "ui=stopped")
    exit(0)

default:
    break
}

let environment = ProcessInfo.processInfo.environment
let agentEnvironmentLaunch = environment["SIRI_GUARD_AGENT"] == "1"
// The guard spawns the menu bar UI as a new instance of this same bundle.
// SIRI_GUARD_UI wins so an inherited SIRI_GUARD_AGENT cannot turn the UI into
// a second guard.
let forceUI = environment["SIRI_GUARD_UI"] == "1"

if !forceUI && (agentEnvironmentLaunch || ["--run", "--observe", "--status"].contains(cliMode)) {
    // Initialize AppKit before creating the event tap. Under launchd the
    // guard process has no app context; without this the tap creation can
    // fail even when TCC permissions are granted.
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    PreinputGuard().start()
} else {
    // Menu bar UI mode. Only one UI instance is allowed; the guard runs the
    // same executable, so a plain PID check cannot tell them apart.
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory) // No Dock icon, menu bar only
    guard let uiLock = acquireMenuBarUILock() else {
        exit(0)
    }
    _ = uiLock

    let controller = MenuBarController()
    controller.run()

    app.run()
}
