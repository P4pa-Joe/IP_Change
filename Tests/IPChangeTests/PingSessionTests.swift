import XCTest
@testable import IP_Change

final class PingOutputParserTests: XCTestCase {

    func testParsesReplyLatency() {
        let output = """
            PING 192.168.10.1 (192.168.10.1): 56 data bytes
            64 bytes from 192.168.10.1: icmp_seq=0 ttl=255 time=1.276 ms

            --- 192.168.10.1 ping statistics ---
            1 packets transmitted, 1 packets received, 0.0% packet loss
            round-trip min/avg/max/stddev = 1.276/1.276/1.276/0.000 ms
            """
        XCTAssertEqual(PingOutputParser.result(fromOutput: output), .reply(latency: 1.276))
    }

    func testParsesWholeMillisecondLatency() {
        let output = "64 bytes from 10.0.0.1: icmp_seq=0 ttl=64 time=12 ms"
        XCTAssertEqual(PingOutputParser.result(fromOutput: output), .reply(latency: 12))
    }

    /// The summary's "round-trip min/avg/max" line must not be mistaken for
    /// a reply when no packet actually came back.
    func testReportsTimeoutWhenNoReply() {
        let output = """
            PING 192.168.10.247 (192.168.10.247): 56 data bytes

            --- 192.168.10.247 ping statistics ---
            1 packets transmitted, 0 packets received, 100.0% packet loss
            """
        XCTAssertEqual(PingOutputParser.result(fromOutput: output), .timeout)
    }

    func testReportsPingErrorMessage() {
        let output = """
            PING 192.168.10.247 (192.168.10.247): 56 data bytes
            ping: sendto: No route to host
            """
        XCTAssertEqual(PingOutputParser.result(fromOutput: output), .error("sendto: No route to host"))
    }

    func testIgnoresDuplicateReplies() {
        let output = "64 bytes from 10.0.0.1: icmp_seq=0 ttl=64 time=3.1 ms (DUP!)"
        XCTAssertEqual(PingOutputParser.result(fromOutput: output), .timeout)
    }
}

final class PingStatisticsTests: XCTestCase {

    func testStartsEmpty() {
        let statistics = PingStatistics()
        XCTAssertEqual(statistics.sent, 0)
        XCTAssertNil(statistics.average)
        XCTAssertEqual(statistics.lossPercent, 0)
    }

    func testAccumulatesRepliesAndLosses() {
        var statistics = PingStatistics()
        statistics.record(.reply(latency: 2))
        statistics.record(.timeout)
        statistics.record(.reply(latency: 6))
        statistics.record(.error("sendto: Host is down"))

        XCTAssertEqual(statistics.sent, 4)
        XCTAssertEqual(statistics.received, 2)
        XCTAssertEqual(statistics.lossPercent, 50)
        XCTAssertEqual(statistics.minimum, 2)
        XCTAssertEqual(statistics.maximum, 6)
        XCTAssertEqual(statistics.average, 4)
        XCTAssertNil(statistics.last)
    }
}

final class LatencyGraphScaleTests: XCTestCase {

    func testRoundsUpToOneTwoFiveSteps() {
        XCTAssertEqual(LatencyGraphView.axisMaximum(for: 0.3), 1)
        XCTAssertEqual(LatencyGraphView.axisMaximum(for: 1), 1)
        XCTAssertEqual(LatencyGraphView.axisMaximum(for: 1.3), 2)
        XCTAssertEqual(LatencyGraphView.axisMaximum(for: 3), 5)
        XCTAssertEqual(LatencyGraphView.axisMaximum(for: 7.5), 10)
        XCTAssertEqual(LatencyGraphView.axisMaximum(for: 12), 20)
        XCTAssertEqual(LatencyGraphView.axisMaximum(for: 120), 200)
    }
}

final class PingTTLTests: XCTestCase {

    func testReadsTTLFromAReply() {
        let output = "64 bytes from 192.168.10.1: icmp_seq=0 ttl=255 time=1.3 ms"
        XCTAssertEqual(NetworkScanner.timeToLive(inPingOutput: output), 255)
    }

    func testNoTTLWhenNothingReplied() {
        let output = """
            PING 192.168.10.247 (192.168.10.247): 56 data bytes
            Request timeout for icmp_seq 0
            """
        XCTAssertNil(NetworkScanner.timeToLive(inPingOutput: output))
    }
}
