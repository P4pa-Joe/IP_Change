import XCTest
@testable import IP_Change

final class IPConflictDetectorTests: XCTestCase {

    private func interface(ip: String?, mask: String?) -> NetworkInterfaceInfo {
        NetworkInterfaceInfo(
            serviceName: "Ethernet",
            hardwareID: "en7",
            ipAddress: ip,
            subnetMask: mask,
            router: nil,
            configMethod: .manual
        )
    }

    // MARK: - candidateAddresses

    func testCandidatesStartJustAfterTheTakenAddress() {
        let candidates = IPConflictDetector.candidateAddresses(
            near: "192.168.1.50", subnetMask: "255.255.255.0", excluding: [], limit: 3
        )
        XCTAssertEqual(candidates, ["192.168.1.51", "192.168.1.52", "192.168.1.53"])
    }

    func testCandidatesWrapAroundSkippingNetworkAndBroadcast() {
        let candidates = IPConflictDetector.candidateAddresses(
            near: "192.168.1.253", subnetMask: "255.255.255.0", excluding: [], limit: 3
        )
        XCTAssertEqual(candidates, ["192.168.1.254", "192.168.1.1", "192.168.1.2"])
    }

    func testCandidatesSkipExcludedAddresses() {
        let candidates = IPConflictDetector.candidateAddresses(
            near: "192.168.1.253", subnetMask: "255.255.255.0", excluding: ["192.168.1.1", "192.168.1.254"], limit: 2
        )
        XCTAssertEqual(candidates, ["192.168.1.2", "192.168.1.3"])
    }

    func testCandidatesCoverWholeSmallSubnetButNeverTheTakenAddress() {
        let candidates = IPConflictDetector.candidateAddresses(
            near: "10.0.0.2", subnetMask: "255.255.255.248", excluding: [], limit: 100
        )
        XCTAssertEqual(candidates, ["10.0.0.3", "10.0.0.4", "10.0.0.5", "10.0.0.6", "10.0.0.1"])
    }

    func testNoCandidatesWithoutUsableHosts() {
        XCTAssertEqual(
            IPConflictDetector.candidateAddresses(near: "10.0.0.1", subnetMask: "255.255.255.254", excluding: [], limit: 10),
            []
        )
        XCTAssertEqual(
            IPConflictDetector.candidateAddresses(near: "bogus", subnetMask: "255.255.255.0", excluding: [], limit: 10),
            []
        )
    }

    // MARK: - canProbe

    func testCanProbeOnlyTheCurrentSubnet() {
        let current = interface(ip: "192.168.1.20", mask: "255.255.255.0")
        XCTAssertTrue(IPConflictDetector.canProbe("192.168.1.50", from: current))
        XCTAssertFalse(IPConflictDetector.canProbe("192.168.2.50", from: current))
    }

    func testCannotProbeWithoutACurrentAddress() {
        XCTAssertFalse(IPConflictDetector.canProbe("192.168.1.50", from: interface(ip: nil, mask: nil)))
    }

    // MARK: - macAddress(inARPOutput:on:)

    func testReadsMACAddressForTheRequestedInterface() {
        let output = """
            ? (192.168.10.1) at 4:c:ce:1c:57:9d on en0 ifscope [ethernet]
            ? (192.168.10.1) at aa:bb:cc:dd:ee:ff on en7 ifscope [ethernet]
            """
        XCTAssertEqual(IPConflictDetector.macAddress(inARPOutput: output, on: "en0"), "4:c:ce:1c:57:9d")
        XCTAssertEqual(IPConflictDetector.macAddress(inARPOutput: output, on: "en7"), "aa:bb:cc:dd:ee:ff")
        XCTAssertNil(IPConflictDetector.macAddress(inARPOutput: output, on: "en1"))
    }

    func testIncompleteARPEntryHasNoMACAddress() {
        let output = "? (192.168.10.247) at (incomplete) on en0 ifscope [ethernet]"
        XCTAssertNil(IPConflictDetector.macAddress(inARPOutput: output, on: "en0"))
    }

    /// An interface name that merely starts with the requested one must not
    /// match ("en10" is not "en1").
    func testInterfaceNameMustMatchExactly() {
        let output = "? (10.0.0.1) at aa:bb:cc:dd:ee:ff on en10 ifscope [ethernet]"
        XCTAssertNil(IPConflictDetector.macAddress(inARPOutput: output, on: "en1"))
    }
}
