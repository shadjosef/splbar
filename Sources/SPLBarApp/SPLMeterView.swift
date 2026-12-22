import AppKit
import SPLBarCore

/// Renderable data model pushed into the native menu-bar meter header.
public struct MeterViewModel: Equatable, Sendable {
    public var headlineValue: String
    public var unitText: String
    public var statusBadge: String
    public var zone: SafetyZone
    public var isLiveTap: Bool
    public var isIdle: Bool
    public var showCeilingMarker: Bool
    public var currentSPL: Double
    public var peakSPL: Double
    public var ceilingSPL: Double?
    public var leq5mText: String
    public var doseText: String
    public var remainingText: String
    public var deviceLine: String
    public var electricalLine: String
    public var transducerLine: String

    public static let placeholder = MeterViewModel(
        headlineValue: "—",
        unitText: "dBA",
        statusBadge: "Idle",
        zone: .safe,
        isLiveTap: false,
        isIdle: true,
        showCeilingMarker: false,
        currentSPL: 0,
        peakSPL: 0,
        ceilingSPL: 80,
        leq5mText: "—",
        doseText: "0.0%",
        remainingText: ">24h safe",
        deviceLine: "External Headphones",
        electricalLine: "DAC —",
        transducerLine: "Generic High-Sensitivity IEM"
    )
}

/// Crisp native CoreGraphics + AppKit live dB SPL header card embedded inside the status menu.
@MainActor
public final class SPLMeterView: NSView {
    private var model: MeterViewModel = .placeholder

    public override var isFlipped: Bool { true }

    public init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 326, height: 146))
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) not supported")
    }

    public func update(_ newModel: MeterViewModel) {
        guard newModel != model else { return }
        model = newModel
        needsDisplay = true
    }

    private func zoneColor(_ zone: SafetyZone, muted: Bool = false) -> NSColor {
        if muted { return .secondaryLabelColor }
        switch zone {
        case .safe: return NSColor.systemGreen
        case .moderate: return NSColor.systemOrange
        case .danger: return NSColor.systemRed
        }
    }

    public override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }

        let padX: CGFloat = 14
        let w = bounds.width - padX * 2

        let truncStyle = NSMutableParagraphStyle()
        truncStyle.lineBreakMode = .byTruncatingTail

        // 1. Top row: Big tabular SPL number + unit + status pill
        let valueFont = NSFont.monospacedDigitSystemFont(ofSize: 30, weight: .semibold)
        let valueColor: NSColor = model.isIdle ? .secondaryLabelColor : .labelColor
        let valStr = NSAttributedString(
            string: model.headlineValue,
            attributes: [.font: valueFont, .foregroundColor: valueColor]
        )
        valStr.draw(at: NSPoint(x: padX, y: 8))

        if !model.unitText.isEmpty {
            let valSize = valStr.size()
            let unitFont = NSFont.systemFont(ofSize: 13, weight: .medium)
            NSAttributedString(
                string: model.unitText,
                attributes: [.font: unitFont, .foregroundColor: NSColor.secondaryLabelColor]
            ).draw(at: NSPoint(x: padX + valSize.width + 5, y: 21))
        }

        // Right-aligned safety/status pill
        let pillColor = zoneColor(model.zone, muted: model.isIdle)
        let badgeStr = NSAttributedString(
            string: model.statusBadge,
            attributes: [.font: NSFont.systemFont(ofSize: 11, weight: .semibold), .foregroundColor: pillColor]
        )
        let badgeSize = badgeStr.size()
        let pillRect = NSRect(
            x: bounds.width - padX - badgeSize.width - 14,
            y: 15,
            width: badgeSize.width + 14,
            height: 20
        )
        let pillPath = NSBezierPath(roundedRect: pillRect, xRadius: 10, yRadius: 10)
        pillColor.withAlphaComponent(0.16).setFill()
        pillPath.fill()
        badgeStr.draw(at: NSPoint(x: pillRect.minX + 7, y: pillRect.minY + 3))

        // 2. Segmented Live Acoustic Meter Bar (30 dB .. 100 dB)
        let barY: CGFloat = 49
        let barH: CGFloat = 10
        let barRect = NSRect(x: padX, y: barY, width: w, height: barH)
        let trackPath = NSBezierPath(roundedRect: barRect, xRadius: 5, yRadius: 5)
        NSColor.quaternaryLabelColor.setFill()
        trackPath.fill()

        let minScale = 30.0
        let maxScale = 100.0
        func xForSPL(_ spl: Double) -> CGFloat {
            let norm = min(max((spl - minScale) / (maxScale - minScale), 0.0), 1.0)
            return padX + CGFloat(norm) * w
        }

        if !model.isIdle && model.currentSPL > minScale {
            let fillW = max(6, xForSPL(model.currentSPL) - padX)
            let fillRect = NSRect(x: padX, y: barY, width: fillW, height: barH)
            let fillPath = NSBezierPath(roundedRect: fillRect, xRadius: 5, yRadius: 5)

            ctx.saveGState()
            fillPath.addClip()
            let grad = NSGradient(colorsAndLocations:
                (NSColor.systemGreen, 0.0),
                (NSColor.systemGreen, 0.57),
                (NSColor.systemOrange, 0.71),
                (NSColor.systemRed, 0.85),
                (NSColor.systemRed, 1.0)
            )
            grad?.draw(in: barRect, angle: 0)
            ctx.restoreGState()
        }

        // Peak-hold tick mark
        if !model.isIdle && model.peakSPL > minScale + 2 {
            let px = xForSPL(model.peakSPL)
            NSColor.labelColor.withAlphaComponent(0.75).setFill()
            NSRect(x: px - 1, y: barY - 1, width: 2, height: barH + 2).fill()
        }

        // Ceiling guard cap line (only shown when actively monitoring headphones)
        if model.showCeilingMarker, let cap = model.ceilingSPL {
            let cx = xForSPL(cap)
            NSColor.systemRed.withAlphaComponent(0.85).setFill()
            NSRect(x: cx - 1, y: barY - 2, width: 2, height: barH + 4).fill()
        }

        // Scale labels under meter (55 / 70 / 80 / 85)
        let tickFont = NSFont.monospacedDigitSystemFont(ofSize: 9.5, weight: .regular)
        let tickAttrs: [NSAttributedString.Key: Any] = [
            .font: tickFont,
            .foregroundColor: NSColor.tertiaryLabelColor,
        ]
        for mark in [55.0, 70.0, 80.0, 85.0] {
            let label = NSAttributedString(string: "\(Int(mark))", attributes: tickAttrs)
            let lx = xForSPL(mark) - label.size().width / 2
            label.draw(at: NSPoint(x: lx, y: barY + barH + 2))
        }

        // 3. Single-line tail-truncated telemetry rows (never clip vertically!)
        let rowAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium),
            .foregroundColor: NSColor.labelColor.withAlphaComponent(0.88),
            .paragraphStyle: truncStyle,
        ]
        let subAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 10.5, weight: .regular),
            .foregroundColor: NSColor.secondaryLabelColor,
            .paragraphStyle: truncStyle,
        ]

        let statsText = "5m Leq \(model.leq5mText) · Dose \(model.doseText) · \(model.remainingText)"
        NSAttributedString(string: statsText, attributes: rowAttrs)
            .draw(with: NSRect(x: padX, y: 78, width: w, height: 16), options: [.truncatesLastVisibleLine, .usesLineFragmentOrigin])

        NSAttributedString(string: model.transducerLine, attributes: subAttrs)
            .draw(with: NSRect(x: padX, y: 98, width: w, height: 15), options: [.truncatesLastVisibleLine, .usesLineFragmentOrigin])

        NSAttributedString(string: "\(model.deviceLine) · \(model.electricalLine)", attributes: subAttrs)
            .draw(with: NSRect(x: padX, y: 115, width: w, height: 15), options: [.truncatesLastVisibleLine, .usesLineFragmentOrigin])

        // Bottom subtle divider
        NSColor.separatorColor.setFill()
        NSRect(x: padX, y: bounds.height - 1, width: w, height: 1).fill()
    }
}
