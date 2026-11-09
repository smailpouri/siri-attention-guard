import AppKit

/// Menu bar UI controller. Shows a status bar icon with a dropdown menu
/// for toggling the guard on/off and selecting which app to guard.
@MainActor
final class MenuBarController: NSObject, NSMenuDelegate {
    private var statusItem: NSStatusItem?
    private let guardManager: GuardManager
    private var statusMenu: NSMenu!
    private var refreshTimer: Timer?

    // Menu items we refresh each time the menu opens or the state changes.
    private var toggleItem: NSMenuItem!
    private var targetItem: NSMenuItem!
    private var chooseItem: NSMenuItem!
    private var statusMenuItem: NSMenuItem!
    private var loginItem: NSMenuItem!
    private var menuBarLoginItem: NSMenuItem!
    private var notifyItem: NSMenuItem!

    init(guardManager: GuardManager = GuardManager()) {
        self.guardManager = guardManager
        super.init()
    }

    func run() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem = item
        item.button?.toolTip = "Siri Attention Guard"

        configureMenu()
        item.menu = statusMenu
        refresh()

        // Pick up changes made outside this menu (guard crash/restart,
        // ./guard.sh start|stop) without waiting for the menu to reopen.
        refreshTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            self?.syncExternalState()
        }
    }

    /// Builds the menu items. Separate from `run()` so the menu can be built
    /// without creating a status bar item.
    func configureMenu() {
        statusMenu = NSMenu()
        statusMenu.delegate = self

        toggleItem = NSMenuItem(title: "Start Guarding", action: #selector(toggleGuard), keyEquivalent: "")
        toggleItem.target = self
        statusMenu.addItem(toggleItem)

        statusMenu.addItem(NSMenuItem.separator())

        targetItem = NSMenuItem(title: "Target: \(guardManager.targetAppDisplayName)", action: nil, keyEquivalent: "")
        targetItem.isEnabled = false
        statusMenu.addItem(targetItem)

        chooseItem = NSMenuItem(title: "Choose Target App", action: nil, keyEquivalent: "")
        chooseItem.submenu = buildTargetMenu()
        statusMenu.addItem(chooseItem)

        statusMenu.addItem(NSMenuItem.separator())

        statusMenuItem = NSMenuItem(title: "Status: Stopped", action: nil, keyEquivalent: "")
        statusMenuItem.isEnabled = false
        statusMenu.addItem(statusMenuItem)

        loginItem = NSMenuItem(title: "Guard at login: not registered", action: nil, keyEquivalent: "")
        loginItem.isEnabled = false
        statusMenu.addItem(loginItem)

        menuBarLoginItem = NSMenuItem(title: "Menu bar at login: disabled",
                                      action: #selector(toggleMenuBarLoginItem),
                                      keyEquivalent: "")
        menuBarLoginItem.target = self
        statusMenu.addItem(menuBarLoginItem)

        notifyItem = NSMenuItem(title: "Notify when hiding", action: #selector(toggleNotifyOnHide), keyEquivalent: "")
        notifyItem.target = self
        statusMenu.addItem(notifyItem)

        statusMenu.addItem(NSMenuItem.separator())

        let quitItem = NSMenuItem(title: "Quit Siri Attention Guard", action: #selector(quit), keyEquivalent: "q")
        quitItem.target = self
        statusMenu.addItem(quitItem)
    }

    /// Returns the constructed menu. Used by diagnostics and tests so the menu
    /// can be inspected without a screenshot.
    func menu() -> NSMenu? {
        statusMenu
    }

    private func buildTargetMenu() -> NSMenu {
        let menu = NSMenu()

        for app in GuardManager.knownApps {
            let item = NSMenuItem(title: app.name, action: #selector(setKnownTarget(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = app.bundleID
            if app.bundleID == guardManager.targetBundleID {
                item.state = .on
            }
            menu.addItem(item)
        }

        menu.addItem(NSMenuItem.separator())

        let customItem = NSMenuItem(title: "Other…", action: #selector(showCustomTarget), keyEquivalent: "")
        customItem.target = self
        menu.addItem(customItem)

        return menu
    }

    // MARK: - NSMenuDelegate

    func menuWillOpen(_ menu: NSMenu) {
        refresh()
    }

    /// Re-reads guard/login state and updates every visible part of the menu.
    func refresh() {
        guardManager.refreshState()
        updateStateItems()
        chooseItem.submenu = buildTargetMenu()
    }

    /// Updates the titles and shield icon without rebuilding the target
    /// submenu. Called by the polling timer and after menu actions.
    private func updateStateItems() {
        toggleItem.title = guardManager.isRunning ? "Stop Guarding" : "Start Guarding"
        targetItem.title = "Target: \(guardManager.targetAppDisplayName)"

        if let pid = guardManager.runningPID {
            statusMenuItem.title = "Status: Running (PID \(pid))"
        } else if let detail = guardManager.statusDetail {
            statusMenuItem.title = "Status: Stopped — \(detail)"
        } else {
            statusMenuItem.title = "Status: Stopped"
        }
        loginItem.title = "Guard at login: \(guardManager.loginServiceStatus)"
        menuBarLoginItem.title = guardManager.menuBarLoginItemInstalled
            ? "Menu bar at login: enabled"
            : "Menu bar at login: disabled"
        notifyItem.state = guardManager.notifyOnHide ? .on : .off

        if let button = statusItem?.button {
            button.image = NSImage(
                systemSymbolName: guardManager.isRunning ? "shield.fill" : "shield",
                accessibilityDescription: "Siri Attention Guard"
            )
        }
    }

    /// Refreshes the icon/titles only when state actually changed, so the
    /// timer does not rebuild the menu while the user is using it.
    private func syncExternalState() {
        let wasRunning = guardManager.isRunning
        let wasLogin = guardManager.loginServiceStatus
        let wasMenuBarLogin = guardManager.menuBarLoginItemInstalled
        let wasDetail = guardManager.statusDetail

        guardManager.refreshState()

        if guardManager.isRunning != wasRunning
            || guardManager.loginServiceStatus != wasLogin
            || guardManager.menuBarLoginItemInstalled != wasMenuBarLogin
            || guardManager.statusDetail != wasDetail {
            updateStateItems()
        }
    }

    // MARK: - Actions

    @objc func toggleNotifyOnHide() {
        guardManager.setNotifyOnHide(!guardManager.notifyOnHide)
        updateStateItems()
    }

    @objc func toggleGuard() {
        guardManager.toggleGuard()
        refresh()
    }

    @objc private func setKnownTarget(_ sender: NSMenuItem) {
        if let bundleID = sender.representedObject as? String {
            guardManager.setTarget(bundleID)
            refresh()
        }
    }

    @objc private func showCustomTarget() {
        let alert = NSAlert()
        alert.messageText = "Custom Bundle ID"
        alert.informativeText = "Enter the bundle identifier of the app to guard:"
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Cancel")

        let textField = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        textField.stringValue = guardManager.targetBundleID
        alert.accessoryView = textField

        let response = alert.runModal()
        if response == .alertFirstButtonReturn {
            let bundleID = textField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if !bundleID.isEmpty {
                guardManager.setTarget(bundleID)
                refresh()
            }
        }
    }

    @objc private func toggleMenuBarLoginItem() {
        guardManager.toggleMenuBarLoginItem()
        refresh()
    }

    @objc private func quit() {
        // The guard is a launchd login service, so it keeps running after the
        // menu bar app closes. Use "Stop Guarding" to actually stop it.
        NSApplication.shared.terminate(nil)
    }
}