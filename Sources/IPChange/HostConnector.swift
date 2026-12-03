import AppKit

/// Opens a quick connection to a host discovered by a network scan.
///
/// Connections always target the numeric IP address, never the resolved
/// hostname: the hostname comes from mDNS/DNS data advertised by other
/// devices on the network, so it isn't trustworthy input to shell out with.
/// The IP address is safe because it's built by our own subnet enumeration
/// (IPv4Subnet), never parsed from network responses.
enum HostConnector {

    /// The account an SSH connection is proposed with. Always this one: the
    /// prompt starts from the same place every time rather than from
    /// whatever was typed last.
    static let defaultSSHUsername = "admin"

    static func openHTTP(_ host: ScanHost) {
        openInBrowser(host, scheme: "http")
    }

    static func openHTTPS(_ host: ScanHost) {
        openInBrowser(host, scheme: "https")
    }

    /// Asks which account to connect as, then opens the session.
    static func openSSH(_ host: ScanHost) {
        guard isValidIPv4(host.ipAddress) else { return }
        guard let username = askForSSHUsername() else { return }

        let target = username.isEmpty ? host.ipAddress : "\(username)@\(host.ipAddress)"
        runInTerminal(command: "ssh \(target)", protocolName: "SSH")
    }

    static func openTelnet(_ host: ScanHost) {
        guard isValidIPv4(host.ipAddress) else { return }
        runInTerminal(command: "telnet \(host.ipAddress)", protocolName: "Telnet")
    }

    /// A user name safe to pass straight into the Terminal command line.
    ///
    /// The command is assembled into an AppleScript string, so anything
    /// outside this set — a quote, a backslash, a space, a semicolon — would
    /// end the literal early and run as script or shell of its own. These
    /// are the characters accounts are actually made of, so rejecting the
    /// rest costs nothing. An empty name is allowed and means "connect
    /// without one", letting ssh fall back to the local user.
    static func isValidSSHUsername(_ username: String) -> Bool {
        guard username.count <= 32 else { return false }
        return username.allSatisfy { character in
            character.isASCII && (character.isLetter || character.isNumber || "._-".contains(character))
        }
    }

    static func copyIP(_ host: ScanHost) {
        copy(host.ipAddress)
    }

    static func copyMACAddress(_ host: ScanHost) {
        guard let macAddress = host.macAddress else { return }
        copy(macAddress)
    }

    private static func copy(_ text: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    // MARK: - Private helpers

    private static func openInBrowser(_ host: ScanHost, scheme: String) {
        guard isValidIPv4(host.ipAddress), let url = URL(string: "\(scheme)://\(host.ipAddress)") else { return }
        NSWorkspace.shared.open(url)
    }

    /// Returns the user name to connect as, or nil if the user cancelled.
    private static func askForSSHUsername() -> String? {
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 220, height: 24))
        field.stringValue = defaultSSHUsername
        field.placeholderString = defaultSSHUsername

        let alert = NSAlert()
        alert.messageText = "SSH User Name"
        alert.informativeText = "Connect as:"
        alert.accessoryView = field
        alert.addButton(withTitle: "Connect")
        alert.addButton(withTitle: "Cancel")

        NSApp.activate(ignoringOtherApps: true)
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }

        let username = field.stringValue.trimmingCharacters(in: .whitespaces)
        guard isValidSSHUsername(username) else {
            presentError(
                title: "Invalid User Name",
                message: "\"\(username)\" isn't a usable SSH user name. Use letters, digits, "
                    + "dots, hyphens, and underscores only."
            )
            return nil
        }
        return username
    }

    /// Runs a command in Terminal, in exactly one window.
    ///
    /// Launching Terminal opens an empty window of its own, and `do script`
    /// opens another one — which is why a cold start used to leave two
    /// windows behind. When the app wasn't already running, the command is
    /// sent to the window the launch just created instead.
    private static func runInTerminal(command: String, protocolName: String) {
        let script = """
            set wasRunning to (application "Terminal" is running)
            tell application "Terminal"
                activate
                if wasRunning then
                    do script "\(command)"
                else
                    repeat until (exists window 1)
                        delay 0.1
                    end repeat
                    do script "\(command)" in window 1
                end if
            end tell
            """

        var errorDict: NSDictionary?
        NSAppleScript(source: script)?.executeAndReturnError(&errorDict)

        // A failure here is usually Terminal automation permission being
        // denied (System Settings > Privacy & Security > Automation) —
        // surface it instead of the command silently never launching.
        if let errorDict {
            let message = (errorDict[NSAppleScript.errorMessage] as? String) ?? "Unknown error."
            presentError(title: "Could Not Open \(protocolName)", message: message)
        }
    }

    private static func presentError(title: String, message: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.alertStyle = .critical
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }

    private static func isValidIPv4(_ address: String) -> Bool {
        let parts = address.split(separator: ".")
        guard parts.count == 4 else { return false }
        return parts.allSatisfy { part in
            guard let value = Int(part), value >= 0, value <= 255 else { return false }
            return String(value) == part
        }
    }
}
