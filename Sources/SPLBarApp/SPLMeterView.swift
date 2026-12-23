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
    public var volumeScalar: Double
    public var hasVolumeControl: Bool
    public var isMuted: Bool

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
        ceilingSPL: nil,
        leq5mText: "—",
        doseText: "0.0%",
        remainingText: ">24h safe",
        deviceLine: "External Headphones",
        electricalLine: "DAC —",
        transducerLine: "Standard IEM (105 dB/mW)",
        volumeScalar: 0.5,
        hasVolumeControl: true,
        isMuted: false
    )
}

/// Crisp native CoreGraphics + AppKit live dB SPL header card with inline volume slider.
@MainActor
public final class SPLMeterView: NSView {
    private var model: MeterViewModel = .placeholder
    private let volumeSlider = NSSlider()
    private let volumeIcon = NSImageView()
    private let volumePctLabel = NSTextField(labelWithString: "50%")
    private var isUserDraggingSlider = false

    /// Called continuously while the user drags the inline volume slider (0.0...1.0).
    public var onVolumeSliderChanged: ((Double) -> Void)?

    public override var isFlipped: Bool { true }

    public init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 358, height: 174))
        setupVolumeRow()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) not supported")
    }

    private func setupVolumeRow() {
        let padX: CGFloat = 14
        let rowY: CGFloat = 140

        volumeIcon.frame = NSRect(x: padX, y: rowY + 3, width: 15, height: 15)
        volumeIcon.imageScaling = .scaleProportionallyDown
        volumeIcon.contentTintColor = .secondaryLabelColor
        volumeIcon.image = NSImage(systemSymbolName: "speaker.wave.2.fill", accessibilityDescription: "Volume")

        volumeSlider.frame = NSRect(x: padX + 20, y: rowY, width: bounds.width - padX * 2 - 58, height: 20)
        volumeSlider.minValue = 0.0
        volumeSlider.maxValue = 1.0
        volumeSlider.doubleValue = 0.5
        volumeSlider.isContinuous = true
        volumeSlider.controlSize = .small
        volumeSlider.target = self
        volumeSlider.action = #selector(sliderMoved(_:))

        volumePctLabel.frame = NSRect(x: bounds.width - padX - 36, y: rowY + 3, width: 36, height: 15)
        volumePctLabel.alignment = .right
        volumePctLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        volumePctLabel.textColor = .secondaryLabelColor

        addSubview(volumeIcon)
        addSubview(volumeSlider)
        addSubview(volumePctLabel)
    }

    @objc private func sliderMoved(_ sender: NSSlider) {
        let ev = NSApp.currentEvent?.type
        if ev == .leftMouseDown || ev == .leftMouseDragged {
            isUserDraggingSlider = true
        } else {
            isUserDraggingSlider = false
        }
        let val = min(max(sender.doubleValue, 0.0), 1.0)
        volumePctLabel.stringValue = "\(Int(round(val * 100.0)))%"
        onVolumeSliderChanged?(val)
    }

    public func update(_ newModel: MeterViewModel) {
        let sliderEnabled = newModel.hasVolumeControl
        volumeSlider.isEnabled = sliderEnabled
        if !isUserDraggingSlider {
            volumeSlider.doubleValue = newModel.isMuted ? 0.0 : newModel.volumeScalar
            let pct = newModel.isMuted ? 0 : Int(round(newModel.volumeScalar * 100.0))
            volumePctLabel.stringValue = sliderEnabled ? "\(pct)%" : "Fix"
        }
        let iconName = newModel.isMuted || newModel.volumeScalar <= 0.01 ? "speaker.slash.fill" : "speaker.wave.2.fill"
        if volumeIcon.image?.name() != iconName {
            volumeIcon.image = NSImage(systemSymbolName: iconName, accessibilityDescription: "Volume")
        }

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
        let isWarningBadge = model.statusBadge.contains("Low App")
            || model.statusBadge.contains("Tap")
            || model.statusBadge == "Capped!"
        let pillColor = isWarningBadge ? NSColor.systemOrange : zoneColor(model.zone, muted: model.isIdle)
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

        // Ceiling guard cap line (only shown when Hearing Guard is actively enabled)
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

        // 3. Single-line telemetry rows (cleanly sized for 358 pt card — zero truncation!)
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
