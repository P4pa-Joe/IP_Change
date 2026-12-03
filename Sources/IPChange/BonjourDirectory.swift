import Foundation

/// Listens for Bonjour service announcements and maps the advertising
/// device's IPv4 address to the friendly name it publishes.
///
/// This is the name a device chooses for itself — "Salon TV", "HP LaserJet"
/// — which is often published even when the device registers nothing in DNS
/// and answers no reverse lookup. Browsing is passive: it only listens to
/// announcements already on the network.
final class BonjourDirectory: NSObject {

    /// The service types worth browsing: enough to cover Macs, printers,
    /// TVs and speakers without opening a browser per type for everything
    /// in the registry.
    static let serviceTypes = [
        "_device-info._tcp.",
        "_apple-mobdev2._tcp.",
        "_adb-tls-connect._tcp.",
        "_androidtvremote2._tcp.",
        "_workstation._tcp.",
        "_smb._tcp.",
        "_afpovertcp._tcp.",
        "_ssh._tcp.",
        "_http._tcp.",
        "_ipp._tcp.",
        "_printer._tcp.",
        "_pdl-datastream._tcp.",
        "_airplay._tcp.",
        "_raop._tcp.",
        "_googlecast._tcp.",
        "_spotify-connect._tcp.",
        "_homekit._tcp."
    ]

    private static let resolveTimeout: TimeInterval = 5

    /// Called on the main thread with an IPv4 address, the name the device
    /// advertises for it, the service type it was heard on, and the
    /// hardware model from its TXT record when it published one.
    var onServiceFound: ((
        _ ipAddress: String,
        _ name: String,
        _ serviceType: String,
        _ model: String?
    ) -> Void)?

    private var browsers: [NetServiceBrowser] = []
    /// Services are kept alive while they resolve; a dropped NetService
    /// stops resolving and never calls back.
    private var resolving: Set<NetService> = []

    func start() {
        guard browsers.isEmpty else { return }

        for type in Self.serviceTypes {
            let browser = NetServiceBrowser()
            browser.delegate = self
            browser.schedule(in: .main, forMode: .common)
            browser.searchForServices(ofType: type, inDomain: "local.")
            browsers.append(browser)
        }
    }

    func stop() {
        browsers.forEach { $0.stop() }
        browsers = []
        resolving.forEach { $0.stop() }
        resolving = []
    }

    /// Cleans up a service instance name for display. AirPlay and AirPlay
    /// audio prefix the device's name with its MAC address, as in
    /// "2A3D3A6E5DDD@MacBook Pro de Olivier" — the part after the "@" is
    /// the name its owner actually gave it.
    static func displayName(forServiceName serviceName: String) -> String {
        let name = serviceName.trimmingCharacters(in: .whitespaces)
        guard let match = name.firstMatch(of: #/^[0-9A-Fa-f]{12}@(.+)$/#) else {
            return name
        }
        return String(match.1).trimmingCharacters(in: .whitespaces)
    }

    /// Reads the hardware model a service publishes in its TXT record.
    /// Apple devices put it under "model" (`MacBookPro18,3`, `AppleTV6,2`),
    /// printers under "ty" (`HP LaserJet M402n`), which is the closest
    /// equivalent they publish.
    static func model(inTXTRecord data: Data) -> String? {
        // Bridged as an NSDictionary on purpose: a TXT record may carry a
        // key with no value at all, which the Swift [String: Data] view
        // represents as NSNull and traps on when read.
        let entries = NetService.dictionary(fromTXTRecord: data) as NSDictionary
        for key in ["model", "ty", "usb_MDL"] {
            guard let value = entries[key] as? Data,
                  let raw = String(data: value, encoding: .utf8) else {
                continue
            }
            // Apple appends enclosure details to the model itself, as in
            // "MacPro7,1@ECOLOR=226,226,224"; only the model is wanted.
            let text = raw.split(separator: "@").first.map(String.init)?
                .trimmingCharacters(in: .whitespaces) ?? ""
            guard !text.isEmpty else { continue }
            return text
        }
        return nil
    }

    /// Pulls the IPv4 addresses out of a resolved service's socket
    /// addresses, ignoring the IPv6 ones a device may also publish.
    static func ipv4Addresses(in addresses: [Data]) -> [String] {
        addresses.compactMap { data in
            data.withUnsafeBytes { buffer -> String? in
                guard let pointer = buffer.baseAddress?.assumingMemoryBound(to: sockaddr.self),
                      pointer.pointee.sa_family == sa_family_t(AF_INET) else {
                    return nil
                }
                var address = pointer.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee }
                var text = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
                guard inet_ntop(AF_INET, &address.sin_addr, &text, socklen_t(text.count)) != nil else {
                    return nil
                }
                return String(cString: text)
            }
        }
    }
}

// MARK: - NetServiceBrowserDelegate

extension BonjourDirectory: NetServiceBrowserDelegate {

    func netServiceBrowser(_ browser: NetServiceBrowser, didFind service: NetService, moreComing: Bool) {
        service.delegate = self
        resolving.insert(service)
        service.resolve(withTimeout: Self.resolveTimeout)
    }
}

// MARK: - NetServiceDelegate

extension BonjourDirectory: NetServiceDelegate {

    func netServiceDidResolveAddress(_ service: NetService) {
        defer { resolving.remove(service) }

        let name = Self.displayName(forServiceName: service.name)
        guard !name.isEmpty, let addresses = service.addresses else { return }

        let model = service.txtRecordData().flatMap { Self.model(inTXTRecord: $0) }
        for ipAddress in Self.ipv4Addresses(in: addresses) {
            onServiceFound?(ipAddress, name, service.type, model)
        }
    }

    func netService(_ service: NetService, didNotResolve errorDict: [String: NSNumber]) {
        resolving.remove(service)
    }
}
