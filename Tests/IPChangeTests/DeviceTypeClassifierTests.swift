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

    /// A model the device published for itself beats every category.
    func testPublishedModelWins() {
        let result = DeviceTypeClassifier.deviceType(
            for: host(ports: [62078], bonjour: ["_device-info._tcp."], model: "MacBookPro18,3")
        )
        XCTAssertEqual(result, "MacBookPro18,3")
    }

    func testTTLIsTheLastResort() {
        XCTAssertEqual(DeviceTypeClassifier.deviceType(for: host(ttl: 128)), "Windows ?")
        XCTAssertEqual(DeviceTypeClassifier.deviceType(for: host(ttl: 64)), "Unix / macOS / mobile ?")
        // A port is better evidence than a TTL.
        XCTAssertEqual(DeviceTypeClassifier.deviceType(for: host(ports: [62078], ttl: 64)), "iPhone / iPad ?")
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
        XCTAssertEqual(DeviceTypeClassifier.deviceType(for: host(ports: [62078])), "iPhone / iPad ?")
    }

    func testAnnouncedTypeIsNotMarkedAsAGuess() {
        let result = DeviceTypeClassifier.deviceType(for: host(bonjour: ["_googlecast._tcp."]))
        XCTAssertEqual(result, "Chromecast / Android TV")
        XCTAssertFalse(result?.hasSuffix("?") ?? true)
    }

    func testAnnouncementWinsOverAnOpenPort() {
        let result = DeviceTypeClassifier.deviceType(
            for: host(ports: [62078, 9100], bonjour: ["_printer._tcp."])
        )
        XCTAssertEqual(result, "Printer")
    }

    func testPortWinsOverVendor() {
        let result = DeviceTypeClassifier.deviceType(for: host(ports: [9100], mac: "b8:27:eb:1:2:3"))
        XCTAssertEqual(result, "Printer ?")
    }

    func testVendorAloneIsEnoughForSomeDevices() {
        XCTAssertEqual(
            DeviceTypeClassifier.deviceType(for: host(mac: "b8:27:eb:1:2:3")),
            "Raspberry Pi ?"
        )
    }

    func testNetBIOSAloneSuggestsWindows() {
        XCTAssertEqual(DeviceTypeClassifier.deviceType(for: host(netBIOS: true)), "Windows ?")
    }

    func testAndroidIsOnlyRecognizedWhenItAnnouncesOrListens() {
        XCTAssertEqual(DeviceTypeClassifier.deviceType(for: host(ports: [5555])), "Android ?")
        XCTAssertEqual(
            DeviceTypeClassifier.deviceType(for: host(bonjour: ["_adb-tls-connect._tcp."])),
            "Android"
        )
        // A phone with a private MAC address and nothing listening stays
        // unidentified, which is the normal case for Android.
        XCTAssertNil(DeviceTypeClassifier.deviceType(for: host(mac: "ea:1d:93:5e:e5:94")))
    }

    func testNoSignalsMeansNoType() {
        XCTAssertNil(DeviceTypeClassifier.deviceType(for: host()))
        XCTAssertNil(DeviceTypeClassifier.deviceType(for: host(ports: [80, 443])))
    }
}
