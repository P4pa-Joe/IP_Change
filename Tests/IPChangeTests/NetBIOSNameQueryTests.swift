import XCTest
@testable import IP_Change

final class NetBIOSNameQueryTests: XCTestCase {

    // MARK: - Request encoding

    func testRequestAsksForTheWildcardNameTable() {
        let request = [UInt8](NetBIOSNameQuery.nodeStatusRequest(transactionID: 0xABCD))

        XCTAssertEqual(request.count, 50)
        XCTAssertEqual(Array(request[0..<4]), [0xAB, 0xCD, 0x00, 0x00])
        XCTAssertEqual(Array(request[4..<6]), [0x00, 0x01], "exactly one question")
        XCTAssertEqual(request[12], 0x20, "encoded name length")

        // "*" padded with nulls, each byte split into two nibbles offset by "A".
        let encodedName = String(bytes: request[13..<45], encoding: .ascii)
        XCTAssertEqual(encodedName, "CK" + String(repeating: "A", count: 30))

        XCTAssertEqual(Array(request[45...]), [0x00, 0x00, 0x21, 0x00, 0x01], "NBSTAT, class IN")
    }

    // MARK: - Response parsing

    /// Builds a node status reply carrying the given 15-character names,
    /// each with its suffix byte and flags.
    private func response(entries: [(name: String, suffix: UInt8, flags: UInt16)]) -> Data {
        var bytes = [UInt8](repeating: 0, count: 12)
        bytes.append(0x20)
        bytes.append(contentsOf: [UInt8](repeating: UInt8(ascii: "A"), count: 32))
        bytes.append(0x00)
        bytes.append(contentsOf: [0x00, 0x21, 0x00, 0x01])        // type, class
        bytes.append(contentsOf: [0x00, 0x00, 0x00, 0x00])        // TTL
        bytes.append(contentsOf: [0x00, 0x00])                    // length, unchecked
        bytes.append(UInt8(entries.count))

        for entry in entries {
            let padded = entry.name.padding(toLength: 15, withPad: " ", startingAt: 0)
            bytes.append(contentsOf: Array(padded.utf8))
            bytes.append(entry.suffix)
            bytes.append(contentsOf: [UInt8(entry.flags >> 8), UInt8(entry.flags & 0xFF)])
        }
        return Data(bytes)
    }

    func testReadsTheUniqueWorkstationName() {
        let data = response(entries: [("TRUENAS", 0x00, 0x0400)])
        XCTAssertEqual(NetBIOSNameQuery.workstationName(inNodeStatusResponse: data), "TRUENAS")
    }

    /// The workgroup is published with the same suffix but the group bit
    /// set; naming a host after its workgroup would be wrong.
    func testSkipsGroupNames() {
        let data = response(entries: [
            ("WORKGROUP", 0x00, 0x8400),
            ("TRUENAS", 0x00, 0x0400)
        ])
        XCTAssertEqual(NetBIOSNameQuery.workstationName(inNodeStatusResponse: data), "TRUENAS")
    }

    func testSkipsServiceSuffixes() {
        let data = response(entries: [
            ("TRUENAS", 0x20, 0x0400),
            ("TRUENAS-PC", 0x00, 0x0400)
        ])
        XCTAssertEqual(NetBIOSNameQuery.workstationName(inNodeStatusResponse: data), "TRUENAS-PC")
    }

    func testReturnsNilWhenOnlyGroupNamesAreReported() {
        let data = response(entries: [("WORKGROUP", 0x00, 0x8400)])
        XCTAssertNil(NetBIOSNameQuery.workstationName(inNodeStatusResponse: data))
    }

    func testReturnsNilForTruncatedOrEmptyData() {
        XCTAssertNil(NetBIOSNameQuery.workstationName(inNodeStatusResponse: Data()))
        let truncated = response(entries: [("TRUENAS", 0x00, 0x0400)]).dropLast(6)
        XCTAssertNil(NetBIOSNameQuery.workstationName(inNodeStatusResponse: truncated))
    }
}

final class BonjourAddressTests: XCTestCase {

    private func ipv4Data(_ address: String, port: UInt16 = 445) -> Data {
        var socketAddress = sockaddr_in()
        socketAddress.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        socketAddress.sin_family = sa_family_t(AF_INET)
        socketAddress.sin_port = port.bigEndian
        inet_pton(AF_INET, address, &socketAddress.sin_addr)
        return withUnsafeBytes(of: socketAddress) { Data($0) }
    }

    private func ipv6Data() -> Data {
        var socketAddress = sockaddr_in6()
        socketAddress.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
        socketAddress.sin6_family = sa_family_t(AF_INET6)
        return withUnsafeBytes(of: socketAddress) { Data($0) }
    }

    func testKeepsIPv4AndDropsIPv6() {
        let addresses = [ipv6Data(), ipv4Data("192.168.10.253"), ipv4Data("10.0.0.4")]
        XCTAssertEqual(
            BonjourDirectory.ipv4Addresses(in: addresses),
            ["192.168.10.253", "10.0.0.4"]
        )
    }

    func testEmptyWhenNoIPv4IsPublished() {
        XCTAssertEqual(BonjourDirectory.ipv4Addresses(in: [ipv6Data()]), [])
    }
}

final class BonjourTXTRecordTests: XCTestCase {

    private func txtRecord(_ entries: [String: String]) -> Data {
        NetService.data(fromTXTRecord: entries.mapValues { Data($0.utf8) })
    }

    func testReadsTheAppleModel() {
        XCTAssertEqual(
            BonjourDirectory.model(inTXTRecord: txtRecord(["model": "AppleTV6,2"])),
            "AppleTV6,2"
        )
    }

    /// Apple appends enclosure details to the model with an "@".
    func testStripsEnclosureDetailsFromTheModel() {
        XCTAssertEqual(
            BonjourDirectory.model(inTXTRecord: txtRecord(["model": "MacPro7,1@ECOLOR=226,226,224"])),
            "MacPro7,1"
        )
    }

    /// Printers publish their model under "ty" instead.
    func testFallsBackToThePrinterModelKey() {
        XCTAssertEqual(
            BonjourDirectory.model(inTXTRecord: txtRecord(["ty": "HP LaserJet M402n"])),
            "HP LaserJet M402n"
        )
    }

    func testNilWhenNoModelIsPublished() {
        XCTAssertNil(BonjourDirectory.model(inTXTRecord: txtRecord(["rp": "printers/x"])))
        XCTAssertNil(BonjourDirectory.model(inTXTRecord: txtRecord(["model": ""])))
    }

    /// A TXT record may carry a bare key with no value — reading it as Data
    /// without care traps, which would take the whole app down mid-scan.
    func testSurvivesAValuelessKey() {
        let record = NetService.data(fromTXTRecord: ["model": Data(), "flag": Data()])
        XCTAssertNil(BonjourDirectory.model(inTXTRecord: record))
    }
}

final class BonjourServiceNameTests: XCTestCase {

    /// AirPlay prefixes the device name with its MAC address.
    func testStripsTheMACAddressPrefix() {
        XCTAssertEqual(
            BonjourDirectory.displayName(forServiceName: "2A3D3A6E5DDD@MacBook Pro de Olivier (2)"),
            "MacBook Pro de Olivier (2)"
        )
    }

    func testKeepsPlainNamesUntouched() {
        for name in ["dpf-data", "HP LaserJet M402n", "Brother HL-L2370DN series [3c2af46e0190]"] {
            XCTAssertEqual(BonjourDirectory.displayName(forServiceName: name), name)
        }
    }

    /// Only a genuine 12-digit MAC prefix counts; an "@" in a name is fine.
    func testLeavesOtherAtSignsAlone() {
        XCTAssertEqual(
            BonjourDirectory.displayName(forServiceName: "olivier@maison"),
            "olivier@maison"
        )
    }
}
