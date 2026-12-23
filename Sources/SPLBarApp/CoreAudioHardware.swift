import AudioToolbox
import CoreAudio
import Foundation
import SPLBarCore

/// Live snapshot of the currently active macOS CoreAudio default output device.
public struct AudioOutputSnapshot: Equatable, Sendable {
    public let deviceID: AudioDeviceID
    public let name: String
    public let uid: String
    public let transportType: UInt32
    /// Hardware volume attenuation in dB (<= 0.0). Conservative 0.0 dB when device has fixed-level output.
    public let hardwareAttenuationDB: Double
    /// Native minimum hardware dB reported by CoreAudio (default -63.5 dB on Apple Silicon).
    public let minHardwareDB: Double
    /// Native maximum hardware dB reported by CoreAudio (default 0.0 dB).
    public let maxHardwareDB: Double
    /// Virtual main volume scalar (0.0...1.0). Defaults to 1.0 when fixed-output DAC lacks OS volume control.
    public let volumeScalar: Double
    /// Whether the device exposes software/hardware OS volume control.
    public let hasVolumeControl: Bool
    /// Whether output is currently muted.
    public let isMuted: Bool
    /// Whether the device supports native decibel volume read/write.
    public let supportsNativeDecibels: Bool
    /// True if this output is headphones, IEMs, AirPods, or a USB headphone DAC (locale-independent).
    public let isHeadphoneOrDAC: Bool
    /// True if this is a Bluetooth wireless audio device.
    public let isBluetooth: Bool
    /// Machine model identifier (e.g. `Mac14,2`).
    public let macModelIdentifier: String

    /// True if the output is Apple's built-in 3.5mm jack / internal hardware transport.
    public var isBuiltIn: Bool {
        transportType == kAudioDeviceTransportTypeBuiltIn
    }

    public static let empty = AudioOutputSnapshot(
        deviceID: 0,
        name: "No Output Device",
        uid: "",
        transportType: 0,
        hardwareAttenuationDB: -63.5,
        minHardwareDB: -63.5,
        maxHardwareDB: 0.0,
        volumeScalar: 0.0,
        hasVolumeControl: false,
        isMuted: true,
        supportsNativeDecibels: false,
        isHeadphoneOrDAC: false,
        isBluetooth: false,
        macModelIdentifier: "Mac"
    )
}

/// Manages CoreAudio default output inspection, real-time volume/device listeners, and calibrated hardware volume writes.
public final class CoreAudioHardwareMonitor: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.shadjosef.splbar.coreaudio", qos: .userInteractive)
    private let callbackQueue = DispatchQueue(label: "com.shadjosef.splbar.coreaudio.cb", qos: .userInteractive)
    private let macModel: String
    private var observedDeviceID: AudioDeviceID = 0
    private var defaultDeviceListener: AudioObjectPropertyListenerBlock?
    private var volumeListener: AudioObjectPropertyListenerBlock?
    private var onChange: (@Sendable (AudioOutputSnapshot) -> Void)?
    private var deviceCurveExponents: [AudioDeviceID: Double] = [:]

    public init() {
        self.macModel = Self.readMacModelIdentifier()
    }

    public func start(onChange: @escaping @Sendable (AudioOutputSnapshot) -> Void) {
        let initialSnap: AudioOutputSnapshot = queue.sync {
            // Idempotent: remove any previously registered listeners first
            removeDeviceListenersLocked()
            removeDefaultDeviceListenerLocked()
            self.onChange = onChange
            installDefaultDeviceListenerLocked()
            let snap = readSnapshotLocked()
            installDeviceListenersLocked(deviceID: snap.deviceID)
            return snap
        }
        // Dispatch callback outside queue.sync to eliminate any re-entrancy deadlock
        callbackQueue.async {
            onChange(initialSnap)
        }
    }

    public func stop() {
        queue.sync {
            removeDeviceListenersLocked()
            removeDefaultDeviceListenerLocked()
            onChange = nil
        }
    }

    public func currentSnapshot() -> AudioOutputSnapshot {
        queue.sync { readSnapshotLocked() }
    }

    /// Sets the active default output device's hardware volume to `targetDB` (dB <= 0.0).
    /// Returns true only if CoreAudio accepted the hardware volume change.
    @discardableResult
    public func setHardwareAttenuationDB(_ targetDB: Double) -> Bool {
        queue.sync {
            let snap = readSnapshotLocked()
            guard snap.deviceID != 0, snap.hasVolumeControl else { return false }
            let clampedDB = min(max(targetDB, snap.minHardwareDB), snap.maxHardwareDB)

            // 1. Try native decibel setter on main (0) or stereo channels (1 & 2)
            if snap.supportsNativeDecibels {
                if setVolumeDecibelsLocked(deviceID: snap.deviceID, element: kAudioObjectPropertyElementMain, db: Float32(clampedDB)) {
                    return true
                }
                let ok1 = setVolumeDecibelsLocked(deviceID: snap.deviceID, element: 1, db: Float32(clampedDB))
                let ok2 = setVolumeDecibelsLocked(deviceID: snap.deviceID, element: 2, db: Float32(clampedDB))
                if ok1 || ok2 { return true }

                if let scalar = convertDecibelsToScalarLocked(deviceID: snap.deviceID, db: Float32(clampedDB)) {
                    return setVirtualMainVolumeLocked(deviceID: snap.deviceID, scalar: scalar)
                }
            }

            // 2. Fallback for Bluetooth / scalar-only devices
            let scalar = Float32(AcousticCalculator.fallbackDecibelsToScalar(db: clampedDB, minDB: snap.minHardwareDB))
            return setVirtualMainVolumeLocked(deviceID: snap.deviceID, scalar: scalar)
        }
    }

    /// Sets the active output device's perceptual macOS volume scalar (0.0...1.0) directly (for smooth slider control).
    @discardableResult
    public func setVolumeScalar(_ scalar: Double) -> Bool {
        queue.sync {
            let snap = readSnapshotLocked()
            guard snap.deviceID != 0, snap.hasVolumeControl else { return false }
            let clamped = min(max(scalar.isFinite ? scalar : 0.0, 0.0), 1.0)
            if setVirtualMainVolumeLocked(deviceID: snap.deviceID, scalar: Float32(clamped)) {
                return true
            }
            let exp = curveExponentLocked(for: snap)
            let db = VolumeCurveMath.db(forScalar: clamped, minDB: snap.minHardwareDB, maxDB: snap.maxHardwareDB, exponent: exp)
            return setVolumeDecibelsLocked(deviceID: snap.deviceID, element: kAudioObjectPropertyElementMain, db: Float32(db))
        }
    }

    /// Computes exact macOS Volume HUD slider percentage (0...100) corresponding to a given hardware dB attenuation.
    /// Uses the device's live-inferred perceptual `VirtualMainVolume` taper exponent `k` (exact `k = 2.0` on Apple Silicon).
    public func volumePercent(forHardwareDB db: Double) -> Int {
        queue.sync {
            let snap = readSnapshotLocked()
            let exp = curveExponentLocked(for: snap)
            let s = VolumeCurveMath.scalar(forDB: db, minDB: snap.minHardwareDB, maxDB: snap.maxHardwareDB, exponent: exp)
            return Int(round(s * 100.0))
        }
    }

    /// Zero-permission CoreAudio check: returns true if any external app (e.g. Chrome, Spotify, Music)
    /// is actively outputting audio right now. Used to detect silent TCC-blocked taps accurately.
    public func hasActiveExternalAudioProcess() -> Bool {
        guard #available(macOS 14.2, *) else { return false }
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyProcessObjectList,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size) == noErr,
              size > 0 else { return false }
        let count = Int(size) / MemoryLayout<AudioObjectID>.size
        var procs = [AudioObjectID](repeating: 0, count: count)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &procs) == noErr else {
            return false
        }
        let myPID = ProcessInfo.processInfo.processIdentifier
        for p in procs {
            var running: UInt32 = 0
            var runSize = UInt32(MemoryLayout<UInt32>.size)
            var runAddr = AudioObjectPropertyAddress(
                mSelector: kAudioProcessPropertyIsRunningOutput,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            guard AudioObjectGetPropertyData(p, &runAddr, 0, nil, &runSize, &running) == noErr,
                  running != 0 else { continue }

            var pid: pid_t = 0
            var pidSize = UInt32(MemoryLayout<pid_t>.size)
            var pidAddr = AudioObjectPropertyAddress(
                mSelector: kAudioProcessPropertyPID,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            if AudioObjectGetPropertyData(p, &pidAddr, 0, nil, &pidSize, &pid) == noErr, pid == myPID {
                continue
            }
            return true
        }
        return false
    }

    private func curveExponentLocked(for snap: AudioOutputSnapshot) -> Double {
        if let inferred = VolumeCurveMath.inferExponent(
            scalar: snap.volumeScalar,
            db: snap.hardwareAttenuationDB,
            minDB: snap.minHardwareDB,
            maxDB: snap.maxHardwareDB
        ), snap.supportsNativeDecibels && !snap.isMuted {
            deviceCurveExponents[snap.deviceID] = inferred
            return inferred
        }
        if let cached = deviceCurveExponents[snap.deviceID] {
            return cached
        }
        // Apple Built-In audio HAL (AppleCS42L84Audio / AppleHDA) uses quadratic perceptual taper k = 2.0
        if snap.uid.lowercased().hasPrefix("builtin") {
            return 2.0
        }
        return 1.0
    }

    // MARK: - CoreAudio Listeners

    private func installDefaultDeviceListenerLocked() {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            guard let self else { return }
            let snap = self.readSnapshotLocked()
            self.installDeviceListenersLocked(deviceID: snap.deviceID)
            if let cb = self.onChange {
                self.callbackQueue.async { cb(snap) }
            }
        }
        self.defaultDeviceListener = block
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &addr, queue, block)
    }

    private func removeDefaultDeviceListenerLocked() {
        guard let block = defaultDeviceListener else { return }
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &addr, queue, block)
        defaultDeviceListener = nil
    }

    private func installDeviceListenersLocked(deviceID: AudioDeviceID) {
        if observedDeviceID == deviceID && volumeListener != nil { return }
        removeDeviceListenersLocked()
        guard deviceID != 0 else { return }

        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            guard let self else { return }
            let snap = self.readSnapshotLocked()
            if let cb = self.onChange {
                self.callbackQueue.async { cb(snap) }
            }
        }
        self.volumeListener = block
        self.observedDeviceID = deviceID

        let selectors: [(AudioObjectPropertySelector, AudioObjectPropertyElement)] = [
            (kAudioDevicePropertyVolumeDecibels, kAudioObjectPropertyElementMain),
            (kAudioDevicePropertyVolumeDecibels, 1),
            (kAudioDevicePropertyVolumeDecibels, 2),
            (kAudioHardwareServiceDeviceProperty_VirtualMainVolume, kAudioObjectPropertyElementMain),
            (kAudioDevicePropertyMute, kAudioObjectPropertyElementMain),
            (kAudioDevicePropertyMute, 1),
            (kAudioDevicePropertyMute, 2),
            (kAudioDevicePropertyDataSource, kAudioObjectPropertyElementMain),
        ]
        for (sel, elem) in selectors {
            var addr = AudioObjectPropertyAddress(mSelector: sel, mScope: kAudioDevicePropertyScopeOutput, mElement: elem)
            if AudioObjectHasProperty(deviceID, &addr) {
                AudioObjectAddPropertyListenerBlock(deviceID, &addr, queue, block)
            }
        }
    }

    private func removeDeviceListenersLocked() {
        guard observedDeviceID != 0, let block = volumeListener else { return }
        let selectors: [(AudioObjectPropertySelector, AudioObjectPropertyElement)] = [
            (kAudioDevicePropertyVolumeDecibels, kAudioObjectPropertyElementMain),
            (kAudioDevicePropertyVolumeDecibels, 1),
            (kAudioDevicePropertyVolumeDecibels, 2),
            (kAudioHardwareServiceDeviceProperty_VirtualMainVolume, kAudioObjectPropertyElementMain),
            (kAudioDevicePropertyMute, kAudioObjectPropertyElementMain),
            (kAudioDevicePropertyMute, 1),
            (kAudioDevicePropertyMute, 2),
            (kAudioDevicePropertyDataSource, kAudioObjectPropertyElementMain),
        ]
        for (sel, elem) in selectors {
            var addr = AudioObjectPropertyAddress(mSelector: sel, mScope: kAudioDevicePropertyScopeOutput, mElement: elem)
            AudioObjectRemovePropertyListenerBlock(observedDeviceID, &addr, queue, block)
        }
        observedDeviceID = 0
        volumeListener = nil
    }

    // MARK: - CoreAudio Property Queries

    private func readSnapshotLocked() -> AudioOutputSnapshot {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var devID: AudioDeviceID = 0
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &devID) == noErr,
              devID != 0 else {
            return .empty
        }

        let name = readStringProperty(deviceID: devID, selector: kAudioObjectPropertyName) ?? "Unknown Output"
        let uid = readStringProperty(deviceID: devID, selector: kAudioDevicePropertyDeviceUID) ?? ""
        let transport = readUInt32Property(deviceID: devID, selector: kAudioDevicePropertyTransportType, scope: kAudioObjectPropertyScopeGlobal) ?? 0
        let dataSource = readUInt32Property(deviceID: devID, selector: kAudioDevicePropertyDataSource, scope: kAudioDevicePropertyScopeOutput) ?? 0

        // Scalar volume (0...1). Conservative default 1.0 (0 dB FS) if device is fixed-output without OS volume control!
        var scalar: Float32 = 1.0
        var hasScalarVol = false
        var scalarAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        if AudioObjectHasProperty(devID, &scalarAddr) {
            var scalarSize = UInt32(MemoryLayout<Float32>.size)
            if AudioObjectGetPropertyData(devID, &scalarAddr, 0, nil, &scalarSize, &scalar) == noErr {
                hasScalarVol = true
            }
        }

        // Native decibel range & level (check element 0 first, then conservative max(ch1, ch2))
        var supportsNativeDB = false
        var minDB = -63.5
        var maxDB = 0.0
        var hwDB = hasScalarVol
            ? AcousticCalculator.fallbackScalarToDecibels(scalar: Double(scalar), minDB: minDB)
            : 0.0

        if let (db0, range0) = readNativeDecibelsLocked(deviceID: devID, element: kAudioObjectPropertyElementMain) {
            supportsNativeDB = true
            hwDB = Double(db0)
            minDB = range0.mMinimum
            maxDB = range0.mMaximum
        } else {
            let ch1 = readNativeDecibelsLocked(deviceID: devID, element: 1)
            let ch2 = readNativeDecibelsLocked(deviceID: devID, element: 2)
            if let c1 = ch1, let c2 = ch2 {
                supportsNativeDB = true
                hwDB = Double(max(c1.0, c2.0)) // Conservative: louder channel governs ear safety
                minDB = min(c1.1.mMinimum, c2.1.mMinimum)
                maxDB = max(c1.1.mMaximum, c2.1.mMaximum)
            } else if let c = ch1 ?? ch2 {
                supportsNativeDB = true
                hwDB = Double(c.0)
                minDB = c.1.mMinimum
                maxDB = c.1.mMaximum
            }
        }

        let hasVolCtrl = supportsNativeDB || hasScalarVol
        let isMuted = readMuteLocked(deviceID: devID) || (hasVolCtrl && scalar <= 0.0005)
        let isBT = (transport == kAudioDeviceTransportTypeBluetooth || transport == kAudioDeviceTransportTypeBluetoothLE)
        let isHeadphone = Self.classifyHeadphoneOrDAC(name: name, uid: uid, transportType: transport, dataSource: dataSource)

        if supportsNativeDB && hasScalarVol && !isMuted,
           let inferred = VolumeCurveMath.inferExponent(scalar: Double(scalar), db: hwDB, minDB: minDB, maxDB: maxDB) {
            deviceCurveExponents[devID] = inferred
        }

        return AudioOutputSnapshot(
            deviceID: devID,
            name: name,
            uid: uid,
            transportType: transport,
            hardwareAttenuationDB: isMuted ? -120.0 : hwDB,
            minHardwareDB: minDB,
            maxHardwareDB: maxDB,
            volumeScalar: Double(scalar),
            hasVolumeControl: hasVolCtrl,
            isMuted: isMuted,
            supportsNativeDecibels: supportsNativeDB,
            isHeadphoneOrDAC: isHeadphone,
            isBluetooth: isBT,
            macModelIdentifier: macModel
        )
    }

    private func readNativeDecibelsLocked(deviceID: AudioDeviceID, element: AudioObjectPropertyElement) -> (Float32, AudioValueRange)? {
        var dbAddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyVolumeDecibels,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: element
        )
        guard AudioObjectHasProperty(deviceID, &dbAddr) else { return nil }
        var dbVal: Float32 = 0
        var dbSize = UInt32(MemoryLayout<Float32>.size)
        guard AudioObjectGetPropertyData(deviceID, &dbAddr, 0, nil, &dbSize, &dbVal) == noErr else { return nil }

        var rangeAddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyVolumeRangeDecibels,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: element
        )
        var range = AudioValueRange(mMinimum: -63.5, mMaximum: 0.0)
        var rangeSize = UInt32(MemoryLayout<AudioValueRange>.size)
        _ = AudioObjectGetPropertyData(deviceID, &rangeAddr, 0, nil, &rangeSize, &range)
        return (dbVal, range)
    }

    private func convertDecibelsToScalarLocked(deviceID: AudioDeviceID, db: Float32) -> Float32? {
        for elem: AudioObjectPropertyElement in [kAudioObjectPropertyElementMain, 1, 2] {
            var addr = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyVolumeDecibelsToScalar,
                mScope: kAudioDevicePropertyScopeOutput,
                mElement: elem
            )
            guard AudioObjectHasProperty(deviceID, &addr) else { continue }
            var val = db
            var size = UInt32(MemoryLayout<Float32>.size)
            if AudioObjectGetPropertyData(deviceID, &addr, 0, nil, &size, &val) == noErr {
                return min(max(val, 0.0), 1.0)
            }
        }
        return nil
    }

    private func setVolumeDecibelsLocked(deviceID: AudioDeviceID, element: AudioObjectPropertyElement, db: Float32) -> Bool {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyVolumeDecibels,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: element
        )
        guard AudioObjectHasProperty(deviceID, &addr) else { return false }
        var settable: DarwinBoolean = false
        guard AudioObjectIsPropertySettable(deviceID, &addr, &settable) == noErr, settable.boolValue else { return false }
        var val = db
        let size = UInt32(MemoryLayout<Float32>.size)
        return AudioObjectSetPropertyData(deviceID, &addr, 0, nil, size, &val) == noErr
    }

    private func setVirtualMainVolumeLocked(deviceID: AudioDeviceID, scalar: Float32) -> Bool {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectHasProperty(deviceID, &addr) else { return false }
        var settable: DarwinBoolean = false
        guard AudioObjectIsPropertySettable(deviceID, &addr, &settable) == noErr, settable.boolValue else { return false }
        var val = min(max(scalar, 0.0), 1.0)
        let size = UInt32(MemoryLayout<Float32>.size)
        return AudioObjectSetPropertyData(deviceID, &addr, 0, nil, size, &val) == noErr
    }

    private func readMuteLocked(deviceID: AudioDeviceID) -> Bool {
        func queryMute(_ elem: AudioObjectPropertyElement) -> Bool? {
            var addr = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyMute,
                mScope: kAudioDevicePropertyScopeOutput,
                mElement: elem
            )
            guard AudioObjectHasProperty(deviceID, &addr) else { return nil }
            var mute: UInt32 = 0
            var size = UInt32(MemoryLayout<UInt32>.size)
            guard AudioObjectGetPropertyData(deviceID, &addr, 0, nil, &size, &mute) == noErr else { return nil }
            return mute != 0
        }
        if let m0 = queryMute(kAudioObjectPropertyElementMain) { return m0 }
        let m1 = queryMute(1)
        let m2 = queryMute(2)
        if let a = m1, let b = m2 { return a && b }
        return (m1 ?? m2) ?? false
    }

    private func readStringProperty(deviceID: AudioDeviceID, selector: AudioObjectPropertySelector) -> String? {
        var addr = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var cfStr: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(deviceID, &addr, 0, nil, &size, &cfStr) == noErr else { return nil }
        return cfStr?.takeRetainedValue() as String?
    }

    private func readUInt32Property(deviceID: AudioDeviceID, selector: AudioObjectPropertySelector, scope: AudioObjectPropertyScope) -> UInt32? {
        var addr = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: scope,
            mElement: kAudioObjectPropertyElementMain
        )
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(deviceID, &addr, 0, nil, &size, &value) == noErr else { return nil }
        return value
    }

    private static func readMacModelIdentifier() -> String {
        var size: Int = 0
        sysctlbyname("hw.model", nil, &size, nil, 0)
        guard size > 0 else { return "Mac" }
        var buf = [CChar](repeating: 0, count: size)
        sysctlbyname("hw.model", &buf, &size, nil, 0)
        return String(decoding: buf.prefix(while: { $0 != 0 }).map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    /// Locale-independent headphone/IEM/DAC detection using CoreAudio UID, DataSource FourCC ('hdpn'/'ispk'), and transport type.
    public static func classifyHeadphoneOrDAC(name: String, uid: String, transportType: UInt32, dataSource: UInt32) -> Bool {
        let lowerName = name.lowercased()
        let lowerUID = uid.lowercased()

        // 1. Always exclude AirPlay, HDMI, DisplayPort, and external monitors/TVs/soundbars
        if transportType == kAudioDeviceTransportTypeAirPlay
            || transportType == kAudioDeviceTransportTypeHDMI
            || transportType == kAudioDeviceTransportTypeDisplayPort {
            return false
        }
        if lowerName.contains("soundbar") || lowerName.contains("apple tv") || lowerName.contains("homepod")
            || lowerName.contains("studio display") || lowerName.contains("pro display")
            || lowerName.contains("ultrafine") || lowerName.contains("monitor") {
            return false
        }

        // 2. Locale-independent CoreAudio UID & FourCC checks for Apple Built-In 3.5mm Jack vs Speakers
        let fourCCHeadphones: UInt32 = 0x6864706E // 'hdpn'
        let fourCCInternalSpeaker: UInt32 = 0x6973706B // 'ispk'
        if dataSource == fourCCHeadphones || lowerUID.contains("builtinheadphone") {
            return true
        }
        if dataSource == fourCCInternalSpeaker || lowerUID.contains("builtinspeaker") {
            return false
        }

        // 3. Name heuristics for multilingual headphone & USB/BT DAC models
        if lowerName.contains("speakers") || lowerName.contains("høyttalere") || lowerName.contains("lautsprecher") {
            return false
        }
        if lowerName.contains("headphone") || lowerName.contains("hodetelefon") || lowerName.contains("kopfhörer")
            || lowerName.contains("airpods") || lowerName.contains("earpods") || lowerName.contains("beats")
            || lowerName.contains("dac") || lowerName.contains("usb-c to 3.5mm") || lowerName.contains("headset")
            || lowerName.contains("buds") || lowerName.contains("wh-1000") || lowerName.contains("wf-1000")
            || lowerName.contains("bose") || lowerName.contains("sennheiser") || lowerName.contains("fiio")
            || lowerName.contains("qudelix") || lowerName.contains("topping") || lowerName.contains("schiit")
            || lowerName.contains("moondrop") || lowerName.contains("focusrite") {
            return true
        }

        if transportType == kAudioDeviceTransportTypeBluetooth
            || transportType == kAudioDeviceTransportTypeBluetoothLE
            || transportType == kAudioDeviceTransportTypeUSB {
            return true
        }
        return false
    }
}
