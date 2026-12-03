import AppKit
import UniformTypeIdentifiers

/// A window showing the live results of one interface's network scan.
///
/// Each discovered host is a row; right-clicking (or double-clicking) a row
/// offers the per-host actions: copy its address, ping it, or connect over
/// the protocols whose port actually answered during the scan.
final class ScanWindowController: NSWindowController {

    private let session: ScanSession
    private var interface: NetworkInterfaceInfo

    private let tableView = NSTableView()
    private let statusLabel = NSTextField(labelWithString: "")
    private let hintLabel = NSTextField(labelWithString: "Right-click or double-click a host for actions.")
    private let scanButton = NSButton(title: "Rescan", target: nil, action: nil)
    private let exportButton = NSButton(title: "Export CSV…", target: nil, action: nil)

    private var hosts: [ScanHost] = []
    private var hasStartedOnce = false

    init(interface: NetworkInterfaceInfo) {
        session = ScanSession(interface: interface)
        self.interface = interface

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1180, height: 520),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Scan Network — \(interface.serviceName) (\(interface.hardwareID))"
        window.center()
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 780, height: 300)
        // Versioned: a frame saved by an earlier, narrower layout would
        // otherwise override the size the columns now need.
        window.setFrameAutosaveName("IPChangeScanWindow.v4")

        super.init(window: window)

        buildUI()
        session.onUpdate = { [weak self] in
            self?.reload()
        }
        reload()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// Brings the window up, starting the scan the first time it's shown so
    /// opening the menu never kicks off a sweep the user didn't ask for.
    func show() {
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)

        guard !hasStartedOnce else { return }
        hasStartedOnce = true
        session.start()
    }

    /// Keeps the session pointed at the interface's current address, which
    /// may have changed (new DHCP lease, applied profile) since this
    /// controller was created.
    func updateInterface(_ interface: NetworkInterfaceInfo) {
        self.interface = interface
        session.updateInterface(interface)
        window?.title = "Scan Network — \(interface.serviceName) (\(interface.hardwareID))"
    }

    func cancel() {
        session.cancel()
    }

    // MARK: - UI construction

    private func buildUI() {
        guard let contentView = window?.contentView else { return }

        // Minimums are what each column needs for its widest realistic
        // value — "HTTP, HTTPS, SSH, Telnet" for the ports column — so
        // narrowing the window squeezes the roomier text columns instead.
        let columns: [(identifier: String, title: String, width: CGFloat, minWidth: CGFloat)] = [
            ("ip", "IP Address", 120, 110),
            ("hostname", "Hostname", 240, 120),
            ("mac", "MAC Address", 150, 130),
            ("vendor", "Vendor", 200, 110),
            ("type", "Type", 150, 110),
            ("ports", "Open Ports", 250, 190)
        ]
        for column in columns {
            let tableColumn = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(column.identifier))
            tableColumn.title = column.title
            tableColumn.width = column.width
            tableColumn.minWidth = column.minWidth
            tableView.addTableColumn(tableColumn)
        }
        tableView.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        tableView.usesAlternatingRowBackgroundColors = true
        tableView.allowsMultipleSelection = false
        tableView.dataSource = self
        tableView.delegate = self
        tableView.target = self
        tableView.doubleAction = #selector(rowDoubleClicked)

        let contextMenu = NSMenu()
        contextMenu.delegate = self
        contextMenu.autoenablesItems = false
        tableView.menu = contextMenu

        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.borderType = .bezelBorder
        scrollView.documentView = tableView
        scrollView.setContentHuggingPriority(.defaultLow, for: .vertical)

        hintLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        hintLabel.textColor = .secondaryLabelColor
        statusLabel.lineBreakMode = .byTruncatingTail

        let statusStack = NSStackView(views: [statusLabel, hintLabel])
        statusStack.orientation = .vertical
        statusStack.alignment = .leading
        statusStack.spacing = 2

        scanButton.target = self
        scanButton.action = #selector(scanButtonTapped)
        scanButton.bezelStyle = .rounded
        scanButton.setContentHuggingPriority(.required, for: .horizontal)

        exportButton.target = self
        exportButton.action = #selector(exportTapped)
        exportButton.bezelStyle = .rounded
        exportButton.setContentHuggingPriority(.required, for: .horizontal)

        let bottomRow = NSStackView(views: [statusStack, NSView(), exportButton, scanButton])
        bottomRow.orientation = .horizontal
        bottomRow.alignment = .centerY
        bottomRow.spacing = 12
        bottomRow.setContentHuggingPriority(.required, for: .vertical)

        let mainStack = NSStackView(views: [scrollView, bottomRow])
        mainStack.orientation = .vertical
        mainStack.spacing = 12
        mainStack.edgeInsets = NSEdgeInsets(top: 16, left: 16, bottom: 16, right: 16)
        mainStack.translatesAutoresizingMaskIntoConstraints = false

        contentView.addSubview(mainStack)
        NSLayoutConstraint.activate([
            mainStack.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            mainStack.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            mainStack.topAnchor.constraint(equalTo: contentView.topAnchor),
            mainStack.bottomAnchor.constraint(equalTo: contentView.bottomAnchor)
        ])
    }

    // MARK: - Data flow

    /// Mirrors the session's state into the table, keeping whatever host was
    /// selected still selected even though rows are inserted and re-sorted
    /// while the sweep runs.
    private func reload() {
        let selectedIPAddress = host(atRow: tableView.selectedRow)?.ipAddress

        hosts = session.hosts
        tableView.reloadData()

        if let selectedIPAddress, let index = hosts.firstIndex(where: { $0.ipAddress == selectedIPAddress }) {
            tableView.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
        }

        statusLabel.stringValue = session.statusText
        hintLabel.isHidden = hosts.isEmpty
        scanButton.title = session.isScanning ? "Stop" : "Rescan"
        // Not mid-sweep: rows are still arriving and being re-sorted, so an
        // export then would silently be a partial one.
        exportButton.isEnabled = !hosts.isEmpty && !session.isScanning
    }

    private func host(atRow row: Int) -> ScanHost? {
        guard row >= 0, row < hosts.count else { return nil }
        return hosts[row]
    }

    private func openPortsDescription(for host: ScanHost) -> String {
        let names = host.openProtocolNames
        return names.isEmpty ? "—" : names.joined(separator: ", ")
    }

    // MARK: - Export

    @objc private func exportTapped() {
        guard let window, !hosts.isEmpty else { return }

        let timestamp = DateFormatter()
        timestamp.locale = Locale(identifier: "en_US_POSIX")
        timestamp.dateFormat = "yyyy-MM-dd-HHmm"

        let panel = NSSavePanel()
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.nameFieldStringValue = "scan-\(interface.hardwareID)-\(timestamp.string(from: Date())).csv"

        // Snapshot now: a rescan started while the sheet is open mustn't
        // change what gets written.
        let csv = ScanCSVExporter.csv(for: hosts)

        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            do {
                try csv.write(to: url, atomically: true, encoding: .utf8)
            } catch {
                self?.presentExportError(error)
            }
        }
    }

    private func presentExportError(_ error: Error) {
        let alert = NSAlert()
        alert.messageText = "Export Failed"
        alert.informativeText = error.localizedDescription
        alert.alertStyle = .critical
        if let window {
            alert.beginSheetModal(for: window)
        } else {
            alert.runModal()
        }
    }

    // MARK: - Per-host actions

    /// Builds the action menu for one host: ping first, then what there is
    /// to copy, then only the protocols whose port was confirmed open — no
    /// point offering SSH to something that isn't listening on 22.
    private func actionMenu(for host: ScanHost) -> NSMenu {
        let menu = NSMenu()
        populateActions(into: menu, for: host)
        return menu
    }

    private func populateActions(into menu: NSMenu, for host: ScanHost) {
        menu.autoenablesItems = false

        let pingItem = NSMenuItem(title: "Ping", action: #selector(pingTapped(_:)), keyEquivalent: "")
        pingItem.target = self
        pingItem.representedObject = host
        menu.addItem(pingItem)

        menu.addItem(.separator())

        let copyIPItem = NSMenuItem(title: "Copy IP Address", action: #selector(copyIPTapped(_:)), keyEquivalent: "")
        copyIPItem.target = self
        copyIPItem.representedObject = host
        menu.addItem(copyIPItem)

        let copyMACItem = NSMenuItem(
            title: "Copy MAC Address",
            action: #selector(copyMACTapped(_:)),
            keyEquivalent: ""
        )
        copyMACItem.target = self
        copyMACItem.representedObject = host
        // Left visible but inert when the ARP table never resolved one, so
        // the menu keeps the same shape from one host to the next.
        copyMACItem.isEnabled = host.macAddress != nil
        menu.addItem(copyMACItem)

        menu.addItem(.separator())

        let actions: [Int: Selector] = [
            80: #selector(connectHTTP(_:)),
            443: #selector(connectHTTPS(_:)),
            22: #selector(connectSSH(_:)),
            23: #selector(connectTelnet(_:))
        ]
        var addedProtocol = false
        for entry in ScanHost.connectProtocols where host.openPorts.contains(entry.port) {
            guard let action = actions[entry.port] else { continue }
            let item = NSMenuItem(title: "Connect via \(entry.name)", action: action, keyEquivalent: "")
            item.target = self
            item.representedObject = host
            menu.addItem(item)
            addedProtocol = true
        }

        if !addedProtocol {
            let item = NSMenuItem(title: "No Open Ports Detected", action: nil, keyEquivalent: "")
            item.isEnabled = false
            menu.addItem(item)
        }
    }

    @objc private func scanButtonTapped() {
        if session.isScanning {
            session.cancel()
        } else {
            session.start()
        }
    }

    @objc private func rowDoubleClicked() {
        guard let host = host(atRow: tableView.clickedRow), let event = NSApp.currentEvent else { return }
        NSMenu.popUpContextMenu(actionMenu(for: host), with: event, for: tableView)
    }

    @objc private func copyIPTapped(_ sender: NSMenuItem) {
        guard let host = sender.representedObject as? ScanHost else { return }
        HostConnector.copyIP(host)
    }

    @objc private func copyMACTapped(_ sender: NSMenuItem) {
        guard let host = sender.representedObject as? ScanHost else { return }
        HostConnector.copyMACAddress(host)
    }

    @objc private func pingTapped(_ sender: NSMenuItem) {
        guard let host = sender.representedObject as? ScanHost else { return }
        PingWindowController.show(for: host)
    }

    @objc private func connectHTTP(_ sender: NSMenuItem) {
        guard let host = sender.representedObject as? ScanHost else { return }
        HostConnector.openHTTP(host)
    }

    @objc private func connectHTTPS(_ sender: NSMenuItem) {
        guard let host = sender.representedObject as? ScanHost else { return }
        HostConnector.openHTTPS(host)
    }

    @objc private func connectSSH(_ sender: NSMenuItem) {
        guard let host = sender.representedObject as? ScanHost else { return }
        HostConnector.openSSH(host)
    }

    @objc private func connectTelnet(_ sender: NSMenuItem) {
        guard let host = sender.representedObject as? ScanHost else { return }
        HostConnector.openTelnet(host)
    }
}

// MARK: - NSTableViewDataSource / NSTableViewDelegate

extension ScanWindowController: NSTableViewDataSource, NSTableViewDelegate {

    func numberOfRows(in tableView: NSTableView) -> Int {
        hosts.count
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let tableColumn, let host = host(atRow: row) else { return nil }

        let text: String
        switch tableColumn.identifier.rawValue {
        case "ip": text = host.ipAddress
        case "hostname": text = host.hostname ?? "—"
        case "mac": text = host.macAddress ?? "—"
        case "vendor": text = host.vendor ?? "—"
        case "type": text = DeviceTypeClassifier.deviceType(for: host) ?? "—"
        case "ports": text = openPortsDescription(for: host)
        default: text = ""
        }

        let cell = (tableView.makeView(withIdentifier: tableColumn.identifier, owner: self) as? NSTextField)
            ?? NSTextField(labelWithString: "")
        cell.identifier = tableColumn.identifier
        cell.stringValue = text
        cell.isBezeled = false
        cell.drawsBackground = false
        cell.lineBreakMode = .byTruncatingTail
        return cell
    }
}

// MARK: - NSMenuDelegate

extension ScanWindowController: NSMenuDelegate {

    /// Fills the table's context menu just before it opens, for whichever
    /// row was right-clicked (falling back to the selected row, e.g. when
    /// the menu is opened from the keyboard).
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()

        let row = tableView.clickedRow >= 0 ? tableView.clickedRow : tableView.selectedRow
        guard let host = host(atRow: row) else {
            let item = NSMenuItem(title: "No Host Selected", action: nil, keyEquivalent: "")
            item.isEnabled = false
            menu.addItem(item)
            return
        }

        tableView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        populateActions(into: menu, for: host)
    }
}
