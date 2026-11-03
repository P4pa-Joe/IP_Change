import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {

    private var statusItem: NSStatusItem!
    private let networkMonitor = NetworkMonitor()

    private var profilesWindowController: ProfilesWindowController?
    private var preferencesWindowController: PreferencesWindowController?
    private var aboutWindowController: AboutWindowController?
    private var scanWindowControllers: [String: ScanWindowController] = [:]

    func applicationDidFinishLaunching(_ notification: Notification) {
        installMainMenu()

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        // Deliberately fixed: the icon identifies the app, it doesn't report
        // connection state — interface details live in the menu itself.
        statusItem.button?.image = NSImage(systemSymbolName: "network", accessibilityDescription: "IP Change")
        statusItem.button?.toolTip = "IP Change"

        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu

        networkMonitor.onChange = { [weak self] in
            DispatchQueue.main.async {
                self?.refresh()
            }
        }
        networkMonitor.start()

        refresh()
    }

    func applicationWillTerminate(_ notification: Notification) {
        networkMonitor.stop()
        scanWindowControllers.values.forEach { $0.cancel() }
        PingWindowController.stopAll()
    }

    /// Installs a main menu purely to carry key equivalents.
    ///
    /// An accessory app never shows a menu bar, but AppKit still routes
    /// ⌘-shortcuts through `NSApp.mainMenu`, so without one a window has no
    /// way to receive a plain ⌘W. The actions are left targetless on
    /// purpose: they travel the responder chain to whichever window is key.
    private func installMainMenu() {
        let windowMenu = NSMenu(title: "Window")

        let closeItem = NSMenuItem(
            title: "Close",
            action: #selector(NSWindow.performClose(_:)),
            keyEquivalent: "w"
        )
        closeItem.keyEquivalentModifierMask = [.command]
        windowMenu.addItem(closeItem)

        let windowMenuItem = NSMenuItem()
        windowMenuItem.submenu = windowMenu

        let mainMenu = NSMenu()
        mainMenu.addItem(windowMenuItem)

        NSApp.mainMenu = mainMenu
        NSApp.windowsMenu = windowMenu
    }

    // MARK: - Refresh

    private func refresh() {
        rebuildMenu()
    }


    private func rebuildMenu() {
        guard let menu = statusItem.menu else { return }
        menu.removeAllItems()

        let interfaces = networkMonitor.activeInterfaces()
        if interfaces.isEmpty {
            let item = NSMenuItem(title: "No Active Interfaces", action: nil, keyEquivalent: "")
            item.isEnabled = false
            menu.addItem(item)
        } else {
            for interface in interfaces {
                let title = "\(interface.serviceName) (\(interface.hardwareID))"
                let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
                item.submenu = detailsSubmenu(for: interface)
                menu.addItem(item)
            }
        }

        menu.addItem(.separator())

        menu.addItem(NSMenuItem(title: "Edit Profiles…", action: #selector(openEditProfiles), keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: "Preferences…", action: #selector(openPreferences), keyEquivalent: ""))

        menu.addItem(.separator())

        menu.addItem(NSMenuItem(title: "About IP Change", action: #selector(openAbout), keyEquivalent: ""))

        menu.addItem(.separator())

        menu.addItem(NSMenuItem(title: "Quit", action: #selector(quit), keyEquivalent: ""))

        for item in menu.items where item.action != nil {
            item.target = self
        }
    }

    private func detailsSubmenu(for interface: NetworkInterfaceInfo) -> NSMenu {
        let submenu = NSMenu()

        // Actions first: they're what the submenu is opened for. The current
        // settings read underneath, below a separator.
        let changeProfileItem = NSMenuItem(title: "Change Profile", action: nil, keyEquivalent: "")
        changeProfileItem.submenu = changeProfileSubmenu(for: interface)
        submenu.addItem(changeProfileItem)

        let scanItem = NSMenuItem(title: "Scan Network…", action: #selector(openScanWindow(_:)), keyEquivalent: "")
        scanItem.target = self
        scanItem.representedObject = interface
        submenu.addItem(scanItem)

        submenu.addItem(.separator())

        let rows = [
            ("IP Address", interface.ipAddress),
            ("Subnet Mask", interface.subnetMask),
            ("Router", interface.router)
        ]
        for (label, value) in rows {
            submenu.addItem(.infoItem(title: "\(label): \(value ?? "Not Available")"))
        }

        return submenu
    }

    /// Returns the persistent scan window for an interface, creating it on
    /// first use so a scan's progress and results survive the menu being
    /// rebuilt — and the window being closed and reopened.
    private func scanWindowController(for interface: NetworkInterfaceInfo) -> ScanWindowController {
        if let existing = scanWindowControllers[interface.hardwareID] {
            existing.updateInterface(interface)
            return existing
        }
        let controller = ScanWindowController(interface: interface)
        scanWindowControllers[interface.hardwareID] = controller
        return controller
    }

    private func changeProfileSubmenu(for interface: NetworkInterfaceInfo) -> NSMenu {
        let submenu = NSMenu()
        let profiles = ProfileStore.shared.profiles

        if profiles.isEmpty {
            let item = NSMenuItem(title: "No Profiles", action: nil, keyEquivalent: "")
            item.isEnabled = false
            submenu.addItem(item)
        } else {
            for profile in profiles {
                let item = NSMenuItem(
                    title: profile.name,
                    action: #selector(changeProfileSelected(_:)),
                    keyEquivalent: ""
                )
                item.target = self
                item.representedObject = ProfileMenuSelection(profile: profile, interface: interface)
                submenu.addItem(item)
            }
        }

        return submenu
    }

    // MARK: - NSMenuDelegate

    func menuWillOpen(_ menu: NSMenu) {
        refresh()
    }

    // MARK: - Actions

    @objc private func openEditProfiles() {
        if profilesWindowController == nil {
            profilesWindowController = ProfilesWindowController()
        }
        profilesWindowController?.show()
    }

    @objc private func changeProfileSelected(_ sender: NSMenuItem) {
        guard let selection = sender.representedObject as? ProfileMenuSelection else { return }
        let isPrimary = networkMonitor.primaryInterfaceBSDName() == selection.interface.hardwareID
        ProfileApplier.shared.apply(selection.profile, to: selection.interface, isPrimaryInterface: isPrimary)
    }

    @objc private func openScanWindow(_ sender: NSMenuItem) {
        guard let interface = sender.representedObject as? NetworkInterfaceInfo else { return }
        scanWindowController(for: interface).show()
    }

    @objc private func openPreferences() {
        if preferencesWindowController == nil {
            preferencesWindowController = PreferencesWindowController()
        }
        preferencesWindowController?.show()
    }

    @objc private func openAbout() {
        if aboutWindowController == nil {
            aboutWindowController = AboutWindowController()
        }
        aboutWindowController?.show()
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }
}

/// Carries which profile should be applied to which interface through an
/// NSMenuItem's representedObject.
private struct ProfileMenuSelection {
    let profile: NetworkProfile
    let interface: NetworkInterfaceInfo
}
