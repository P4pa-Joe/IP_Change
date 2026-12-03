import Foundation

/// Works out what kind of device a scanned host is, from what the scan
/// already collected: the Bonjour services it advertises, the ports that
/// answered, whether it replied to NetBIOS, and its MAC address vendor.
///
/// A type the device announced itself is reported as-is. A type merely
/// deduced from an open port or a vendor name is suffixed with "?", since
/// a listening port is evidence, not proof.
enum DeviceTypeClassifier {

    static let inferenceMarker = " ?"

    /// Bonjour service types that name a kind of device outright, most
    /// specific first.
    private static let announcedTypes: [(serviceType: String, deviceType: String)] = [
        ("_apple-mobdev2._tcp.", "iPhone / iPad"),
        ("_googlecast._tcp.", "Chromecast / Android TV"),
        ("_androidtvremote2._tcp.", "Android TV"),
        ("_adb-tls-connect._tcp.", "Android"),
        ("_pdl-datastream._tcp.", "Printer"),
        ("_printer._tcp.", "Printer"),
        ("_ipp._tcp.", "Printer"),
        ("_airplay._tcp.", "AirPlay device"),
        ("_raop._tcp.", "AirPlay speaker"),
        ("_spotify-connect._tcp.", "Speaker"),
        ("_homekit._tcp.", "HomeKit accessory"),
        ("_afpovertcp._tcp.", "Mac"),
        ("_workstation._tcp.", "Computer"),
        ("_smb._tcp.", "Computer / NAS")
    ]

    /// Ports that give a device away, most specific first. 62078 is iOS's
    /// lockdown service, which only an iPhone or iPad runs.
    private static let portTypes: [(port: Int, deviceType: String)] = [
        (62078, "iPhone / iPad"),
        (5555, "Android"),
        (9100, "Printer"),
        (631, "Printer"),
        (548, "Mac")
    ]

    /// Vendor names that settle the question on their own.
    private static let vendorTypes: [(fragment: String, deviceType: String)] = [
        ("raspberry pi", "Raspberry Pi"),
        ("synology", "NAS"),
        ("qnap", "NAS"),
        ("brother", "Printer"),
        ("seiko epson", "Printer"),
        ("canon", "Printer"),
        ("lexmark", "Printer"),
        ("zebra", "Printer"),
        ("ubiquiti", "Network equipment"),
        ("cisco", "Network equipment"),
        ("tp-link", "Network equipment"),
        ("netgear", "Network equipment")
    ]

    /// Initial TTL values, and what they say about the sender. A reply's
    /// TTL has been decremented once per router it crossed, so a value just
    /// below one of these is the same system a hop or two away.
    private static let ttlTypes: [(initial: Int, deviceType: String)] = [
        (32, "Embedded device"),
        (64, "Unix / macOS / mobile"),
        (128, "Windows"),
        (255, "Network device")
    ]

    static func deviceType(for host: ScanHost) -> String? {
        // A model the device published names it better than any category.
        if let model = host.model, !model.isEmpty {
            return model
        }
        if let announced = announcedTypes.first(where: { host.bonjourServiceTypes.contains($0.serviceType) }) {
            return announced.deviceType
        }
        if let byPort = portTypes.first(where: { host.openPorts.contains($0.port) }) {
            return byPort.deviceType + inferenceMarker
        }
        if let vendor = host.vendor?.lowercased(),
           let byVendor = vendorTypes.first(where: { vendor.contains($0.fragment) }) {
            return byVendor.deviceType + inferenceMarker
        }
        // Answering NetBIOS without any of the above is the signature of a
        // Windows machine; a NAS or a Mac sharing over SMB would have been
        // caught by its Bonjour announcement or its AFP port first.
        if host.respondsToNetBIOS {
            return "Windows" + inferenceMarker
        }
        if let family = operatingSystemFamily(forTTL: host.ttl) {
            return family + inferenceMarker
        }
        return nil
    }

    /// Maps a reply TTL to the operating system family that uses it,
    /// tolerating up to a few router hops.
    static func operatingSystemFamily(forTTL ttl: Int?) -> String? {
        guard let ttl, ttl > 0 else { return nil }
        for entry in ttlTypes where ttl <= entry.initial && ttl > entry.initial - 8 {
            return entry.deviceType
        }
        return nil
    }
}
