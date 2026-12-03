import Foundation

/// Formats scan results as CSV (RFC 4180): comma-separated, CRLF line
/// endings, fields quoted whenever they contain a comma, quote, or newline.
enum ScanCSVExporter {

    static let header = ["IP Address", "Hostname", "MAC Address", "Vendor", "Type", "TTL", "Open Ports"]

    static func csv(for hosts: [ScanHost]) -> String {
        let rows = hosts.map { host in
            [
                host.ipAddress,
                host.hostname ?? "",
                host.macAddress ?? "",
                host.vendor ?? "",
                DeviceTypeClassifier.deviceType(for: host) ?? "",
                host.ttl.map(String.init) ?? "",
                host.openProtocolNames.joined(separator: ", ")
            ]
        }
        return ([header] + rows)
            .map { $0.map(escape).joined(separator: ",") }
            .joined(separator: "\r\n") + "\r\n"
    }

    /// Characters a spreadsheet treats as the start of a formula.
    private static let formulaPrefixes: Set<Character> = ["=", "+", "-", "@", "\t", "\r"]

    /// Quotes a field when needed. Hostnames come from mDNS/DNS answers that
    /// any device on the network controls, so a value that would start a
    /// formula is neutralized with a leading apostrophe before a
    /// spreadsheet opening the file gets a chance to evaluate it.
    static func escape(_ field: String) -> String {
        var value = field
        if let first = value.first, formulaPrefixes.contains(first) {
            value = "'" + value
        }
        guard value.contains(where: { $0 == "," || $0 == "\"" || $0 == "\n" || $0 == "\r" }) else {
            return value
        }
        return "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }
}
