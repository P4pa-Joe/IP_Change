import XCTest
@testable import IP_Change

final class DeviceTypeClassifierTests: XCTestCase {

    private func host(
        ports: Set<Int> = [],
        bonjour: Set<String> = [],
        mac: String? = nil,
        netBIOS: Bool = false,
        model: String? = nil,
        ttl: Int? = nil
    ) -> ScanHost {
        var host = ScanHost(ipAddress: "192.168.10.63", macAddress: mac, hostname: nil)
        host.openPorts = ports
        host.bonjourServiceTypes = bonjour
        host.respondsToNetBIOS = netBIOS
        host.model = model
        host.ttl = ttl
        return host
    }

    /// A model the device published for itself beats every category, but
    /// the board revision numbers are not worth reading.
    func testPublishedModelWinsAndIsSpelledOut() {
        let result = DeviceTypeClassifier.deviceType(
            for: host(ports: [62078], bonjour: ["_device-info._tcp."], model: "MacBookPro18,3")
        )
        XCTAssertEqual(result, "MacBook Pro")
    }

    func testAppleIdentifiersBecomeProductNames() {
        let expected = [
            "MacBookPro18,3": "MacBook Pro",
            "MacBookAir10,1": "MacBook Air",
            "Macmini9,1": "Mac mini",
            "MacPro7,1": "Mac Pro",
            "iMac21,1": "iMac",
            "iMacPro1,1": "iMac Pro",
            "Mac14,6": "Mac",
            "AppleTV6,2": "Apple TV",
            "AudioAccessory5,1": "HomePod",
            "iPhone14,2": "iPhone",
            "iPad13,1": "iPad",
            "Watch6,1": "Apple Watch"
        ]
        for (model, product) in expected {
            XCTAssertEqual(DeviceTypeClassifier.productName(forModel: model), product, model)
        }
    }

    /// A printer publishes a name people already read; leave it alone.
    func testNonIdentifierModelsAreKept() {
        XCTAssertEqual(
            DeviceTypeClassifier.productName(forModel: "HP LaserJet M402n"),
            "HP LaserJet M402n"
        )
        XCTAssertEqual(DeviceTypeClassifier.productName(forModel: "Canon MF460 Series"), "Canon MF460 Series")
    }

    /// An identifier from a vendor with no entry still loses its revision.
    func testUnknownIdentifierKeepsOnlyItsPrefix() {
        XCTAssertEqual(DeviceTypeClassifier.productName(forModel: "Thing3,14"), "Thing")
    }

    func testTTLIsTheLastResort() {
        XCTAssertEqual(DeviceTypeClassifier.deviceType(for: host(ttl: 128)), "Windows")
        XCTAssertEqual(DeviceTypeClassifier.deviceType(for: host(ttl: 64)), "Unix / macOS / mobile")
        // A port is better evidence than a TTL.
        XCTAssertEqual(DeviceTypeClassifier.deviceType(for: host(ports: [62078], ttl: 64)), "iPhone / iPad")
    }

    func testTTLToleratesRouterHops() {
        XCTAssertEqual(DeviceTypeClassifier.operatingSystemFamily(forTTL: 64), "Unix / macOS / mobile")
        XCTAssertEqual(DeviceTypeClassifier.operatingSystemFamily(forTTL: 62), "Unix / macOS / mobile")
        XCTAssertEqual(DeviceTypeClassifier.operatingSystemFamily(forTTL: 125), "Windows")
        XCTAssertEqual(DeviceTypeClassifier.operatingSystemFamily(forTTL: 250), "Network device")
        // Too far below any starting value to attribute.
        XCTAssertNil(DeviceTypeClassifier.operatingSystemFamily(forTTL: 40))
        XCTAssertNil(DeviceTypeClassifier.operatingSystemFamily(forTTL: nil))
    }

    /// iOS's lockdown service on 62078 is the one reliable sign of an
    /// iPhone or iPad, which otherwise publishes nothing at all.
    func testPortIdentifiesAnIOSDevice() {
        XCTAssertEqual(DeviceTypeClassifier.deviceType(for: host(ports: [62078])), "iPhone / iPad")
    }

    func testAnnouncedTypeIsReportedAsIs() {
        XCTAssertEqual(
            DeviceTypeClassifier.deviceType(for: host(bonjour: ["_googlecast._tcp."])),
            "Chromecast / Android TV"
        )
    }

    func testAnnouncementWinsOverAnOpenPort() {
        let result = DeviceTypeClassifier.deviceType(
            for: host(ports: [62078, 9100], bonjour: ["_printer._tcp."])
        )
        XCTAssertEqual(result, "Printer")
    }

    func testPortWinsOverVendor() {
        let result = DeviceTypeClassifier.deviceType(for: host(ports: [9100], mac: "b8:27:eb:1:2:3"))
        XCTAssertEqual(result, "Printer")
    }

    func testVendorAloneIsEnoughForSomeDevices() {
        XCTAssertEqual(
            DeviceTypeClassifier.deviceType(for: host(mac: "b8:27:eb:1:2:3")),
            "Raspberry Pi"
        )
    }

    func testNetBIOSAloneSuggestsWindows() {
        XCTAssertEqual(DeviceTypeClassifier.deviceType(for: host(netBIOS: true)), "Windows")
    }

    func testAndroidIsOnlyRecognizedWhenItAnnouncesOrListens() {
        XCTAssertEqual(DeviceTypeClassifier.deviceType(for: host(ports: [5555])), "Android")
        XCTAssertEqual(
            DeviceTypeClassifier.deviceType(for: host(bonjour: ["_adb-tls-connect._tcp."])),
            "Android"
        )
        // A phone with a private MAC address and nothing listening stays
        // unidentified, which is the normal case for Android.
        XCTAssertNil(DeviceTypeClassifier.deviceType(for: host(mac: "ea:1d:93:5e:e5:94")))
    }

    /// "Computer" plus an Apple network interface is a Mac.
    func testAppleVendorNarrowsComputerToMac() {
        XCTAssertEqual(
            DeviceTypeClassifier.deviceType(for: host(bonjour: ["_smb._tcp."], mac: "3c:07:54:aa:bb:cc")),
            "Mac"
        )
        XCTAssertEqual(
            DeviceTypeClassifier.deviceType(for: host(bonjour: ["_workstation._tcp."], mac: "3c:07:54:aa:bb:cc")),
            "Mac"
        )
    }

    func testOtherVendorsStayComputer() {
        XCTAssertEqual(
            DeviceTypeClassifier.deviceType(for: host(bonjour: ["_smb._tcp."], mac: "00:11:22:33:44:55")),
            "Computer"
        )
        XCTAssertEqual(DeviceTypeClassifier.deviceType(for: host(bonjour: ["_smb._tcp."])), "Computer")
    }

    /// Only the generic label is narrowed; a printer stays a printer even
    /// with an Apple interface in it.
    func testOnlyComputerIsNarrowed() {
        XCTAssertEqual(
            DeviceTypeClassifier.deviceType(for: host(bonjour: ["_printer._tcp."], mac: "3c:07:54:aa:bb:cc")),
            "Printer"
        )
    }

    func testNoSignalsMeansNoType() {
        XCTAssertNil(DeviceTypeClassifier.deviceType(for: host()))
        XCTAssertNil(DeviceTypeClassifier.deviceType(for: host(ports: [80, 443])))
    }
}
