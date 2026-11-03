import AppKit

/// A window running a continuous ping against one host, with live
/// statistics and a latency graph. One window per address: asking to ping a
/// host that already has one brings it to the front instead.
final class PingWindowController: NSWindowController, NSWindowDelegate {

    /// Open ping windows by IP address. A controller removes itself when its
    /// window closes, which also stops its session.
    private static var openControllers: [String: PingWindowController] = [:]
    private static var cascadePoint = NSPoint.zero

    static func show(for host: ScanHost) {
        if let existing = openControllers[host.ipAddress] {
            existing.bringToFront()
            return
        }
        let controller = PingWindowController(host: host)
        openControllers[host.ipAddress] = controller
        controller.bringToFront()
        controller.session.start()
    }

    static func stopAll() {
        openControllers.values.forEach { $0.session.stop() }
    }

    private let session: PingSession

    private let graphView = LatencyGraphView()
    private let statusLabel = NSTextField(labelWithString: "")
    private let toggleButton = NSButton(title: "Stop", target: nil, action: nil)
    private var statValueLabels: [String: NSTextField] = [:]

    private static let statTitles = ["Sent", "Received", "Loss", "Last", "Min", "Avg", "Max"]

    private init(host: ScanHost) {
        session = PingSession(ipAddress: host.ipAddress)

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 600, height: 380),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        if let hostname = host.hostname {
            window.title = "Ping — \(hostname) (\(host.ipAddress))"
        } else {
            window.title = "Ping — \(host.ipAddress)"
        }
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 460, height: 280)

        if Self.openControllers.isEmpty {
            window.center()
            Self.cascadePoint = window.cascadeTopLeft(from: .zero)
        } else {
            Self.cascadePoint = window.cascadeTopLeft(from: Self.cascadePoint)
        }

        super.init(window: window)
        window.delegate = self

        buildUI()
        session.onUpdate = { [weak self] in
            self?.reload()
        }
        reload()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func bringToFront() {
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    // MARK: - NSWindowDelegate

    func windowWillClose(_ notification: Notification) {
        session.stop()
        Self.openControllers[session.ipAddress] = nil
    }

    // MARK: - UI construction

    private func buildUI() {
        guard let contentView = window?.contentView else { return }

        graphView.setContentHuggingPriority(.defaultLow, for: .vertical)
        graphView.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        graphView.heightAnchor.constraint(greaterThanOrEqualToConstant: 120).isActive = true

        let statsRow = NSStackView(views: Self.statTitles.map(makeStatView))
        statsRow.orientation = .horizontal
        statsRow.distribution = .fillEqually
        statsRow.spacing = 8
        statsRow.setContentHuggingPriority(.required, for: .vertical)

        statusLabel.lineBreakMode = .byTruncatingTail
        statusLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        toggleButton.target = self
        toggleButton.action = #selector(toggleTapped)
        toggleButton.bezelStyle = .rounded
        toggleButton.setContentHuggingPriority(.required, for: .horizontal)

        let bottomRow = NSStackView(views: [statusLabel, NSView(), toggleButton])
        bottomRow.orientation = .horizontal
        bottomRow.alignment = .centerY
        bottomRow.spacing = 12
        bottomRow.setContentHuggingPriority(.required, for: .vertical)

        let mainStack = NSStackView(views: [graphView, statsRow, bottomRow])
        mainStack.orientation = .vertical
        mainStack.alignment = .width
        mainStack.spacing = 14
        mainStack.edgeInsets = NSEdgeInsets(top: 16, left: 16, bottom: 16, right: 16)
        mainStack.translatesAutoresizingMaskIntoConstraints = false

        contentView.addSubview(mainStack)
        NSLayoutConstraint.activate([
            mainStack.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            mainStack.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            mainStack.topAnchor.constraint(equalTo: contentView.topAnchor),
            mainStack.bottomAnchor.constraint(equalTo: contentView.bottomAnchor)
        ])
    }

    private func makeStatView(title: String) -> NSView {
        let titleLabel = NSTextField(labelWithString: title)
        titleLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        titleLabel.textColor = .secondaryLabelColor

        let valueLabel = NSTextField(labelWithString: "—")
        valueLabel.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .medium)
        valueLabel.lineBreakMode = .byClipping
        statValueLabels[title] = valueLabel

        let stack = NSStackView(views: [titleLabel, valueLabel])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 2
        return stack
    }

    // MARK: - Data flow

    private func reload() {
        let statistics = session.statistics
        graphView.samples = session.samples

        let lastValue: String
        switch session.samples.last {
        case .reply(let latency): lastValue = LatencyFormatter.string(from: latency)
        case .timeout, .error: lastValue = "Timeout"
        case nil: lastValue = "—"
        }

        let values: [String: String] = [
            "Sent": "\(statistics.sent)",
            "Received": "\(statistics.received)",
            "Loss": statistics.sent > 0 ? String(format: "%.1f %%", statistics.lossPercent) : "—",
            "Last": lastValue,
            "Min": statistics.minimum.map(LatencyFormatter.string(from:)) ?? "—",
            "Avg": statistics.average.map(LatencyFormatter.string(from:)) ?? "—",
            "Max": statistics.maximum.map(LatencyFormatter.string(from:)) ?? "—"
        ]
        for (title, value) in values {
            statValueLabels[title]?.stringValue = value
        }

        if let error = session.lastError {
            statusLabel.stringValue = error
            statusLabel.textColor = .systemRed
        } else {
            statusLabel.stringValue = session.isRunning ? "Pinging once per second…" : "Stopped."
            statusLabel.textColor = .secondaryLabelColor
        }
        toggleButton.title = session.isRunning ? "Stop" : "Start"
    }

    @objc private func toggleTapped() {
        if session.isRunning {
            session.stop()
        } else {
            session.start()
        }
    }
}
