import XCTest
@testable import IP_Change

final class MACVendorDatabaseTests: XCTestCase {

    func testResolvesKnownVendor() {
        XCTAssertEqual(MACVendorDatabase.vendor(forMACAddress: "B8:27:EB:12:34:56"), "Raspberry Pi Foundation")
        XCTAssertEqual(MACVendorDatabase.vendor(forMACAddress: "3C:07:54:AA:BB:CC"), "Apple, Inc.")
    }

    func testIsCaseInsensitive() {
        XCTAssertEqual(MACVendorDatabase.vendor(forMACAddress: "b8:27:eb:12:34:56"), "Raspberry Pi Foundation")
    }

    /// `arp` prints octets without leading zeros, which is the form the
    /// scanner actually hands over.
    func testPadsOctetsMissingALeadingZero() {
        XCTAssertEqual(MACVendorDatabase.vendor(forMACAddress: "0:11:22:3:4:5"), "CIMSYS Inc")
    }

    func testReturnsNilForUnregisteredPrefix() {
        XCTAssertNil(MACVendorDatabase.vendor(forMACAddress: "02:00:00:00:00:01"))
    }

    func testReturnsNilForMalformedAddress() {
        XCTAssertNil(MACVendorDatabase.vendor(forMACAddress: "not-a-mac"))
        XCTAssertNil(MACVendorDatabase.vendor(forMACAddress: "B8:27"))
        XCTAssertNil(MACVendorDatabase.vendor(forMACAddress: "B8:27:ZZ:12:34:56"))
        XCTAssertNil(MACVendorDatabase.vendor(forMACAddress: "B8:27::12:34:56"))
    }
}
