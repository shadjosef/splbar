import Foundation
import SPLBarCore

/// Persistent local user configuration and 7-day NIOSH dose storage (zero telemetry, 100% local).
@MainActor
public final class SettingsStore {
    private let defaults = UserDefaults.standard
    private let doseFileURL: URL?

    private enum Keys {
        static let schemaVersion = "splbar.settingsSchemaVersion"
        static let selectedTransducerID = "splbar.selectedTransducerID"
        static let customName = "splbar.customTransducer.name"
        static let customIsVrms = "splbar.customTransducer.isVrms"
        static let customSensitivity = "splbar.customTransducer.sensitivity"
        static let customImpedance = "splbar.customTransducer.impedance"

        static let dacMode = "splbar.dac.mode"
        static let customDACVrms = "splbar.dac.customVrms"
        static let customDACZout = "splbar.dac.customZout"

        static let ceilingGuard = "splbar.ceilingGuardMode"
        static let guardBehavior = "splbar.guardBehavior"
        static let weighting = "splbar.weighting"
        static let headphonesOnly = "splbar.headphonesOnly"
    }

    public init() {
        if let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
            let dir = appSupport.appendingPathComponent("SPLBar", isDirectory: true)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            self.doseFileURL = dir.appendingPathComponent("dose_history.json")
        } else {
            self.doseFileURL = nil
        }
        migrateIfNeeded()
    }

    /// Clean migration from v0.1.0 (which forced static 80 dB lock out of the box) to v0.2.0 opt-in defaults.
    private func migrateIfNeeded() {
        let ver = defaults.integer(forKey: Keys.schemaVersion)
        if ver < 2 {
            // If upgrading from v0.1.0 where user never explicitly set a guard behavior, unlock volume safely
            if defaults.string(forKey: Keys.guardBehavior) == nil {
                defaults.set(CeilingGuardMode.off.rawValue, forKey: Keys.ceilingGuard)
                defaults.set(GuardBehavior.liveSignalCap.rawValue, forKey: Keys.guardBehavior)
            }
            defaults.set(2, forKey: Keys.schemaVersion)
        }
    }

    public var selectedTransducerID: String {
        get { defaults.string(forKey: Keys.selectedTransducerID) ?? TransducerCatalog.defaultProfileID }
        set { defaults.set(newValue, forKey: Keys.selectedTransducerID) }
    }

    public var customTransducer: TransducerProfile {
        get {
            let name = defaults.string(forKey: Keys.customName) ?? "My Custom IEM"
            let isVrms = defaults.bool(forKey: Keys.customIsVrms)
            let rawSens = defaults.object(forKey: Keys.customSensitivity) as? Double ?? 110.0
            let rawZ = defaults.object(forKey: Keys.customImpedance) as? Double ?? 16.0
            let sens = rawSens.isFinite ? min(max(rawSens, 40.0), 160.0) : 110.0
            let z = rawZ.isFinite ? min(max(rawZ, 1.0), 2000.0) : 16.0
            let spec: SensitivitySpec = isVrms
                ? .dbPerVrms(db: sens, impedanceOhms: z)
                : .dbPerMilliwatt(db: sens, impedanceOhms: z)
            return TransducerProfile(id: "custom_user", brand: "", model: name, category: .custom, sensitivity: spec)
        }
        set {
            defaults.set(newValue.model, forKey: Keys.customName)
            switch newValue.sensitivity {
            case .dbPerVrms(let db, let z):
                defaults.set(true, forKey: Keys.customIsVrms)
                defaults.set(db.isFinite ? min(max(db, 40.0), 160.0) : 115.0, forKey: Keys.customSensitivity)
                defaults.set(z.isFinite ? min(max(z, 1.0), 2000.0) : 16.0, forKey: Keys.customImpedance)
            case .dbPerMilliwatt(let db, let z):
                defaults.set(false, forKey: Keys.customIsVrms)
                defaults.set(db.isFinite ? min(max(db, 40.0), 160.0) : 110.0, forKey: Keys.customSensitivity)
                defaults.set(z.isFinite ? min(max(z, 1.0), 2000.0) : 16.0, forKey: Keys.customImpedance)
            case .bluetoothFullScale(let fs):
                defaults.set(true, forKey: Keys.customIsVrms)
                defaults.set(fs.isFinite ? min(max(fs, 60.0), 130.0) : 100.0, forKey: Keys.customSensitivity)
                defaults.set(32.0, forKey: Keys.customImpedance)
            }
        }
    }

    public var activeTransducer: TransducerProfile {
        if selectedTransducerID == "custom_user" {
            return customTransducer
        }
        return TransducerCatalog.profile(withID: selectedTransducerID)
            ?? TransducerCatalog.profile(withID: TransducerCatalog.defaultProfileID)!
    }

    public var dacProfile: DACProfile {
        get {
            let raw = defaults.string(forKey: Keys.dacMode) ?? "auto"
            switch raw {
            case "apple_m_lowz": return .appleSiliconLowZ
            case "apple_m_highz": return .appleSiliconHighZ
            case "apple_usbc_us": return .appleUSBC_US
            case "apple_usbc_eu": return .appleUSBC_EU
            case "standard_1v": return .standard1V
            case "desktop_2v": return .desktop2V
            case "custom":
                let rawV = defaults.object(forKey: Keys.customDACVrms) as? Double ?? 1.25
                let rawZ = defaults.object(forKey: Keys.customDACZout) as? Double ?? 0.5
                let v = rawV.isFinite ? min(max(rawV, 0.05), 30.0) : 1.25
                let z = rawZ.isFinite ? min(max(rawZ, 0.0), 500.0) : 0.5
                return .custom(vrms: v, outputImpedanceOhms: z)
            default:
                return .autoDetect
            }
        }
        set {
            defaults.set(newValue.id, forKey: Keys.dacMode)
            if case .custom(let v, let z) = newValue {
                defaults.set(v.isFinite ? min(max(v, 0.05), 30.0) : 1.25, forKey: Keys.customDACVrms)
                defaults.set(z.isFinite ? min(max(z, 0.0), 500.0) : 0.5, forKey: Keys.customDACZout)
            }
        }
    }

    /// Defaults to `.off` (Monitor Only) so SPLBar never hijacks the user's volume keys without explicit opt-in.
    public var ceilingGuard: CeilingGuardMode {
        get {
            guard defaults.object(forKey: Keys.ceilingGuard) != nil else { return .off }
            return CeilingGuardMode(rawValue: defaults.integer(forKey: Keys.ceilingGuard)) ?? .off
        }
        set { defaults.set(newValue.rawValue, forKey: Keys.ceilingGuard) }
    }

    /// How the guard enforces the cap when enabled (defaults to signal-aware Live Signal Cap).
    public var guardBehavior: GuardBehavior {
        get {
            guard let raw = defaults.string(forKey: Keys.guardBehavior),
                  let b = GuardBehavior(rawValue: raw) else { return .liveSignalCap }
            return b
        }
        set { defaults.set(newValue.rawValue, forKey: Keys.guardBehavior) }
    }

    public var weighting: FrequencyWeighting {
        get {
            guard let raw = defaults.string(forKey: Keys.weighting),
                  let w = FrequencyWeighting(rawValue: raw) else { return .aWeighted }
            return w
        }
        set { defaults.set(newValue.rawValue, forKey: Keys.weighting) }
    }

    public var headphonesOnly: Bool {
        get {
            if defaults.object(forKey: Keys.headphonesOnly) == nil { return true }
            return defaults.bool(forKey: Keys.headphonesOnly)
        }
        set { defaults.set(newValue, forKey: Keys.headphonesOnly) }
    }

    // MARK: - Dose Persistence

    public func loadDoseHistory() -> [DailyDoseRecord] {
        guard let url = doseFileURL,
              let data = try? Data(contentsOf: url),
              let records = try? JSONDecoder().decode([DailyDoseRecord].self, from: data) else {
            return []
        }
        return records
    }

    public func saveDoseHistory(_ records: [DailyDoseRecord]) {
        guard let url = doseFileURL,
              let data = try? JSONEncoder().encode(records) else { return }
        DispatchQueue.global(qos: .utility).async {
            try? data.write(to: url, options: [.atomic])
        }
    }

    public func saveDoseHistorySync(_ records: [DailyDoseRecord]) {
        guard let url = doseFileURL,
              let data = try? JSONEncoder().encode(records) else { return }
        try? data.write(to: url, options: [.atomic])
    }
}
