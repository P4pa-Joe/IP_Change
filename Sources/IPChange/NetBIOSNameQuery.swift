import Foundation
import Darwin

/// Asks a host for its NetBIOS name table (a "node status" request on UDP
/// 137) and returns the workstation name it reports.
///
/// This is what names Windows machines, NAS boxes, and printers that never
/// register anything in DNS and don't answer mDNS. Like every other probe
/// in a scan, the socket is bound to the interface being scanned so the
/// query can't go out through another one sharing the subnet.
enum NetBIOSNameQuery {

    private static let port: UInt16 = 137
    private static let timeoutSeconds = 1.0
    /// The suffix byte that marks the plain workstation name in a NetBIOS
    /// name table; other suffixes are services (file server, messenger…).
    private static let workstationSuffix: UInt8 = 0x00

    static func name(of ipAddress: String, on bsdName: String) -> String? {
        guard let response = exchange(request: nodeStatusRequest(), with: ipAddress, on: bsdName) else {
            return nil
        }
        return workstationName(inNodeStatusResponse: response)
    }

    // MARK: - Protocol encoding

    /// A node status request for the wildcard name "*", which every NetBIOS
    /// host answers with its full name table.
    static func nodeStatusRequest(transactionID: UInt16 = UInt16.random(in: 0...UInt16.max)) -> Data {
        var request = Data()
        request.append(contentsOf: [UInt8(transactionID >> 8), UInt8(transactionID & 0xFF)])
        request.append(contentsOf: [0x00, 0x00])              // flags: a plain query
        request.append(contentsOf: [0x00, 0x01])              // one question
        request.append(contentsOf: [0x00, 0x00, 0x00, 0x00, 0x00, 0x00])

        var name = [UInt8](repeating: 0x00, count: 16)
        name[0] = UInt8(ascii: "*")
        request.append(0x20)                                   // encoded name length
        for byte in name {
            request.append(UInt8(ascii: "A") + (byte >> 4))
            request.append(UInt8(ascii: "A") + (byte & 0x0F))
        }
        request.append(0x00)                                   // end of name
        request.append(contentsOf: [0x00, 0x21])               // type NBSTAT
        request.append(contentsOf: [0x00, 0x01])               // class IN
        return request
    }

    /// Reads the first unique workstation name out of a node status reply,
    /// or nil if the reply is malformed or only carries group names.
    static func workstationName(inNodeStatusResponse response: Data) -> String? {
        let bytes = [UInt8](response)
        // Header, then the question name echoed back as length-prefixed
        // labels, then type, class, TTL and the record length.
        var index = 12
        while index < bytes.count, bytes[index] != 0x00 {
            index += Int(bytes[index]) + 1
        }
        index += 1 + 2 + 2 + 4 + 2
        guard index < bytes.count else { return nil }

        let entryCount = Int(bytes[index])
        index += 1

        // 15 name characters, a suffix byte, then two flag bytes.
        let entrySize = 18
        for _ in 0..<entryCount {
            guard index + entrySize <= bytes.count else { return nil }
            let suffix = bytes[index + 15]
            let isGroup = bytes[index + 16] & 0x80 != 0
            if suffix == workstationSuffix && !isGroup {
                let name = String(bytes: bytes[index..<(index + 15)], encoding: .ascii)?
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .replacingOccurrences(of: "\0", with: "")
                if let name, !name.isEmpty { return name }
            }
            index += entrySize
        }
        return nil
    }

    // MARK: - Transport

    private static func exchange(request: Data, with ipAddress: String, on bsdName: String) -> Data? {
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        guard inet_pton(AF_INET, ipAddress, &address.sin_addr) == 1 else { return nil }

        let sock = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard sock >= 0 else { return nil }
        defer { Darwin.close(sock) }

        var interfaceIndex = if_nametoindex(bsdName)
        guard interfaceIndex != 0,
              setsockopt(
                  sock, IPPROTO_IP, IP_BOUND_IF,
                  &interfaceIndex, socklen_t(MemoryLayout<UInt32>.size)
              ) == 0 else {
            return nil
        }

        var timeout = timeval(
            tv_sec: Int(timeoutSeconds),
            tv_usec: Int32((timeoutSeconds - timeoutSeconds.rounded(.down)) * 1_000_000)
        )
        setsockopt(sock, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))

        let sent = request.withUnsafeBytes { buffer -> Int in
            withUnsafePointer(to: &address) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrPointer in
                    sendto(
                        sock, buffer.baseAddress, buffer.count, 0,
                        sockaddrPointer, socklen_t(MemoryLayout<sockaddr_in>.size)
                    )
                }
            }
        }
        guard sent == request.count else { return nil }

        var reply = [UInt8](repeating: 0, count: 1024)
        let received = recv(sock, &reply, reply.count, 0)
        guard received > 0 else { return nil }
        return Data(reply[0..<received])
    }
}
