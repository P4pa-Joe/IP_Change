import XCTest
@testable import IP_Change

final class ScanCSVExporterTests: XCTestCase {

    func testWritesHeaderAndOneRowPerHostWithCRLF() {
        let hosts = [
            ScanHost(ipAddress: "192.168.1.10", macAddress: "b8:27:eb:1:2:3", hostname: "pi.local", openPorts: [22, 80])
        ]
        let csv = ScanCSVExporter.csv(for: hosts)

        XCTAssertEqual(
            csv,
            "IP Address,Hostname,MAC Address,Vendor,Type,TTL,Open Ports\r\n"
                + "192.168.1.10,pi.local,b8:27:eb:1:2:3,Raspberry Pi Foundation,Raspberry Pi ?,,\"HTTP, SSH\"\r\n"
        )
    }

    func testLeavesMissingFieldsEmpty() {
        let csv = ScanCSVExporter.csv(for: [ScanHost(ipAddress: "10.0.0.2")])
        XCTAssertTrue(csv.hasSuffix("\r\n10.0.0.2,,,,,,\r\n"))
    }

    func testQuotesFieldsContainingSeparatorsOrQuotes() {
        XCTAssertEqual(ScanCSVExporter.escape("Apple, Inc."), "\"Apple, Inc.\"")
        XCTAssertEqual(ScanCSVExporter.escape("say \"hi\""), "\"say \"\"hi\"\"\"")
        XCTAssertEqual(ScanCSVExporter.escape("line\nbreak"), "\"line\nbreak\"")
        XCTAssertEqual(ScanCSVExporter.escape("plain"), "plain")
    }

    /// A hostname is whatever a device on the network advertises, so it must
    /// not reach a spreadsheet as a live formula.
    func testNeutralizesFormulaPrefixes() {
        XCTAssertEqual(ScanCSVExporter.escape("=HYPERLINK(\"x\")"), "\"'=HYPERLINK(\"\"x\"\")\"")
        XCTAssertEqual(ScanCSVExporter.escape("+1"), "'+1")
        XCTAssertEqual(ScanCSVExporter.escape("-cmd"), "'-cmd")
        XCTAssertEqual(ScanCSVExporter.escape("@SUM(A1)"), "'@SUM(A1)")
    }
}
