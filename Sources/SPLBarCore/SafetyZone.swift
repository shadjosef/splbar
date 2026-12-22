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

/// How the hearing protection guard enforces the chosen SPL cap.
public enum GuardBehavior: String, Codable, CaseIterable, Sendable {
    /// Never modifies macOS hardware volume (meter + alerts only). Safe default.
    case monitorOnly = "monitor_only"
    /// Signal-aware real-time limiter: only steps down hardware volume if actual measured live dB(A) exceeds the cap.
    /// Never fights your volume keys on quiet tracks, podcasts, or lowered in-app sliders.
    case liveSignalCap = "live_signal_cap"
    /// One-shot Anti-Flashbang on plug-in / output switch: drops unsafe leftover volume once when headphones connect,
    /// then leaves your volume keys completely free while listening.
    case plugInOnly = "plug_in_only"
    /// Strict static hardware ceiling calibrated to -14 LUFS regardless of live audio loudness.
    case strictHardwareLock = "strict_hardware_lock"

    public var title: String {
        switch self {
        case .monitorOnly: return "Monitor Only (Never Touch Volume)"
        case .liveSignalCap: return "Smart Live Limiter (Signal-Aware · Recommended)"
        case .plugInOnly: return "Plug-In Anti-Flashbang (Clamp Once on Connect)"
        case .strictHardwareLock: return "Strict Hardware Lock (Static -14 LUFS)"
        }
    }

    public var shortLabel: String {
        switch self {
        case .monitorOnly: return "Off"
        case .liveSignalCap: return "Smart"
        case .plugInOnly: return "Plug-In"
        case .strictHardwareLock: return "Lock"
        }
    }
}

/// Anti-flashbang / loudness cap target in dB(A).
public enum CeilingGuardMode: Int, Codable, CaseIterable, Sendable {
    case off = 0
    case cap75 = 75
    case cap80 = 80
    case cap85 = 85
    case cap90 = 90

    public var maxContinuousSPL: Double? {
        self == .off ? nil : Double(rawValue)
    }

    public var title: String {
        switch self {
        case .off: return "Off (Monitor Only)"
        case .cap75: return "75 dB (All-Day Safe)"
        case .cap80: return "80 dB (WHO Recommended)"
        case .cap85: return "85 dB (NIOSH 8h Limit)"
        case .cap90: return "90 dB (Flashbang Protection Only)"
        }
    }

    public var shortLabel: String {
        self == .off ? "Off" : "\(rawValue) dB"
    }

    /// Computes the static maximum permitted hardware DAC attenuation (dB <= 0.0) for plug-in & strict modes (-14 LUFS reference).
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

    /// Signal-aware live limiter calculation: given actual measured live dB(A) and current hardware dB,
    /// returns a reduced hardware dB ONLY when real audio actually exceeds the cap.
    /// - Instant clamp on flashbang spikes (`liveSPL > cap + instantSpikeMarginDB`).
    /// - Sustained clamp when `sustainedOverSeconds >= sustainedThresholdSeconds`.
    /// - Returns `nil` when audio is safely below cap (never fights volume keys on quiet music!).
    public func liveLimitedHardwareDB(
        liveSPLDBA: Double,
        currentHardwareDB: Double,
        sustainedOverSeconds: Double,
        minHardwareDB: Double = -63.5,
        maxHardwareDB: Double = 0.0,
        instantSpikeMarginDB: Double = 4.0,
        sustainedMarginDB: Double = 1.0,
        sustainedThresholdSeconds: Double = 0.75
    ) -> Double? {
        guard let cap = maxContinuousSPL,
              liveSPLDBA.isFinite,
              currentHardwareDB.isFinite else { return nil }

        let excess = liveSPLDBA - cap
        let isFlashbangSpike = excess >= instantSpikeMarginDB
        let isSustainedOver = excess >= sustainedMarginDB && sustainedOverSeconds >= sustainedThresholdSeconds

        guard isFlashbangSpike || isSustainedOver else { return nil }

        // Step down by exact excess plus a gentle 1.0 dB hysteresis margin so audio lands cleanly under cap
        let reduction = excess + (isFlashbangSpike ? 1.5 : 1.0)
        let targetDB = min(max(currentHardwareDB - reduction, minHardwareDB), maxHardwareDB)

        // Never propose turning volume UP, and ignore sub-0.5 dB jitter
        guard targetDB < currentHardwareDB - 0.5 else { return nil }
        return targetDB
    }
}

/// Pure perceptual macOS VirtualMainVolume curve math (`scalar = x^k`, where `x = (dB - minDB) / (maxDB - minDB)`).
/// Apple Silicon built-in audio (`AppleCS42L84Audio`) uses exact quadratic taper `k = 2.0` (`dB = minDB + span * sqrt(scalar)`).
public enum VolumeCurveMath {
    /// Infers the perceptual taper exponent `k` from a single live mid-range `(scalar, dB)` sample.
    /// Returns `nil` near endpoints (`0%` or `100%`) where logs lose precision.
    public static func inferExponent(
        scalar: Double,
        db: Double,
        minDB: Double,
        maxDB: Double
    ) -> Double? {
        let span = maxDB - minDB
        guard span > 1.0, scalar.isFinite, db.isFinite else { return nil }
        let x = (db - minDB) / span
        guard scalar > 0.04, scalar < 0.96, x > 0.04, x < 0.96 else { return nil }
        let k = log(scalar) / log(x)
        guard k.isFinite else { return nil }
        return min(max(k, 0.5), 4.0)
    }

    /// Maps a target hardware attenuation `dB` to the macOS HUD slider scalar (`0.0...1.0`).
    public static func scalar(forDB db: Double, minDB: Double, maxDB: Double, exponent: Double) -> Double {
        let span = maxDB - minDB
        guard span > 0.1, db.isFinite else { return 0.0 }
        let x = min(max((db - minDB) / span, 0.0), 1.0)
        if x <= 0.0 { return 0.0 }
        if x >= 1.0 { return 1.0 }
        let safeK = exponent.isFinite ? min(max(exponent, 0.5), 4.0) : 1.0
        return min(max(pow(x, safeK), 0.0), 1.0)
    }

    /// Maps a macOS HUD slider scalar (`0.0...1.0`) back to hardware attenuation `dB`.
    public static func db(forScalar scalar: Double, minDB: Double, maxDB: Double, exponent: Double) -> Double {
        let s = min(max(scalar.isFinite ? scalar : 0.0, 0.0), 1.0)
        if s <= 0.0001 { return minDB }
        if s >= 0.9999 { return maxDB }
        let safeK = exponent.isFinite ? min(max(exponent, 0.5), 4.0) : 1.0
        let x = pow(s, 1.0 / safeK)
        return minDB + (maxDB - minDB) * x
    }
}
