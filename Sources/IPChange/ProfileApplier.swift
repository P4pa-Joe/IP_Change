import AppKit
import UserNotifications

/// Coordinates applying a saved `NetworkProfile` to a live interface:
/// confirms with the user when a remote session might be at risk, checks a
/// static address isn't already taken (offering a free one if it is),
/// applies the profile via `NetworkConfigurator`, verifies the interface
/// stayed reachable, and automatically rolls back to the previous
/// configuration on failure.
final class ProfileApplier: NSObject {

    static let shared = ProfileApplier()

    /// How long to keep asking `networksetup` for the address a DHCP lease
    /// granted, since it isn't assigned yet when the apply command returns.
    private static let dhcpAddressWaitSeconds: TimeInterval = 5
    private static let dhcpAddressPollInterval: TimeInterval = 0.5

    private override init() {
        super.init()
        // Only a properly bundled app (see LoginItemManager) has a bundle
        // identifier for the notification center to attach to — under
        // `swift run` this is skipped and success banners just don't show.
        guard Bundle.main.bundleIdentifier != nil else { return }
        UNUserNotificationCenter.current().delegate = self
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    func apply(_ profile: NetworkProfile, to interface: NetworkInterfaceInfo, isPrimaryInterface: Bool) {
        if isPrimaryInterface && RemoteSessionDetector.hasActiveRemoteSession() {
            guard confirmRiskyChange(interfaceName: interface.serviceName) else { return }
        }

        let previousProfile = NetworkProfile.snapshotCurrent(for: interface)

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self,
                  let profile = self.resolveAddressConflict(for: profile, on: interface) else {
                return
            }

            do {
                try NetworkConfigurator.apply(profile, toService: interface.serviceName)
            } catch {
                DispatchQueue.main.async {
                    self.notifyError(
                        title: "Could Not Apply Profile",
                        message: self.describe(error)
                    )
                }
                return
            }

            if AppPreferences.shared.showSuccessNotifications {
                self.postAppliedBanner(for: profile, interface: interface)
            }

            self.verifyAndRollbackIfNeeded(
                appliedProfile: profile,
                previousProfile: previousProfile,
                interface: interface
            )
        }
    }

    /// Announces the applied profile along with the address it produced.
    ///
    /// Runs on its own queue: resolving a DHCP address means waiting for the
    /// lease, and the rollback verification window is a user-facing setting
    /// that shouldn't slide because a banner is still waiting on an address.
    private func postAppliedBanner(for profile: NetworkProfile, interface: NetworkInterfaceInfo) {
        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard let self else { return }

            let address = self.appliedIPAddress(for: profile, interface: interface)
            let detail = address.map { " IP address: \($0)." } ?? ""

            DispatchQueue.main.async {
                self.postBanner(
                    title: "Profile Applied",
                    informativeText: "\"\(profile.name)\" was applied to \(interface.serviceName).\(detail)"
                )
            }
        }
    }

    /// The address the interface ended up with: for a static profile that's
    /// the one just written, but a DHCP profile only learns its address once
    /// the server answers, so it's polled for. An address identical to the
    /// one the interface had before is not accepted straight away, since
    /// `networksetup` keeps reporting the outgoing configuration for a
    /// moment after the switch to DHCP.
    private func appliedIPAddress(for profile: NetworkProfile, interface: NetworkInterfaceInfo) -> String? {
        if profile.mode == .manual {
            return profile.ipAddress.isEmpty ? nil : profile.ipAddress
        }

        let previousAddress = interface.ipAddress
        let deadline = Date().addingTimeInterval(Self.dhcpAddressWaitSeconds)
        var latest: String?

        while Date() < deadline {
            latest = NetworkConfigurator.currentIPAddress(forService: interface.serviceName)
            if let latest, latest != previousAddress { return latest }
            Thread.sleep(forTimeInterval: Self.dhcpAddressPollInterval)
        }
        // Out of time: the lease may legitimately have renewed the same
        // address, so report whatever is there now rather than nothing.
        return latest ?? NetworkConfigurator.currentIPAddress(forService: interface.serviceName)
    }

    // MARK: - Address conflicts

    private enum ConflictResolution {
        case useSuggestion(String)
        case applyAnyway
        case cancel
    }

    /// Returns the profile to actually apply: unchanged when its static
    /// address is free (or can't be checked), a copy using a free address
    /// the user accepted instead, or nil if they cancelled.
    ///
    /// Blocks while probing, so it must run off the main thread.
    private func resolveAddressConflict(
        for profile: NetworkProfile,
        on interface: NetworkInterfaceInfo
    ) -> NetworkProfile? {
        guard profile.mode == .manual,
              // Re-applying the address the interface already holds: the
              // device answering is this Mac.
              profile.ipAddress != interface.ipAddress,
              IPConflictDetector.canProbe(profile.ipAddress, from: interface),
              let occupant = IPConflictDetector.occupant(of: profile.ipAddress, on: interface.hardwareID) else {
            return profile
        }

        let reserved = Set([profile.router, interface.ipAddress ?? ""] + profile.dnsServers)
            .filter { !$0.isEmpty }
        let suggestion = IPConflictDetector.suggestFreeAddress(
            near: profile.ipAddress,
            subnetMask: profile.subnetMask,
            excluding: reserved,
            on: interface
        )

        var resolution = ConflictResolution.cancel
        runOnMainSync {
            resolution = self.askAboutConflict(
                profile: profile,
                interface: interface,
                occupant: occupant,
                suggestion: suggestion
            )
        }

        switch resolution {
        case .useSuggestion(let address):
            var adjusted = profile
            adjusted.ipAddress = address
            return adjusted
        case .applyAnyway:
            return profile
        case .cancel:
            return nil
        }
    }

    private func askAboutConflict(
        profile: NetworkProfile,
        interface: NetworkInterfaceInfo,
        occupant: IPConflictDetector.Occupant,
        suggestion: String?
    ) -> ConflictResolution {
        var device = "Another device"
        if let macAddress = occupant.macAddress {
            let vendor = MACVendorDatabase.vendor(forMACAddress: macAddress).map { ", \($0)" } ?? ""
            device += " (\(macAddress)\(vendor))"
        }

        let alert = NSAlert()
        alert.messageText = "\(profile.ipAddress) Is Already in Use"
        alert.alertStyle = .warning

        var message = "\(device) is using \(profile.ipAddress) on \(interface.serviceName). "
            + "Applying \"\(profile.name)\" as saved would create an address conflict."
        if let suggestion {
            message += "\n\n\(suggestion) appears to be free."
            alert.addButton(withTitle: "Use \(suggestion)")
        } else {
            message += "\n\nNo free address was found nearby on this subnet."
        }
        alert.informativeText = message
        alert.addButton(withTitle: "Apply Anyway")
        alert.addButton(withTitle: "Cancel")

        NSApp.activate(ignoringOtherApps: true)
        let response = alert.runModal()

        let buttonIndex = response.rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
        switch (suggestion, buttonIndex) {
        case (let suggestion?, 0): return .useSuggestion(suggestion)
        case (.some, 1), (nil, 0): return .applyAnyway
        default: return .cancel
        }
    }

    // MARK: - Verification & rollback

    private func verifyAndRollbackIfNeeded(
        appliedProfile: NetworkProfile,
        previousProfile: NetworkProfile,
        interface: NetworkInterfaceInfo
    ) {
        Thread.sleep(forTimeInterval: AppPreferences.shared.rollbackVerificationDelay)

        let targetHost = appliedProfile.mode == .manual
            ? appliedProfile.router
            : (NetworkConfigurator.currentRouter(forService: interface.serviceName) ?? "")

        // No gateway to check against — e.g. a point-to-point or isolated
        // static profile (no router field set), or a DHCP server that
        // doesn't hand out a router. There's nothing meaningful to verify
        // in that case, so don't second-guess a config that has no gateway
        // by design.
        guard !targetHost.isEmpty else { return }

        guard !NetworkConfigurator.isReachable(host: targetHost) else { return }

        let restoredAddress = previousProfile.ipAddress.isEmpty
            ? ""
            : " (\(previousProfile.ipAddress))"

        do {
            try NetworkConfigurator.apply(previousProfile, toService: interface.serviceName)
            DispatchQueue.main.async {
                self.notifyError(
                    title: "Profile Rolled Back",
                    message: "\"\(appliedProfile.name)\" made \(interface.serviceName) unreachable, "
                        + "so the previous configuration\(restoredAddress) was restored automatically."
                )
            }
        } catch {
            DispatchQueue.main.async {
                self.notifyError(
                    title: "Network Configuration Failed",
                    message: "\"\(appliedProfile.name)\" made \(interface.serviceName) unreachable, "
                        + "and restoring the previous configuration also failed: \(self.describe(error))"
                )
            }
        }
    }

    // MARK: - User interaction

    private func confirmRiskyChange(interfaceName: String) -> Bool {
        var confirmed = false
        runOnMainSync {
            let alert = NSAlert()
            alert.messageText = "Active Remote Session Detected"
            alert.informativeText = "An SSH or screen sharing session appears to be active, and "
                + "\(interfaceName) may be carrying it. Changing its network settings could "
                + "disconnect that session. Continue?"
            alert.alertStyle = .warning
            alert.addButton(withTitle: "Continue")
            alert.addButton(withTitle: "Cancel")
            NSApp.activate(ignoringOtherApps: true)
            confirmed = alert.runModal() == .alertFirstButtonReturn
        }
        return confirmed
    }

    private func notifyError(title: String, message: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.alertStyle = .critical
        alert.addButton(withTitle: "OK")
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }

    /// A non-blocking banner for the common, successful case. Silently does
    /// nothing under `swift run` (see `init`) or if the user has denied
    /// notification permission.
    private func postBanner(title: String, informativeText: String) {
        guard Bundle.main.bundleIdentifier != nil else { return }

        let content = UNMutableNotificationContent()
        content.title = title
        content.body = informativeText

        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }

    private func describe(_ error: Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }

    private func runOnMainSync(_ block: () -> Void) {
        if Thread.isMainThread {
            block()
        } else {
            DispatchQueue.main.sync(execute: block)
        }
    }
}

extension ProfileApplier: UNUserNotificationCenterDelegate {
    /// Without this, UNUserNotificationCenter suppresses banners while the
    /// app is active — showing them regardless matches the old
    /// NSUserNotification behavior this replaced.
    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .sound])
    }
}
