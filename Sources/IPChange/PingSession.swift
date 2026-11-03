import Foundation

/// The outcome of a single echo request.
enum PingProbeResult: Equatable {
    /// A reply arrived, with its round-trip time in milliseconds.
    case reply(latency: Double)
    /// No reply within the timeout.
    case timeout
    /// No reply, and `ping` explained why (e.g. "sendto: No route to host").
    case error(String)
}

/// Reads the result of a one-shot `ping -c 1` from its combined output.
enum PingOutputParser {

    static func result(fromOutput output: String) -> PingProbeResult {
        var errorMessage: String?

        for line in output.split(whereSeparator: \.isNewline) {
            // A duplicate is a copy of a reply already counted, not a new one.
            guard !line.contains("(DUP!)") else { continue }

            if let match = line.firstMatch(of: #/icmp_seq=\d+ .*time=([0-9]+(?:\.[0-9]+)?) ms/#),
               let latency = Double(match.1) {
                return .reply(latency: latency)
            }
            if line.hasPrefix("ping: ") {
                errorMessage = String(line.dropFirst("ping: ".count))
            }
        }
        return errorMessage.map { .error($0) } ?? .timeout
    }
}

/// Running totals for a ping session.
struct PingStatistics: Equatable {
    private(set) var sent = 0
    private(set) var received = 0
    private(set) var minimum: Double?
    private(set) var maximum: Double?
    private(set) var last: Double?
    private var total: Double = 0

    var average: Double? {
        received > 0 ? total / Double(received) : nil
    }

    var lossPercent: Double {
        sent > 0 ? Double(sent - received) / Double(sent) * 100 : 0
    }

    mutating func record(_ result: PingProbeResult) {
        sent += 1
        guard case .reply(let latency) = result else {
            last = nil
            return
        }
        received += 1
        total += latency
        last = latency
        minimum = min(minimum ?? latency, latency)
        maximum = max(maximum ?? latency, latency)
    }
}

/// Pings one host once per second until stopped, keeping statistics and the
/// most recent results for a latency graph.
///
/// Each probe is its own short-lived `ping -c 1` rather than one long-running
/// `ping`: a child process isn't killed when its parent dies, so a
/// continuous ping would outlive a crash or a force quit and keep pinging
/// forever. A one-shot probe is gone within its timeout no matter what.
final class PingSession {

    /// How many results the graph keeps: two minutes at one per second.
    static let maxSamples = 120
    private static let interval: TimeInterval = 1
    private static let timeoutSeconds = 1

    let ipAddress: String

    private(set) var samples: [PingProbeResult] = []
    private(set) var statistics = PingStatistics()
    private(set) var isRunning = false
    private(set) var lastError: String?

    /// Called on the main thread whenever any of the state above changes.
    var onUpdate: (() -> Void)?

    private let probeQueue = DispatchQueue(label: "IPChange.PingSession")
    /// Bumped on every start and stop, so a probe still in flight from a
    /// previous run can recognize it's stale and drop its result.
    private var generation = 0
    private let generationLock = NSLock()

    init(ipAddress: String) {
        self.ipAddress = ipAddress
    }

    deinit {
        bumpGeneration()
    }

    func start() {
        guard !isRunning else { return }
        // The address is handed to `ping` as an argument; only ever a
        // well-formed IPv4 literal, never anything that could read as a flag.
        guard IPv4Subnet.toUInt32(ipAddress) != nil else {
            lastError = "\"\(ipAddress)\" is not a valid IPv4 address."
            onUpdate?()
            return
        }

        samples = []
        statistics = PingStatistics()
        lastError = nil
        isRunning = true
        let runGeneration = bumpGeneration()
        onUpdate?()

        probeQueue.async { [weak self] in
            self?.probe(generation: runGeneration)
        }
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        bumpGeneration()
        onUpdate?()
    }

    // MARK: - Probing

    private func probe(generation runGeneration: Int) {
        guard isCurrent(runGeneration) else { return }

        let started = Date()
        let result = Self.runPing(ipAddress)

        DispatchQueue.main.async { [weak self] in
            guard let self, self.isCurrent(runGeneration) else { return }
            self.record(result)
        }

        let delay = max(0, Self.interval - Date().timeIntervalSince(started))
        probeQueue.asyncAfter(deadline: .now() + delay) { [weak self] in
            self?.probe(generation: runGeneration)
        }
    }

    private func record(_ result: PingProbeResult) {
        statistics.record(result)
        samples.append(result)
        if samples.count > Self.maxSamples {
            samples.removeFirst(samples.count - Self.maxSamples)
        }

        switch result {
        case .reply: lastError = nil
        case .error(let message): lastError = message
        case .timeout: break
        }
        onUpdate?()
    }

    private static func runPing(_ ipAddress: String) -> PingProbeResult {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/sbin/ping")
        process.arguments = ["-n", "-c", "1", "-t", "\(timeoutSeconds)", ipAddress]

        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe

        do {
            try process.run()
        } catch {
            return .error(error.localizedDescription)
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()

        return PingOutputParser.result(fromOutput: String(data: data, encoding: .utf8) ?? "")
    }

    // MARK: - Generation tracking

    @discardableResult
    private func bumpGeneration() -> Int {
        generationLock.lock()
        defer { generationLock.unlock() }
        generation += 1
        return generation
    }

    private func isCurrent(_ runGeneration: Int) -> Bool {
        generationLock.lock()
        defer { generationLock.unlock() }
        return generation == runGeneration
    }
}
