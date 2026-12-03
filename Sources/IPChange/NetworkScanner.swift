import Foundation
import Darwin

/// A single host discovered on the local subnet.
struct ScanHost: Equatable {
    var ipAddress: String
    var macAddress: String?
    var hostname: String?
    /// Ports from `ScanHost.probedPorts` found open on this host: the ones
    /// the "connect" menu needs, plus the ones that give away what kind of
    /// device this is.
    var openPorts: Set<Int> = []
    /// Bonjour service types this address was heard advertising.
    var bonjourServiceTypes: Set<String> = []
    /// The hardware model a device publishes in its Bonjour TXT record,
    /// e.g. "MacBookPro18,3" or "AppleTV6,2".
    var model: String?
    /// The TTL of the host's ping reply, which starts at a value that
    /// varies by operating system. Nil when the host never answered a ping.
    var ttl: Int?
    /// Whether the host answered a NetBIOS node-status query.
    var respondsToNetBIOS = false
}

extension ScanHost {

    /// Ports a quick-connect action exists for, in the order they should be
    /// listed in the menu.
    static let connectProtocols: [(port: Int, name: String)] = [
        (80, "HTTP"),
        (443, "HTTPS"),
        (22, "SSH"),
        (23, "Telnet")
    ]

    /// Every port the scan probes: the connectable ones, then the ones that
    /// only serve to recognise a kind of device (`DeviceTypeClassifier`).
    static let probedPorts: [(port: Int, name: String)] = connectProtocols + [
        (445, "SMB"),
        (548, "AFP"),
        (631, "IPP"),
        (9100, "RAW"),
        (5555, "ADB"),
        (62078, "iOS")
    ]

    /// Names of the protocols whose port answered, in display order.
    var openProtocolNames: [String] {
        Self.probedPorts.filter { openPorts.contains($0.port) }.map(\.name)
    }

    /// The MAC address's registered vendor. Derived on demand rather than
    /// stored, since it's a pure function of a field the scan already fills.
    var vendor: String? {
        macAddress.flatMap(MACVendorDatabase.vendor(forMACAddress:))
    }
}

/// Where a scanned host's name came from.
enum HostnameSource {
    /// The system resolver: unicast DNS, or mDNS for `.local` names.
    case resolver
    /// A NetBIOS node-status query answered by the host itself.
    case netBIOS
}

/// Performs a ping sweep across an interface's subnet, reads MAC addresses
/// from the ARP table for hosts that respond, and resolves hostnames for
/// them. Reports progress and discoveries incrementally so a window can
/// update live while the scan runs.
final class NetworkScanner {

    private static let maxHostsPerScan = 1024
    private static let maxConcurrentPings = 24
    /// How long to wait for an ARP exchange after poking a silent host.
    private static let arpSettleSeconds: TimeInterval = 0.4
    static let wellKnownPorts: [UInt16] = ScanHost.probedPorts.map { UInt16($0.port) }

    /// Read from the sweep, hostname, and port queues while the main thread
    /// writes it, so it needs its own lock rather than bare access.
    private var cancelled = false
    private let cancelLock = NSLock()
    private let hostnameQueue = DispatchQueue(label: "IPChange.NetworkScanner.hostname", attributes: .concurrent)
    private let portsQueue = DispatchQueue(label: "IPChange.NetworkScanner.ports", attributes: .concurrent)

    private var isCancelled: Bool {
        get {
            cancelLock.lock()
            defer { cancelLock.unlock() }
            return cancelled
        }
        set {
            cancelLock.lock()
            cancelled = newValue
            cancelLock.unlock()
        }
    }

    func cancel() {
        isCancelled = true
    }

    /// - Parameters:
    ///   - onProgress: called on the main thread as hosts are tested.
    ///   - onHostFound: called on the main thread as soon as a host answers
    ///     a ping (MAC address included if the ARP table already has it;
    ///     hostname is filled in later via `onHostnameResolved`).
    ///   - onHostnameResolved: called on the main thread once a name is
    ///     found for a previously-found host, with the source that produced
    ///     it (the system resolver, or a NetBIOS node-status query).
    ///   - onPortsResolved: called on the main thread once at least one of
    ///     `wellKnownPorts` is confirmed open on a previously-found host.
    ///   - completion: called on the main thread once every host has been
    ///     tested (or the scan was cancelled).
    func scan(
        interfaceIPAddress: String,
        subnetMask: String,
        bsdName: String,
        onProgress: @escaping (_ tested: Int, _ total: Int, _ found: Int) -> Void,
        onHostFound: @escaping (ScanHost) -> Void,
        onHostnameResolved: @escaping (_ ipAddress: String, _ hostname: String, _ source: HostnameSource) -> Void,
        onPortsResolved: @escaping (_ ipAddress: String, _ openPorts: Set<Int>) -> Void,
        completion: @escaping () -> Void
    ) {
        isCancelled = false

        guard let subnet = IPv4Subnet(ipAddress: interfaceIPAddress, subnetMask: subnetMask) else {
            completion()
            return
        }

        let hosts = subnet.hostAddresses(limit: Self.maxHostsPerScan).filter { $0 != interfaceIPAddress }
        let total = hosts.count
        guard total > 0 else {
            completion()
            return
        }

        var tested = 0
        var found = 0
        let counterLock = NSLock()
        let semaphore = DispatchSemaphore(value: Self.maxConcurrentPings)
        let group = DispatchGroup()
        let sweepQueue = DispatchQueue(label: "IPChange.NetworkScanner.sweep", attributes: .concurrent)

        for host in hosts {
            group.enter()
            sweepQueue.async { [weak self] in
                semaphore.wait()
                defer {
                    semaphore.signal()
                    group.leave()
                }
                guard let self, !self.isCancelled else { return }

                // A host that drops ICMP is still on the network, and
                // answering ARP is not optional for it.
                let (replied, ttl) = Self.ping(host, on: bsdName)
                var macAddress = Self.arpLookup(host, on: bsdName)
                if !replied && macAddress == nil {
                    Self.provokeARPResolution(host, on: bsdName)
                    macAddress = Self.arpLookup(host, on: bsdName)
                }
                let reachable = replied || macAddress != nil

                counterLock.lock()
                tested += 1
                if reachable { found += 1 }
                let testedSnapshot = tested
                let foundSnapshot = found
                counterLock.unlock()

                DispatchQueue.main.async { onProgress(testedSnapshot, total, foundSnapshot) }

                guard reachable, !self.isCancelled else { return }

                var scanHost = ScanHost(ipAddress: host, macAddress: macAddress, hostname: nil)
                scanHost.ttl = ttl
                DispatchQueue.main.async { onHostFound(scanHost) }

                self.hostnameQueue.async {
                    guard !self.isCancelled else { return }
                    // The system resolver first (unicast DNS and mDNS), then
                    // NetBIOS for the Windows machines, NAS boxes and
                    // printers that publish a name through neither.
                    var source = HostnameSource.resolver
                    var hostname = Self.resolveHostname(host)
                    if hostname == nil {
                        hostname = NetBIOSNameQuery.name(of: host, on: bsdName)
                        source = .netBIOS
                    }
                    guard !self.isCancelled, let hostname else { return }
                    DispatchQueue.main.async { onHostnameResolved(host, hostname, source) }
                }

                self.portsQueue.async {
                    guard !self.isCancelled else { return }
                    let openPorts = Set(
                        Self.wellKnownPorts
                            .filter { Self.isPortOpen(host, port: $0, on: bsdName) }
                            .map { Int($0) }
                    )
                    guard !self.isCancelled, !openPorts.isEmpty else { return }
                    DispatchQueue.main.async { onPortsResolved(host, openPorts) }
                }
            }
        }

        group.notify(queue: .main) {
            completion()
        }
    }

    // MARK: - Private helpers

    /// Bound to the interface being scanned with `-b`: two interfaces can
    /// sit on the same subnet, and an unbound ping would go out whichever
    /// one the routing table prefers — reporting that interface's
    /// neighbours as if they were on this one.
    private static func ping(_ host: String, on bsdName: String) -> (replied: Bool, ttl: Int?) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/sbin/ping")
        process.arguments = ["-n", "-o", "-b", bsdName, "-c", "1", "-t", "1", host]

        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice

        do {
            try process.run()
        } catch {
            return (false, nil)
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { return (false, nil) }

        let output = String(data: data, encoding: .utf8) ?? ""
        return (true, timeToLive(inPingOutput: output))
    }

    /// Reads the TTL out of a ping reply line. It's free information the
    /// sweep already receives, and it narrows down the operating system:
    /// replies start at 64 on Unix-like systems, 128 on Windows, 255 on
    /// most network equipment.
    static func timeToLive(inPingOutput output: String) -> Int? {
        guard let match = output.firstMatch(of: #/ttl=(\d{1,3})/#) else { return nil }
        return Int(match.1)
    }

    /// Makes a host that ignores ping resolve on the network anyway: a
    /// datagram sent to it forces the kernel to ARP for its address, and a
    /// device cannot answer ARP without revealing itself. This is what
    /// finds the Windows machines whose firewall drops ICMP by default.
    private static func provokeARPResolution(_ host: String, on bsdName: String) {
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = UInt16(9).bigEndian          // discard, reliably closed
        guard inet_pton(AF_INET, host, &address.sin_addr) == 1 else { return }

        let sock = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard sock >= 0 else { return }
        defer { Darwin.close(sock) }

        var interfaceIndex = if_nametoindex(bsdName)
        guard interfaceIndex != 0,
              setsockopt(
                  sock, IPPROTO_IP, IP_BOUND_IF,
                  &interfaceIndex, socklen_t(MemoryLayout<UInt32>.size)
              ) == 0 else {
            return
        }

        var payload: UInt8 = 0
        _ = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrPointer in
                sendto(sock, &payload, 1, 0, sockaddrPointer, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        // Give the ARP exchange time to complete before the table is read.
        Thread.sleep(forTimeInterval: arpSettleSeconds)
    }

    /// The ARP table lists an address once per interface that resolved it,
    /// so the entry is matched to the interface being scanned.
    private static func arpLookup(_ host: String, on bsdName: String) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/arp")
        process.arguments = ["-n", host]

        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice

        do {
            try process.run()
        } catch {
            return nil
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()

        guard let output = String(data: data, encoding: .utf8) else { return nil }
        return IPConflictDetector.macAddress(inARPOutput: output, on: bsdName)
    }

    /// Checks whether a TCP port accepts connections, via a non-blocking
    /// `connect()` bounded by `poll()` rather than waiting out the OS's
    /// full connect timeout (tens of seconds) on filtered ports.
    private static func isPortOpen(
        _ host: String,
        port: UInt16,
        on bsdName: String,
        timeoutSeconds: Double = 0.3
    ) -> Bool {
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        guard inet_pton(AF_INET, host, &address.sin_addr) == 1 else { return false }

        let sock = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP)
        guard sock >= 0 else { return false }
        defer { Darwin.close(sock) }

        // Same reason the ping is bound: without this the connection would
        // follow the routing table, which may pick another interface sharing
        // the subnet.
        var interfaceIndex = if_nametoindex(bsdName)
        guard interfaceIndex != 0,
              setsockopt(
                  sock,
                  IPPROTO_IP,
                  IP_BOUND_IF,
                  &interfaceIndex,
                  socklen_t(MemoryLayout<UInt32>.size)
              ) == 0 else {
            return false
        }

        let flags = fcntl(sock, F_GETFL, 0)
        _ = fcntl(sock, F_SETFL, flags | O_NONBLOCK)

        let connectResult = withUnsafePointer(to: &address) { pointer -> Int32 in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrPointer in
                connect(sock, sockaddrPointer, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        if connectResult == 0 { return true }
        guard errno == EINPROGRESS else { return false }

        var pollDescriptor = pollfd(fd: sock, events: Int16(POLLOUT), revents: 0)
        guard poll(&pollDescriptor, 1, Int32(timeoutSeconds * 1000)) > 0 else { return false }

        var socketError: Int32 = 0
        var errorLength = socklen_t(MemoryLayout<Int32>.size)
        getsockopt(sock, SOL_SOCKET, SO_ERROR, &socketError, &errorLength)
        return socketError == 0
    }

    /// Reverse-resolves a hostname for a local IPv4 address. macOS routes
    /// both unicast DNS and multicast DNS (Bonjour, `.local` names) through
    /// the same system resolver, so a plain `getnameinfo` call is enough to
    /// pick up mDNS-advertised hostnames for hosts on the local subnet.
    private static func resolveHostname(_ ipAddress: String) -> String? {
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        guard inet_pton(AF_INET, ipAddress, &address.sin_addr) == 1 else { return nil }

        var hostBuffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        let result = withUnsafePointer(to: &address) { pointer -> Int32 in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrPointer in
                getnameinfo(
                    sockaddrPointer,
                    socklen_t(MemoryLayout<sockaddr_in>.size),
                    &hostBuffer,
                    socklen_t(hostBuffer.count),
                    nil,
                    0,
                    NI_NAMEREQD
                )
            }
        }
        guard result == 0 else { return nil }
        let name = String(cString: hostBuffer)
        return name.isEmpty ? nil : name
    }
}
