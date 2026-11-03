import Foundation

/// Detects whether an IPv4 address is already used by another device on an
/// interface's network, and finds a free one nearby.
///
/// A device counts as present if it answers a ping, or failing that, if the
/// ARP table ends up holding its MAC address — plenty of devices drop ICMP
/// but none can ignore ARP and still be on the network.
///
/// Probing only means something when the address is on the subnet the
/// interface is currently connected to: anything else is routed elsewhere
/// (or nowhere), so silence proves nothing and a reply may come from an
/// unrelated network. `canProbe` gates every check on that.
enum IPConflictDetector {

    /// Who answered at an address.
    struct Occupant: Equatable {
        /// Nil when the device answered a ping but its ARP entry wasn't
        /// readable.
        let macAddress: String?
    }

    /// How many addresses to try when looking for a free one, and how many
    /// to probe at once. A free address costs the full ping timeout, a taken
    /// one answers almost immediately, so batches keep a crowded subnet from
    /// turning the search into a long serial wait.
    private static let maxCandidates = 64
    private static let batchSize = 16

    static func canProbe(_ address: String, from interface: NetworkInterfaceInfo) -> Bool {
        guard let currentAddress = interface.ipAddress,
              let currentMask = interface.subnetMask,
              let subnet = IPv4Subnet(ipAddress: currentAddress, subnetMask: currentMask),
              let value = IPv4Subnet.toUInt32(address) else {
            return false
        }
        return subnet.contains(value)
    }

    /// Returns the device using `address` on the given interface, or nil if
    /// nothing answered.
    static func occupant(of address: String, on bsdName: String) -> Occupant? {
        let answeredPing = ping(address, on: bsdName)
        let macAddress = arpMACAddress(of: address, on: bsdName)
        guard answeredPing || macAddress != nil else { return nil }
        return Occupant(macAddress: macAddress)
    }

    /// Finds the first address after `address` (wrapping around the subnet)
    /// that nothing answers on, skipping `excluding` — the gateway, DNS
    /// servers, and the interface's own current address, none of which a
    /// static profile should take even if they happen to be quiet.
    static func suggestFreeAddress(
        near address: String,
        subnetMask: String,
        excluding: Set<String>,
        on interface: NetworkInterfaceInfo
    ) -> String? {
        let candidates = candidateAddresses(
            near: address,
            subnetMask: subnetMask,
            excluding: excluding,
            limit: maxCandidates
        ).filter { canProbe($0, from: interface) }

        var batchStart = 0
        while batchStart < candidates.count {
            let batch = Array(candidates[batchStart..<min(batchStart + batchSize, candidates.count)])
            var isFree = [Bool](repeating: false, count: batch.count)
            isFree.withUnsafeMutableBufferPointer { results in
                DispatchQueue.concurrentPerform(iterations: batch.count) { index in
                    results[index] = occupant(of: batch[index], on: interface.hardwareID) == nil
                }
            }
            // Earliest free address in search order, not whichever probe
            // happened to finish first.
            if let index = isFree.firstIndex(of: true) {
                return batch[index]
            }
            batchStart += batchSize
        }
        return nil
    }

    /// Usable addresses of `address`'s subnet in search order: upward from
    /// just after `address`, wrapping to the bottom of the subnet, never
    /// `address` itself, network, broadcast, or anything in `excluding`.
    static func candidateAddresses(
        near address: String,
        subnetMask: String,
        excluding: Set<String>,
        limit: Int
    ) -> [String] {
        guard let subnet = IPv4Subnet(ipAddress: address, subnetMask: subnetMask),
              let start = IPv4Subnet.toUInt32(address),
              subnet.broadcastAddress > subnet.networkAddress + 1 else {
            return []
        }

        let first = subnet.networkAddress + 1
        let last = subnet.broadcastAddress - 1
        let usableCount = UInt64(last - first) + 1

        var result: [String] = []
        var current = start
        var visited: UInt64 = 0
        while visited < usableCount && result.count < limit {
            current = (current < first || current >= last) ? first : current + 1
            visited += 1

            let candidate = IPv4Subnet.toString(current)
            if current != start && !excluding.contains(candidate) {
                result.append(candidate)
            }
        }
        return result
    }

    /// Extracts the MAC address `arp` reports for an entry on a specific
    /// interface. Entries still resolving read "(incomplete)" and don't
    /// match, and the same address may be listed once per interface.
    static func macAddress(inARPOutput output: String, on bsdName: String) -> String? {
        for line in output.split(whereSeparator: \.isNewline) {
            guard let match = line.firstMatch(of: #/ at ((?:[0-9A-Fa-f]{1,2}:){5}[0-9A-Fa-f]{1,2}) on (\S+)/#),
                  match.2 == bsdName else {
                continue
            }
            return String(match.1)
        }
        return nil
    }

    // MARK: - Private helpers

    /// Up to two echo requests, bound to the interface so a reply can't come
    /// in through a different network that happens to route the same
    /// address. `-o` exits on the first reply, so a taken address costs
    /// milliseconds and only a free one waits out the timeout.
    private static func ping(_ address: String, on bsdName: String) -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/sbin/ping")
        process.arguments = ["-n", "-o", "-b", bsdName, "-c", "2", "-t", "2", address]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice

        do {
            try process.run()
            process.waitUntilExit()
            return process.terminationStatus == 0
        } catch {
            return false
        }
    }

    private static func arpMACAddress(of address: String, on bsdName: String) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/arp")
        process.arguments = ["-n", address]

        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice

        do {
            try process.run()
        } catch {
            return nil
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()

        return macAddress(inARPOutput: String(data: data, encoding: .utf8) ?? "", on: bsdName)
    }
}
