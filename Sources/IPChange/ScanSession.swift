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
    private let bonjourDirectory = BonjourDirectory()
    /// Names heard over Bonjour, by IPv4 address. Kept even for addresses
    /// no host row exists for yet, since an announcement can arrive before
    /// the sweep reaches that address. Announcements are heard on every
    /// interface, but only ever matched to a host this interface's own
    /// sweep found, so another network's devices can't appear here.
    private var bonjourNames: [String: String] = [:]
    /// Service types heard per address, which say what kind of device is
    /// advertising even when its name adds nothing.
    private var bonjourServiceTypes: [String: Set<String>] = [:]
    /// Hardware models read from Bonjour TXT records, by IPv4 address.
    private var bonjourModels: [String: String] = [:]
    private var wasCancelled = false

    init(interface: NetworkInterfaceInfo) {
        self.interface = interface

        bonjourDirectory.onServiceFound = { [weak self] ipAddress, name, serviceType, model in
            guard let self else { return }
            // Several services announce the same device; the first name
            // heard is kept so the row doesn't flicker between them.
            let name = self.bonjourNames[ipAddress] ?? name
            self.bonjourNames[ipAddress] = name
            self.bonjourServiceTypes[ipAddress, default: []].insert(serviceType)
            if let model { self.bonjourModels[ipAddress] = model }

            guard let index = self.hosts.firstIndex(where: { $0.ipAddress == ipAddress }) else { return }
            self.hosts[index].bonjourServiceTypes.insert(serviceType)
            self.hosts[index].model = self.hosts[index].model ?? model
            // A Bonjour name is the one the device's owner gave it, so it
            // replaces whatever the resolver returned — typically a name
            // the router made up from a MAC address.
            self.hosts[index].hostname = name
            self.onUpdate?()
        }
    }

    /// Points the session at the interface's latest state, so a rescan uses
    /// the address it has now rather than the one it had when this session
    /// was created.
    func updateInterface(_ interface: NetworkInterfaceInfo) {
        self.interface = interface
    }

    func cancel() {
        bonjourDirectory.stop()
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
        // Passive listening, so it keeps running after the sweep ends: a
        // device announcing itself late still gets named.
        bonjourDirectory.start()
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
                var host = host
                host.hostname = self.bonjourNames[host.ipAddress]
                host.bonjourServiceTypes = self.bonjourServiceTypes[host.ipAddress] ?? []
                host.model = self.bonjourModels[host.ipAddress]
                self.hosts.append(host)
                self.sortHosts()
                self.onUpdate?()
            },
            onHostnameResolved: { [weak self] ipAddress, hostname, source in
                guard let self, let index = self.hosts.firstIndex(where: { $0.ipAddress == ipAddress }) else { return }
                // Only when the device hasn't announced a name itself.
                if self.bonjourNames[ipAddress] == nil {
                    self.hosts[index].hostname = hostname
                }
                self.hosts[index].respondsToNetBIOS = source == .netBIOS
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
