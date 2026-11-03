import Foundation

/// Owns the live state of one interface's network scan (running sweep,
/// hosts found so far, status text), independent of how it's displayed.
final class ScanSession {

    private(set) var hosts: [ScanHost] = []
    private(set) var isScanning = false
    private(set) var statusText = "Not scanned yet."

    /// Called on the main thread whenever `hosts`, `isScanning`, or
    /// `statusText` change.
    var onUpdate: (() -> Void)?

    private var interface: NetworkInterfaceInfo
    private let scanner = NetworkScanner()
    private var wasCancelled = false

    init(interface: NetworkInterfaceInfo) {
        self.interface = interface
    }

    /// Points the session at the interface's latest state, so a rescan uses
    /// the address it has now rather than the one it had when this session
    /// was created.
    func updateInterface(_ interface: NetworkInterfaceInfo) {
        self.interface = interface
    }

    func cancel() {
        guard isScanning else { return }
        wasCancelled = true
        scanner.cancel()
        statusText = "Stopping scan…"
        onUpdate?()
    }

    func start() {
        guard !isScanning else { return }
        guard let ip = interface.ipAddress, let mask = interface.subnetMask, !ip.isEmpty, !mask.isEmpty else {
            statusText = "This interface has no IPv4 address to scan."
            onUpdate?()
            return
        }

        hosts = []
        isScanning = true
        wasCancelled = false
        statusText = "Starting scan…"
        onUpdate?()

        scanner.scan(
            interfaceIPAddress: ip,
            subnetMask: mask,
            bsdName: interface.hardwareID,
            onProgress: { [weak self] tested, total, found in
                guard let self else { return }
                self.statusText = "Scanning… \(tested)/\(total) tested, \(found) found"
                self.onUpdate?()
            },
            onHostFound: { [weak self] host in
                guard let self else { return }
                self.hosts.append(host)
                self.sortHosts()
                self.onUpdate?()
            },
            onHostnameResolved: { [weak self] ipAddress, hostname in
                guard let self, let index = self.hosts.firstIndex(where: { $0.ipAddress == ipAddress }) else { return }
                self.hosts[index].hostname = hostname
                self.onUpdate?()
            },
            onPortsResolved: { [weak self] ipAddress, openPorts in
                guard let self, let index = self.hosts.firstIndex(where: { $0.ipAddress == ipAddress }) else { return }
                self.hosts[index].openPorts = openPorts
                self.onUpdate?()
            },
            completion: { [weak self] in
                guard let self else { return }
                self.isScanning = false
                let summary = "Found \(self.hosts.count) host\(self.hosts.count == 1 ? "" : "s")."
                self.statusText = self.wasCancelled ? "Scan stopped. " + summary : summary
                self.onUpdate?()
            }
        )
    }

    private func sortHosts() {
        hosts.sort { (IPv4Subnet.toUInt32($0.ipAddress) ?? 0) < (IPv4Subnet.toUInt32($1.ipAddress) ?? 0) }
    }
}
