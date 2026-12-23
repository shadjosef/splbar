import Foundation

/// How a headphone or IEM specifies its acoustic sensitivity.
public enum SensitivitySpec: Codable, Equatable, Hashable, Sendable {
    /// Decibels SPL per 1 milliwatt at a given nominal impedance (e.g., 110 dB/mW @ 16 Ω).
    case dbPerMilliwatt(db: Double, impedanceOhms: Double)
    /// Decibels SPL per 1 Vrms (e.g., 119 dB/Vrms @ 18 Ω).
    case dbPerVrms(db: Double, impedanceOhms: Double)
    /// Calibrated wireless/Bluetooth profile whose internal DSP defines full-scale SPL at 100% macOS volume + 0 dBFS.
    case bluetoothFullScale(fullScaleSPL: Double)

    /// Nominal load impedance in Ohms (`nil` for Bluetooth profiles).
    public var impedanceOhms: Double? {
        switch self {
        case .dbPerMilliwatt(_, let z), .dbPerVrms(_, let z):
            let safeZ = z.isFinite ? z : 16.0
            return min(max(safeZ, 1.0), 2000.0)
        case .bluetoothFullScale:
            return nil
        }
    }

    /// Converts any wired sensitivity specification into dB SPL per 1 Vrms.
    /// Formula: S_Vrms = S_mW + 10 * log10(1000 / Z_load)
    public var sensitivityDBPerVrms: Double? {
        switch self {
        case .dbPerMilliwatt(let db, let z):
            let safeDB = db.isFinite ? min(max(db, 40.0), 160.0) : 110.0
            let clampedZ = min(max(z.isFinite ? z : 16.0, 1.0), 2000.0)
            return safeDB + 10.0 * log10(1000.0 / clampedZ)
        case .dbPerVrms(let db, _):
            return db.isFinite ? min(max(db, 40.0), 165.0) : 115.0
        case .bluetoothFullScale:
            return nil
        }
    }

    /// Human-readable spec summary.
    public var summary: String {
        switch self {
        case .dbPerMilliwatt(let db, let z):
            let vrms = sensitivityDBPerVrms ?? db
            return String(format: "%.1f dB/mW @ %.0f Ω (%.1f dB/V)", db, z, vrms)
        case .dbPerVrms(let db, let z):
            return String(format: "%.1f dB/V @ %.0f Ω", db, z)
        case .bluetoothFullScale(let fs):
            return String(format: "Wireless calibrated (~%.0f dB FS)", fs)
        }
    }
}

/// Transducer category for organizing the menu picker.
public enum TransducerCategory: String, Codable, CaseIterable, Sendable {
    case generic = "Reference / Generic"
    case iemPopular = "Popular IEMs"
    case iemAudiophile = "Audiophile IEMs"
    case studioHeadphones = "Studio & Over-Ear"
    case appleWireless = "Apple / Wireless"
    case custom = "Custom"
}

/// Represents a specific IEM, headphone, or wireless earbud model.
public struct TransducerProfile: Codable, Equatable, Hashable, Identifiable, Sendable {
    public let id: String
    public let brand: String
    public let model: String
    public let category: TransducerCategory
    public let sensitivity: SensitivitySpec

    public init(
        id: String,
        brand: String,
        model: String,
        category: TransducerCategory,
        sensitivity: SensitivitySpec
    ) {
        self.id = id
        self.brand = brand
        self.model = model
        self.category = category
        self.sensitivity = sensitivity
    }

    public var displayName: String {
        brand.isEmpty ? model : "\(brand) \(model)"
    }

    public var isWireless: Bool {
        if case .bluetoothFullScale = sensitivity { return true }
        return false
    }
}

/// Represents the DAC / headphone amplifier output voltage and output impedance.
public enum DACProfile: Codable, Equatable, Hashable, Sendable {
    /// Automatically resolves Apple Silicon high-impedance jack (1.25 Vrms <150 Ω, 3.0 Vrms ≥150 Ω) or Apple USB-C dongle.
    case autoDetect
    /// Apple Silicon 3.5mm jack low-impedance mode (<150 Ω): 1.25 Vrms, ~0.4 Ω Zout.
    case appleSiliconLowZ
    /// Apple Silicon 3.5mm jack high-impedance mode (≥150 Ω): 3.00 Vrms, ~0.4 Ω Zout.
    case appleSiliconHighZ
    /// Apple USB-C to 3.5mm Dongle (US A2049): 1.00 Vrms, ~0.9 Ω Zout.
    case appleUSBC_US
    /// Apple USB-C to 3.5mm Dongle (EU / EEA A2155): 0.50 Vrms, ~0.9 Ω Zout.
    case appleUSBC_EU
    /// Standard Mac / portable 3.5mm jack: 1.00 Vrms, ~1.0 Ω Zout.
    case standard1V
    /// Balanced or desktop headphone amp (2.00 Vrms, ~0.5 Ω Zout).
    case desktop2V
    /// User-defined DAC RMS voltage and output impedance.
    case custom(vrms: Double, outputImpedanceOhms: Double)

    public var id: String {
        switch self {
        case .autoDetect: return "auto"
        case .appleSiliconLowZ: return "apple_m_lowz"
        case .appleSiliconHighZ: return "apple_m_highz"
        case .appleUSBC_US: return "apple_usbc_us"
        case .appleUSBC_EU: return "apple_usbc_eu"
        case .standard1V: return "standard_1v"
        case .desktop2V: return "desktop_2v"
        case .custom: return "custom"
        }
    }

    public var displayName: String {
        switch self {
        case .autoDetect: return "Auto-Detect (Mac Hardware)"
        case .appleSiliconLowZ: return "Apple Silicon 3.5mm · Low-Z (1.25 Vrms)"
        case .appleSiliconHighZ: return "Apple Silicon 3.5mm · High-Z (3.00 Vrms)"
        case .appleUSBC_US: return "Apple USB-C Dongle · US (1.00 Vrms)"
        case .appleUSBC_EU: return "Apple USB-C Dongle · EU (0.50 Vrms)"
        case .standard1V: return "Standard 3.5mm Jack (1.00 Vrms)"
        case .desktop2V: return "Desktop DAC / Amp (2.00 Vrms)"
        case .custom(let v, let z): return String(format: "Custom DAC (%.2f Vrms · %.1f Ω)", v, z)
        }
    }
}

/// Concrete resolved analog electrical parameters for a DAC + load pair.
public struct ResolvedDACSpec: Equatable, Sendable {
    public let label: String
    public let maxVrms: Double
    public let outputImpedanceOhms: Double

    public init(label: String, maxVrms: Double, outputImpedanceOhms: Double) {
        self.label = label
        let safeV = maxVrms.isFinite ? maxVrms : 1.0
        let safeZ = outputImpedanceOhms.isFinite ? outputImpedanceOhms : 0.5
        self.maxVrms = min(max(safeV, 0.01), 30.0)
        self.outputImpedanceOhms = min(max(safeZ, 0.0), 500.0)
    }
}

/// Pure acoustic physics engine for converting digital dBFS + CoreAudio hardware dB into calibrated dB SPL.
public enum AcousticCalculator {
    /// Standard reference loudness (dBFS) for modern mastered streaming music (Spotify / YouTube / SoundCloud).
    public static let referenceTrackLUFS: Double = -14.0

    /// Returns true if the Mac `hw.model` has Apple's high-impedance adaptive 3.5mm jack (1.25 Vrms / 3.0 Vrms).
    /// Covers MacBook Pro 14"/16" (2021+), MacBook Air M2+ (Mac14,2+), Mac Studio, Mac mini M2+, iMac M3+.
    public static func supportsHighImpedanceJack(macModelIdentifier: String) -> Bool {
        let model = macModelIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
        if model.hasPrefix("MacBookPro18,") { return true }
        // Modern Apple Silicon identifiers: Mac13,* (Mac Studio), Mac14,* (M2 Air/Pro/mini), Mac15,* (M3), Mac16,* (M4), Mac17,*+
        if model.hasPrefix("Mac") && !model.hasPrefix("MacBook") && !model.hasPrefix("Macmini") && !model.hasPrefix("MacPro") {
            let digits = model.dropFirst(3).prefix(while: { $0.isNumber })
            if let major = Int(digits), major >= 13 {
                return true
            }
        }
        return false
    }

    /// Resolves the concrete output voltage and output impedance for a selected DAC profile, Mac model, CoreAudio device, and transducer.
    public static func resolveDAC(
        profile: DACProfile,
        macModelIdentifier: String,
        outputDeviceName: String,
        transducer: TransducerProfile,
        preferEURegionForUSBC: Bool = true,
        isBuiltInOutput: Bool = true
    ) -> ResolvedDACSpec {
        switch profile {
        case .appleSiliconLowZ:
            return ResolvedDACSpec(label: "Apple Silicon 3.5mm Low-Z", maxVrms: 1.25, outputImpedanceOhms: 0.4)
        case .appleSiliconHighZ:
            return ResolvedDACSpec(label: "Apple Silicon 3.5mm High-Z", maxVrms: 3.00, outputImpedanceOhms: 0.4)
        case .appleUSBC_US:
            return ResolvedDACSpec(label: "Apple USB-C Dongle (US)", maxVrms: 1.00, outputImpedanceOhms: 0.9)
        case .appleUSBC_EU:
            return ResolvedDACSpec(label: "Apple USB-C Dongle (EU)", maxVrms: 0.50, outputImpedanceOhms: 0.9)
        case .standard1V:
            return ResolvedDACSpec(label: "Standard 1.0 Vrms Jack", maxVrms: 1.00, outputImpedanceOhms: 1.0)
        case .desktop2V:
            return ResolvedDACSpec(label: "Desktop DAC 2.0 Vrms", maxVrms: 2.00, outputImpedanceOhms: 0.5)
        case .custom(let v, let z):
            return ResolvedDACSpec(label: "Custom DAC", maxVrms: v, outputImpedanceOhms: z)
        case .autoDetect:
            let lower = outputDeviceName.lowercased()
            if lower.contains("usb-c to 3.5mm") || lower.contains("headphone jack adapter") {
                return preferEURegionForUSBC
                    ? ResolvedDACSpec(label: "Auto · Apple USB-C (EU Region)", maxVrms: 0.50, outputImpedanceOhms: 0.9)
                    : ResolvedDACSpec(label: "Auto · Apple USB-C (US Region)", maxVrms: 1.00, outputImpedanceOhms: 0.9)
            }
            if !isBuiltInOutput {
                return ResolvedDACSpec(label: "Auto · External USB DAC (Set Custom)", maxVrms: 1.00, outputImpedanceOhms: 1.0)
            }
            if supportsHighImpedanceJack(macModelIdentifier: macModelIdentifier) {
                let z = transducer.sensitivity.impedanceOhms ?? 32.0
                if z >= 150.0 {
                    return ResolvedDACSpec(label: "Auto · \(macModelIdentifier) High-Z", maxVrms: 3.00, outputImpedanceOhms: 0.4)
                } else {
                    return ResolvedDACSpec(label: "Auto · \(macModelIdentifier) Low-Z", maxVrms: 1.25, outputImpedanceOhms: 0.4)
                }
            }
            return ResolvedDACSpec(label: "Auto · Standard Mac Jack", maxVrms: 1.00, outputImpedanceOhms: 1.0)
        }
    }

    /// Computes full-scale acoustic output (dB SPL at 0 dBFS digital signal and 0.0 dB hardware attenuation).
    public static func fullScaleSPL(transducer: TransducerProfile, dac: ResolvedDACSpec) -> Double {
        switch transducer.sensitivity {
        case .bluetoothFullScale(let fs):
            return fs
        case .dbPerMilliwatt, .dbPerVrms:
            guard let sensVrms = transducer.sensitivity.sensitivityDBPerVrms,
                  let zLoad = transducer.sensitivity.impedanceOhms else {
                return 115.0
            }
            let divider = zLoad / (zLoad + dac.outputImpedanceOhms)
            let effectiveVrms = max(dac.maxVrms * divider, 1e-6)
            return sensVrms + 20.0 * log10(effectiveVrms)
        }
    }

    /// Computes instantaneous or smoothed calibrated dB SPL.
    /// - Parameters:
    ///   - fullScaleSPL: Acoustic SPL at 0 dBFS & 0 dB hardware volume.
    ///   - hardwareAttenuationDB: CoreAudio DAC attenuation in dB (<= 0.0, e.g., -31.75 dB).
    ///   - signalDBFS: Live audio RMS or peak level in dBFS (<= 0.0, e.g., -14.0 dBFS).
    public static func liveSPL(
        fullScaleSPL: Double,
        hardwareAttenuationDB: Double,
        signalDBFS: Double
    ) -> Double {
        return fullScaleSPL + hardwareAttenuationDB + signalDBFS
    }

    /// Computes the live RMS voltage delivered to the headphone terminals in millivolts (mVrms).
    public static func deliveredMillivolts(
        dac: ResolvedDACSpec,
        transducer: TransducerProfile,
        hardwareAttenuationDB: Double,
        signalDBFS: Double
    ) -> Double {
        let zLoad = transducer.sensitivity.impedanceOhms ?? 32.0
        let divider = zLoad / (zLoad + dac.outputImpedanceOhms)
        let totalDB = hardwareAttenuationDB + signalDBFS
        let vrms = dac.maxVrms * divider * pow(10.0, totalDB / 20.0)
        return max(vrms * 1000.0, 0.0)
    }

    /// Computes the required CoreAudio hardware attenuation (dB <= 0.0) so a reference track (-14 LUFS) plays at `targetSPL`.
    public static func targetHardwareAttenuationDB(
        targetListeningSPL: Double,
        fullScaleSPL: Double,
        referenceTrackDBFS: Double = referenceTrackLUFS,
        minHardwareDB: Double = -63.5,
        maxHardwareDB: Double = 0.0
    ) -> Double {
        let rawDB = targetListeningSPL - fullScaleSPL - referenceTrackDBFS
        return min(max(rawDB, minHardwareDB), maxHardwareDB)
    }

    /// Estimates the maximum continuous listening SPL (for a -14 LUFS track) at the current hardware attenuation.
    public static func estimatedContinuousSPL(
        fullScaleSPL: Double,
        hardwareAttenuationDB: Double,
        referenceTrackDBFS: Double = referenceTrackLUFS
    ) -> Double {
        return fullScaleSPL + hardwareAttenuationDB + referenceTrackDBFS
    }

    /// Converts a hardware volume scalar (0.0...1.0) into approximate attenuation dB when a device lacks native dB queries.
    public static func fallbackScalarToDecibels(scalar: Double, minDB: Double = -63.5) -> Double {
        let s = min(max(scalar, 0.0), 1.0)
        if s <= 0.0001 { return -120.0 }
        return minDB * (1.0 - s)
    }

    /// Inverse of `fallbackScalarToDecibels` for setting volume on devices that only accept scalar volume.
    public static func fallbackDecibelsToScalar(db: Double, minDB: Double = -63.5) -> Double {
        if db <= minDB { return 0.0 }
        if db >= 0.0 { return 1.0 }
        return min(max(1.0 - (db / minDB), 0.0), 1.0)
    }
}

/// Curated built-in catalog of 36+ real-world IEMs, studio headphones, and Apple wireless devices.
public enum TransducerCatalog {
    public static let defaultProfileID = "generic_iem_standard"

    public static let builtIn: [TransducerProfile] = [
        // Reference / Generic
        TransducerProfile(
            id: "generic_iem_standard",
            brand: "",
            model: "Standard IEM (105 dB/mW)",
            category: .generic,
            sensitivity: .dbPerMilliwatt(db: 105.0, impedanceOhms: 24.0)
        ),
        TransducerProfile(
            id: "generic_iem_high_sens",
            brand: "",
            model: "High-Sens IEM (112 dB/mW)",
            category: .generic,
            sensitivity: .dbPerMilliwatt(db: 112.0, impedanceOhms: 16.0)
        ),
        TransducerProfile(
            id: "generic_over_ear_lowz",
            brand: "",
            model: "Portable Over-Ear (100 dB/mW)",
            category: .generic,
            sensitivity: .dbPerMilliwatt(db: 100.0, impedanceOhms: 32.0)
        ),

        // Popular IEMs
        TransducerProfile(
            id: "moondrop_chu2",
            brand: "Moondrop",
            model: "Chu II",
            category: .iemPopular,
            sensitivity: .dbPerVrms(db: 119.0, impedanceOhms: 18.0)
        ),
        TransducerProfile(
            id: "moondrop_aria2",
            brand: "Moondrop",
            model: "Aria 2",
            category: .iemPopular,
            sensitivity: .dbPerVrms(db: 122.0, impedanceOhms: 33.0)
        ),
        TransducerProfile(
            id: "truthear_zero_red",
            brand: "Truthear",
            model: "x Crinacle Zero:RED",
            category: .iemPopular,
            sensitivity: .dbPerVrms(db: 117.5, impedanceOhms: 17.5)
        ),
        TransducerProfile(
            id: "truthear_hexa",
            brand: "Truthear",
            model: "Hexa",
            category: .iemPopular,
            sensitivity: .dbPerVrms(db: 120.0, impedanceOhms: 20.5)
        ),
        TransducerProfile(
            id: "truthear_gate",
            brand: "Truthear",
            model: "Gate",
            category: .iemPopular,
            sensitivity: .dbPerVrms(db: 122.0, impedanceOhms: 28.0)
        ),
        TransducerProfile(
            id: "truthear_nova",
            brand: "Truthear",
            model: "Nova",
            category: .iemPopular,
            sensitivity: .dbPerVrms(db: 123.0, impedanceOhms: 14.8)
        ),
        TransducerProfile(
            id: "7hz_zero2",
            brand: "7Hz",
            model: "Salnotes Zero:2",
            category: .iemPopular,
            sensitivity: .dbPerVrms(db: 108.0, impedanceOhms: 32.0)
        ),
        TransducerProfile(
            id: "tangzu_waner",
            brand: "Tangzu",
            model: "Wan'er S.G",
            category: .iemPopular,
            sensitivity: .dbPerMilliwatt(db: 107.0, impedanceOhms: 20.0)
        ),
        TransducerProfile(
            id: "kiwi_ears_cadenza",
            brand: "Kiwi Ears",
            model: "Cadenza",
            category: .iemPopular,
            sensitivity: .dbPerMilliwatt(db: 110.0, impedanceOhms: 32.0)
        ),
        TransducerProfile(
            id: "simgot_ew200",
            brand: "Simgot",
            model: "EW200",
            category: .iemPopular,
            sensitivity: .dbPerVrms(db: 126.0, impedanceOhms: 16.0)
        ),
        TransducerProfile(
            id: "simgot_ea500lm",
            brand: "Simgot",
            model: "EA500LM",
            category: .iemPopular,
            sensitivity: .dbPerVrms(db: 123.0, impedanceOhms: 21.0)
        ),
        TransducerProfile(
            id: "simgot_supermix4",
            brand: "Simgot",
            model: "SuperMix 4",
            category: .iemPopular,
            sensitivity: .dbPerVrms(db: 120.0, impedanceOhms: 7.2)
        ),
        TransducerProfile(
            id: "shure_se215",
            brand: "Shure",
            model: "SE215",
            category: .iemPopular,
            sensitivity: .dbPerMilliwatt(db: 107.0, impedanceOhms: 17.0)
        ),
        TransducerProfile(
            id: "apple_earpods",
            brand: "Apple",
            model: "EarPods (3.5mm / USB-C)",
            category: .iemPopular,
            sensitivity: .dbPerMilliwatt(db: 109.0, impedanceOhms: 42.0)
        ),

        // Audiophile IEMs
        TransducerProfile(
            id: "moondrop_blessing3",
            brand: "Moondrop",
            model: "Blessing 3",
            category: .iemAudiophile,
            sensitivity: .dbPerVrms(db: 120.0, impedanceOhms: 14.8)
        ),
        TransducerProfile(
            id: "moondrop_kato",
            brand: "Moondrop",
            model: "Kato",
            category: .iemAudiophile,
            sensitivity: .dbPerVrms(db: 123.0, impedanceOhms: 32.0)
        ),
        TransducerProfile(
            id: "letshuoer_s12pro",
            brand: "Letshuoer",
            model: "S12 Pro (Planar)",
            category: .iemAudiophile,
            sensitivity: .dbPerMilliwatt(db: 102.0, impedanceOhms: 16.0)
        ),
        TransducerProfile(
            id: "7hz_timeless",
            brand: "7Hz",
            model: "Timeless (Planar)",
            category: .iemAudiophile,
            sensitivity: .dbPerMilliwatt(db: 104.0, impedanceOhms: 14.8)
        ),
        TransducerProfile(
            id: "kiwi_ears_orchestra_lite",
            brand: "Kiwi Ears",
            model: "Orchestra Lite",
            category: .iemAudiophile,
            sensitivity: .dbPerMilliwatt(db: 112.0, impedanceOhms: 16.0)
        ),
        TransducerProfile(
            id: "sennheiser_ie200",
            brand: "Sennheiser",
            model: "IE 200",
            category: .iemAudiophile,
            sensitivity: .dbPerVrms(db: 119.0, impedanceOhms: 18.0)
        ),
        TransducerProfile(
            id: "sennheiser_ie600",
            brand: "Sennheiser",
            model: "IE 600",
            category: .iemAudiophile,
            sensitivity: .dbPerVrms(db: 118.0, impedanceOhms: 18.0)
        ),
        TransducerProfile(
            id: "thieaudio_hype4",
            brand: "ThieAudio",
            model: "Hype 4",
            category: .iemAudiophile,
            sensitivity: .dbPerVrms(db: 105.0, impedanceOhms: 17.0)
        ),
        TransducerProfile(
            id: "thieaudio_monarch_mk3",
            brand: "ThieAudio",
            model: "Monarch MkIII",
            category: .iemAudiophile,
            sensitivity: .dbPerMilliwatt(db: 99.0, impedanceOhms: 20.0)
        ),
        TransducerProfile(
            id: "sony_ier_m9",
            brand: "Sony",
            model: "IER-M9",
            category: .iemAudiophile,
            sensitivity: .dbPerMilliwatt(db: 103.0, impedanceOhms: 20.0)
        ),

        // Studio & Over-Ear Headphones
        TransducerProfile(
            id: "sennheiser_hd600",
            brand: "Sennheiser",
            model: "HD 600 (300 Ω)",
            category: .studioHeadphones,
            sensitivity: .dbPerMilliwatt(db: 97.0, impedanceOhms: 300.0)
        ),
        TransducerProfile(
            id: "sennheiser_hd650",
            brand: "Sennheiser",
            model: "HD 650 / HD 6XX (300 Ω)",
            category: .studioHeadphones,
            sensitivity: .dbPerVrms(db: 103.0, impedanceOhms: 300.0)
        ),
        TransducerProfile(
            id: "sennheiser_hd560s",
            brand: "Sennheiser",
            model: "HD 560S (120 Ω)",
            category: .studioHeadphones,
            sensitivity: .dbPerVrms(db: 110.0, impedanceOhms: 120.0)
        ),
        TransducerProfile(
            id: "beyerdynamic_dt770_80",
            brand: "Beyerdynamic",
            model: "DT 770 Pro (80 Ω)",
            category: .studioHeadphones,
            sensitivity: .dbPerMilliwatt(db: 96.0, impedanceOhms: 80.0)
        ),
        TransducerProfile(
            id: "beyerdynamic_dt770_250",
            brand: "Beyerdynamic",
            model: "DT 770 Pro (250 Ω)",
            category: .studioHeadphones,
            sensitivity: .dbPerMilliwatt(db: 96.0, impedanceOhms: 250.0)
        ),
        TransducerProfile(
            id: "beyerdynamic_dt1990",
            brand: "Beyerdynamic",
            model: "DT 1990 Pro (250 Ω)",
            category: .studioHeadphones,
            sensitivity: .dbPerMilliwatt(db: 102.0, impedanceOhms: 250.0)
        ),
        TransducerProfile(
            id: "sony_mdr7506",
            brand: "Sony",
            model: "MDR-7506 (63 Ω)",
            category: .studioHeadphones,
            sensitivity: .dbPerMilliwatt(db: 106.0, impedanceOhms: 63.0)
        ),
        TransducerProfile(
            id: "ath_m50x",
            brand: "Audio-Technica",
            model: "ATH-M50x (38 Ω)",
            category: .studioHeadphones,
            sensitivity: .dbPerMilliwatt(db: 99.0, impedanceOhms: 38.0)
        ),
        TransducerProfile(
            id: "hifiman_sundara",
            brand: "HiFiMAN",
            model: "Sundara (37 Ω)",
            category: .studioHeadphones,
            sensitivity: .dbPerMilliwatt(db: 94.0, impedanceOhms: 37.0)
        ),
        TransducerProfile(
            id: "koss_porta_pro",
            brand: "Koss",
            model: "Porta Pro (60 Ω)",
            category: .studioHeadphones,
            sensitivity: .dbPerMilliwatt(db: 101.0, impedanceOhms: 60.0)
        ),

        // Apple Wireless (0 dBFS Full-Scale Estimates calibrated to iOS Headphone Audio Levels: ~100.5 dBA on -14 dBFS music at 100% vol)
        TransducerProfile(
            id: "apple_airpods_pro",
            brand: "Apple",
            model: "AirPods Pro (2 / 3)",
            category: .appleWireless,
            sensitivity: .bluetoothFullScale(fullScaleSPL: 114.5)
        ),
        TransducerProfile(
            id: "apple_airpods_max",
            brand: "Apple",
            model: "AirPods Max",
            category: .appleWireless,
            sensitivity: .bluetoothFullScale(fullScaleSPL: 114.5)
        ),
        TransducerProfile(
            id: "apple_airpods_4",
            brand: "Apple",
            model: "AirPods (3 / 4)",
            category: .appleWireless,
            sensitivity: .bluetoothFullScale(fullScaleSPL: 113.0)
        ),
    ]

    public static func profile(withID id: String) -> TransducerProfile? {
        builtIn.first { $0.id == id }
    }
}
