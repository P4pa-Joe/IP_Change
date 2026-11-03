import AppKit

/// Formats round-trip times for display: more precision for the sub-10 ms
/// values typical of a local network, less as latency grows.
enum LatencyFormatter {

    static func string(from milliseconds: Double) -> String {
        switch milliseconds {
        case ..<10: return String(format: "%.2f ms", milliseconds)
        case ..<100: return String(format: "%.1f ms", milliseconds)
        default: return String(format: "%.0f ms", milliseconds)
        }
    }

    /// A compact axis label: "0.5 ms", "20 ms", without trailing zeros.
    static func axisString(from milliseconds: Double) -> String {
        String(format: "%g ms", milliseconds)
    }
}

/// A bar chart of recent ping results, newest on the right. Each reply is a
/// bar scaled to its round-trip time; each lost packet is a full-height red
/// band, so loss stands out even among very low latencies.
final class LatencyGraphView: NSView {

    var samples: [PingProbeResult] = [] {
        didSet { needsDisplay = true }
    }

    /// How many slots the X axis holds; fewer samples leave the left empty.
    var capacity = PingSession.maxSamples {
        didSet { needsDisplay = true }
    }

    private static let labelWidth: CGFloat = 52
    private static let padding: CGFloat = 8
    /// Taller than `padding` so the top axis label clears the rounded border.
    private static let verticalPadding: CGFloat = 14

    private let labelAttributes: [NSAttributedString.Key: Any] = [
        .font: NSFont.monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular),
        .foregroundColor: NSColor.secondaryLabelColor
    ]

    override var isOpaque: Bool { false }

    /// Rounds a latency up to the next 1-2-5 step (1, 2, 5, 10, 20, 50…) so
    /// the axis reads in round numbers. Never below 1 ms, so a flat line of
    /// sub-millisecond replies doesn't get stretched into noise.
    static func axisMaximum(for latency: Double) -> Double {
        let value = max(latency, 1)
        let magnitude = pow(10, floor(log10(value)))
        for step in [1.0, 2.0, 5.0, 10.0] where value <= step * magnitude {
            return step * magnitude
        }
        return 10 * magnitude
    }

    override func draw(_ dirtyRect: NSRect) {
        let background = NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6)
        NSColor.controlBackgroundColor.setFill()
        background.fill()
        NSColor.separatorColor.setStroke()
        background.lineWidth = 1
        background.stroke()

        let plot = NSRect(
            x: bounds.minX + Self.labelWidth,
            y: bounds.minY + Self.verticalPadding,
            width: max(0, bounds.width - Self.labelWidth - Self.padding),
            height: max(0, bounds.height - Self.verticalPadding * 2)
        )
        guard plot.width > 0, plot.height > 0 else { return }

        let latencies = samples.compactMap { sample -> Double? in
            if case .reply(let latency) = sample { return latency }
            return nil
        }
        let axisMax = Self.axisMaximum(for: latencies.max() ?? 1)

        drawGrid(in: plot, axisMax: axisMax)

        guard !samples.isEmpty else {
            drawPlaceholder("Waiting for the first reply…", in: plot)
            return
        }
        drawBars(in: plot, axisMax: axisMax)
    }

    private func drawGrid(in plot: NSRect, axisMax: Double) {
        for fraction in [0.0, 0.5, 1.0] {
            let y = (plot.minY + plot.height * fraction).rounded() + 0.5
            let line = NSBezierPath()
            line.move(to: NSPoint(x: plot.minX, y: y))
            line.line(to: NSPoint(x: plot.maxX, y: y))
            NSColor.separatorColor.setStroke()
            line.lineWidth = 1
            line.stroke()

            let label = LatencyFormatter.axisString(from: axisMax * fraction) as NSString
            let size = label.size(withAttributes: labelAttributes)
            let labelY = min(max(y - size.height / 2, bounds.minY), bounds.maxY - size.height)
            label.draw(
                at: NSPoint(x: plot.minX - size.width - 6, y: labelY),
                withAttributes: labelAttributes
            )
        }
    }

    private func drawBars(in plot: NSRect, axisMax: Double) {
        let slots = max(capacity, samples.count)
        let slotWidth = plot.width / CGFloat(slots)
        let gap: CGFloat = slotWidth >= 3 ? 1 : 0
        let firstSlot = slots - samples.count

        for (index, sample) in samples.enumerated() {
            let x = plot.minX + CGFloat(firstSlot + index) * slotWidth
            switch sample {
            case .reply(let latency):
                let height = max(1, plot.height * CGFloat(min(latency / axisMax, 1)))
                NSColor.controlAccentColor.setFill()
                NSRect(x: x, y: plot.minY, width: slotWidth - gap, height: height).fill()
            case .timeout, .error:
                NSColor.systemRed.withAlphaComponent(0.45).setFill()
                NSRect(x: x, y: plot.minY, width: slotWidth - gap, height: plot.height).fill()
            }
        }
    }

    private func drawPlaceholder(_ text: String, in plot: NSRect) {
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: NSFont.systemFontSize),
            .foregroundColor: NSColor.secondaryLabelColor
        ]
        let string = text as NSString
        let size = string.size(withAttributes: attributes)
        string.draw(
            at: NSPoint(x: plot.midX - size.width / 2, y: plot.midY - size.height / 2),
            withAttributes: attributes
        )
    }
}
