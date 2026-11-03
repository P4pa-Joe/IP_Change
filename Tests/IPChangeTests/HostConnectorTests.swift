import XCTest
@testable import IP_Change

final class SSHUsernameValidationTests: XCTestCase {

    func testAcceptsOrdinaryAccountNames() {
        for username in ["admin", "root", "pi", "seb.pavageau", "build-agent", "user_1", "A1"] {
            XCTAssertTrue(HostConnector.isValidSSHUsername(username), username)
        }
    }

    /// Empty means "no user name": ssh then falls back to the local account.
    func testAcceptsEmptyUsername() {
        XCTAssertTrue(HostConnector.isValidSSHUsername(""))
    }

    /// The name is built into an AppleScript string that Terminal runs, so a
    /// quote, backslash, or shell separator must never get through.
    func testRejectsCharactersThatCouldEscapeTheCommand() {
        for username in [
            "admin\"; rm -rf /; \"",
            "admin\\",
            "admin user",
            "admin;ls",
            "admin$(id)",
            "admin`id`",
            "admin&ls",
            "admin|ls",
            "admin\nls",
            "admin@host",
            "admin/../root"
        ] {
            XCTAssertFalse(HostConnector.isValidSSHUsername(username), username)
        }
    }

    func testRejectsNonASCIIAndOverlongNames() {
        XCTAssertFalse(HostConnector.isValidSSHUsername("sébastien"))
        XCTAssertFalse(HostConnector.isValidSSHUsername(String(repeating: "a", count: 33)))
        XCTAssertTrue(HostConnector.isValidSSHUsername(String(repeating: "a", count: 32)))
    }
}
