import Foundation

/// Hearing safety zone based on WHO / NIOSH exposure guidelines.
public enum SafetyZone: String, Equatable, Sendable {
    /// Quiet / idle / safe indefinite listening (<= 70 dBA).
    case safe
    /// Elevated listening (70 < L <= 80 dBA — safe for long sessions, monitor duration).
    case moderate
    /// High exposure (> 80 dBA — rapid NIOSH dose accumulation).
    case danger

    public static func classify(spl: Double) -> SafetyZone {
        if spl > 80.0 { return .danger }
        if spl > 70.0 { return .moderate }
        return .safe
    }

    public var label: String {
        switch self {
        case .safe: return "Safe"
        case .moderate: return "Elevated"
        case .danger: return "Loud"
        }
    }
}

/// Curated 1-click calibrated volume presets for deep work, focus, and music.
public struct ListeningPreset: Equatable, Identifiable, Sendable {
    public let id: String
    public let name: String
    public let targetSPL: Double
    public let subtitle: String

    public init(id: String, name: String, targetSPL: Double, subtitle: String) {
        self.id = id
        self.name = name
        self.targetSPL = targetSPL
        self.subtitle = subtitle
    }

    public static let defaults: [ListeningPreset] = [
        ListeningPreset(id: "study", name: "Study", targetSPL: 55.0, subtitle: "Low fatigue · deep work"),
        ListeningPreset(id: "focus", name: "Focus", targetSPL: 65.0, subtitle: "Moderate · zero daily dose"),
        ListeningPreset(id: "music", name: "Music", targetSPL: 75.0, subtitle: "Engaging · safe all day"),
        ListeningPreset(id: "max_safe", name: "Max Safe", targetSPL: 80.0, subtitle: "NIOSH 8h+ safe boundary"),
    ]
}

/// Anti-flashbang hardware ceiling modes.
/// Caps the macOS hardware volume so a typical -14 LUFS track cannot exceed `maxContinuousSPL`
/// (which keeps full-scale 0 dBFS flashbang transients under `maxContinuousSPL + 14 dB`).
public enum CeilingGuardMode: Int, Codable, CaseIterable, Sendable {
    case off = 0
    case cap70 = 70
    case cap75 = 75
    case cap80 = 80
    case cap85 = 85

    public var maxContinuousSPL: Double? {
        self == .off ? nil : Double(rawValue)
    }

    public var title: String {
        switch self {
        case .off: return "Off (Uncapped)"
        case .cap70: return "Cap at 70 dB (Study / Ultra-Safe)"
        case .cap75: return "Cap at 75 dB (All-Day Safe)"
        case .cap80: return "Cap at 80 dB (Recommended)"
        case .cap85: return "Cap at 85 dB (NIOSH 8h Limit)"
        }
    }

    public var shortLabel: String {
        self == .off ? "Off" : "\(rawValue) dB"
    }

    /// Computes the maximum permitted hardware DAC attenuation (dB <= 0.0) for this ceiling mode.
    public func maxAllowedHardwareDB(
        fullScaleSPL: Double,
        minHardwareDB: Double = -63.5,
        maxHardwareDB: Double = 0.0
    ) -> Double? {
        guard let cap = maxContinuousSPL else { return nil }
        return AcousticCalculator.targetHardwareAttenuationDB(
            targetListeningSPL: cap,
            fullScaleSPL: fullScaleSPL,
            referenceTrackDBFS: AcousticCalculator.referenceTrackLUFS,
            minHardwareDB: minHardwareDB,
            maxHardwareDB: maxHardwareDB
        )
    }
}
