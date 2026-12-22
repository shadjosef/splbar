import CoreAudio
import Foundation
import os
import SPLBarCore

/// State of the native macOS CoreAudio Process Tap.
public enum AudioTapStatus: Equatable, Sendable {
    case stopped
    case starting
    case running
    case permissionOrInitFailed(String)
}

/// Thread-safe snapshot drained from the CoreAudio Process Tap accumulator on each UI tick.
public struct AudioTapReading: Equatable, Sendable {
    public let measurement: StereoLevelAnalyzer.Measurement
    public let sampleRate: Double
    /// Monotonic uptime timestamp of the last audio buffer observed.
    public let monotonicTimestamp: TimeInterval
    /// Total audio frames integrated into this measurement (0 if no fresh buffers arrived).
    public let frameCount: Int
    public let receivedAnyAudio: Bool

    public static let idle = AudioTapReading(
        measurement: .silent,
        sampleRate: 48_000.0,
        monotonicTimestamp: 0,
        frameCount: 0,
        receivedAnyAudio: false
    )
}

/// Zero-driver, read-only system audio meter using macOS 14.2+ CoreAudio Process Taps (`CATapDescription`).
/// - Uses `muteBehavior = .unmuted` so playback is never delayed, altered, or interrupted.
/// - Runs DSP lock-free on the dedicated audio callback queue and continuously accumulates 100% of frames
///   between UI polls (zero dropped transients, zero missed NIOSH dose energy).
/// - Uses `withLockIfAvailable` on the audio path so the real-time callback never blocks on UI contention.
public final class ProcessAudioTap: @unchecked Sendable {
    private let sharedState = OSAllocatedUnfairLock(initialState: SharedAccumulator())
    private var tapID: AudioObjectID = kAudioObjectUnknown
    private var aggregateDeviceID: AudioDeviceID = kAudioObjectUnknown
    private var ioProcID: AudioDeviceIOProcID?
    private var formatListener: AudioObjectPropertyListenerBlock?

    private let lifecycleQueue = DispatchQueue(label: "com.shadjosef.splbar.tap", qos: .utility)
    private let ioQueue = DispatchQueue(label: "com.shadjosef.splbar.tap.io", qos: .userInteractive)
    private var onStatusChange: (@Sendable (AudioTapStatus) -> Void)?

    // Audio-callback-owned DSP state (never accessed concurrently while IOProc is active)
    private var ioAnalyzer = StereoLevelAnalyzer(sampleRate: 48_000.0)
    private var ioIsNonInterleaved: Bool = false
    private var ioIsSupportedFloat32: Bool = true
    private var ioSampleRate: Double = 48_000.0
    private var pendingLocalBlock = StereoLevelAnalyzer.EnergyBlock.empty

    private struct SharedAccumulator {
        var status: AudioTapStatus = .stopped
        var accumulated = StereoLevelAnalyzer.EnergyBlock.empty
        var lastMeasurement: StereoLevelAnalyzer.Measurement = .silent
        var lastTimestamp: TimeInterval = 0
        var sampleRate: Double = 48_000.0
        var receivedAnyAudio: Bool = false
    }

    public init() {}

    public func setStatusHandler(_ handler: (@Sendable (AudioTapStatus) -> Void)?) {
        lifecycleQueue.async {
            self.onStatusChange = handler
        }
    }

    public var status: AudioTapStatus {
        sharedState.withLock { $0.status }
    }

    /// Atomically drains all audio frames accumulated since the last call (lossless peak & NIOSH integration).
    public func consumeReading() -> AudioTapReading {
        sharedState.withLock { st in
            let frames = st.accumulated.frameCount
            if frames > 0 {
                let m = st.accumulated.toMeasurement()
                st.lastMeasurement = m
                st.accumulated = .empty
                if !m.isSilent { st.receivedAnyAudio = true }
                return AudioTapReading(
                    measurement: m,
                    sampleRate: st.sampleRate,
                    monotonicTimestamp: st.lastTimestamp,
                    frameCount: frames,
                    receivedAnyAudio: st.receivedAnyAudio
                )
            }
            return AudioTapReading(
                measurement: st.lastMeasurement,
                sampleRate: st.sampleRate,
                monotonicTimestamp: st.lastTimestamp,
                frameCount: 0,
                receivedAnyAudio: st.receivedAnyAudio
            )
        }
    }

    public func start() {
        lifecycleQueue.async {
            let current = self.sharedState.withLock { $0.status }
            if current == .running || current == .starting { return }
            self.setStatusLocked(.starting)
            self.startLocked()
        }
    }

    public func stop() {
        lifecycleQueue.async {
            self.stopLocked()
        }
    }

    public func stopSync() {
        lifecycleQueue.sync {
            self.stopLocked()
        }
    }

    public func restart() {
        lifecycleQueue.async {
            self.stopLocked()
            self.setStatusLocked(.starting)
            self.startLocked()
        }
    }

    private func setStatusLocked(_ newStatus: AudioTapStatus) {
        sharedState.withLock { $0.status = newStatus }
        onStatusChange?(newStatus)
    }

    private func startLocked() {
        guard #available(macOS 14.2, *) else {
            setStatusLocked(.permissionOrInitFailed("Requires macOS 14.2+"))
            return
        }

        let desc = CATapDescription(stereoGlobalTapButExcludeProcesses: [])
        desc.name = "SPLBar Acoustic Meter"
        desc.isPrivate = true
        desc.muteBehavior = .unmuted

        var newTapID: AudioObjectID = kAudioObjectUnknown
        let tapStatus = AudioHardwareCreateProcessTap(desc, &newTapID)
        guard tapStatus == noErr, newTapID != kAudioObjectUnknown else {
            setStatusLocked(.permissionOrInitFailed("Audio Capture permission needed (OSStatus \(tapStatus))"))
            return
        }
        self.tapID = newTapID

        refreshTapFormatLocked(tapID: newTapID)

        // Build a private, tap-only aggregate device (zero hardware subdevices required for read-only metering)
        let aggUID = "com.shadjosef.splbar.tapagg.\(UUID().uuidString)"
        let tapDict: [String: Any] = [
            kAudioSubTapUIDKey: desc.uuid.uuidString,
            kAudioSubTapDriftCompensationKey: true,
        ]
        let aggDesc: [String: Any] = [
            kAudioAggregateDeviceNameKey: "SPLBar Meter Tap",
            kAudioAggregateDeviceUIDKey: aggUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceTapListKey: [tapDict],
        ]

        var aggID: AudioDeviceID = kAudioObjectUnknown
        let aggStatus = AudioHardwareCreateAggregateDevice(aggDesc as CFDictionary, &aggID)
        guard aggStatus == noErr, aggID != kAudioObjectUnknown else {
            AudioHardwareDestroyProcessTap(newTapID)
            self.tapID = kAudioObjectUnknown
            setStatusLocked(.permissionOrInitFailed("Aggregate device failed (OSStatus \(aggStatus))"))
            return
        }
        self.aggregateDeviceID = aggID

        // Monitor tap format/sample-rate changes mid-session (e.g. Audio MIDI Setup or Bluetooth A2DP/HFP switches)
        var fmtAddr = AudioObjectPropertyAddress(
            mSelector: kAudioTapPropertyFormat,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            guard let self else { return }
            self.lifecycleQueue.async {
                guard self.tapID != kAudioObjectUnknown else { return }
                self.refreshTapFormatLocked(tapID: self.tapID)
            }
        }
        self.formatListener = listener
        AudioObjectAddPropertyListenerBlock(newTapID, &fmtAddr, lifecycleQueue, listener)

        var procID: AudioDeviceIOProcID?
        let procStatus = AudioDeviceCreateIOProcIDWithBlock(&procID, aggID, ioQueue) { [weak self] _, inInputData, _, _, _ in
            guard let self else { return }
            self.handleAudioBuffers(inInputData)
        }
        guard procStatus == noErr, let procID else {
            cleanupLocked()
            setStatusLocked(.permissionOrInitFailed("IOProc setup failed (OSStatus \(procStatus))"))
            return
        }
        self.ioProcID = procID

        let startStatus = AudioDeviceStart(aggID, procID)
        guard startStatus == noErr else {
            cleanupLocked()
            setStatusLocked(.permissionOrInitFailed("Tap start failed (OSStatus \(startStatus))"))
            return
        }

        setStatusLocked(.running)
    }

    private func refreshTapFormatLocked(tapID: AudioObjectID) {
        var asbd = AudioStreamBasicDescription()
        var asbdSize = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        var fmtAddr = AudioObjectPropertyAddress(
            mSelector: kAudioTapPropertyFormat,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let fmtStatus = AudioObjectGetPropertyData(tapID, &fmtAddr, 0, nil, &asbdSize, &asbd)
        let sr = (fmtStatus == noErr && asbd.mSampleRate.isFinite && asbd.mSampleRate >= 8000.0) ? asbd.mSampleRate : 48_000.0
        let nonInterleaved = (fmtStatus == noErr) ? ((asbd.mFormatFlags & kAudioFormatFlagIsNonInterleaved) != 0) : false
        let isLinearPCM = (fmtStatus != noErr) || (asbd.mFormatID == kAudioFormatLinearPCM)
        let isFloat = (fmtStatus != noErr) || ((asbd.mFormatFlags & kAudioFormatFlagIsFloat) != 0)
        let is32Bit = (fmtStatus != noErr) || (asbd.mBitsPerChannel == 32)
        let isNativeEndian = (fmtStatus != noErr) || ((asbd.mFormatFlags & kAudioFormatFlagIsBigEndian) == 0)
        let supported = isLinearPCM && isFloat && is32Bit && isNativeEndian

        ioQueue.async { [weak self] in
            guard let self else { return }
            self.ioSampleRate = sr
            self.ioIsNonInterleaved = nonInterleaved
            self.ioIsSupportedFloat32 = supported
            self.ioAnalyzer.updateSampleRate(sr)
        }
        sharedState.withLock { $0.sampleRate = sr }
    }

    private func cleanupLocked() {
        if let listener = formatListener, tapID != kAudioObjectUnknown {
            var fmtAddr = AudioObjectPropertyAddress(
                mSelector: kAudioTapPropertyFormat,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListenerBlock(tapID, &fmtAddr, lifecycleQueue, listener)
            self.formatListener = nil
        }
        if aggregateDeviceID != kAudioObjectUnknown {
            if let procID = ioProcID {
                AudioDeviceStop(aggregateDeviceID, procID)
                AudioDeviceDestroyIOProcID(aggregateDeviceID, procID)
                self.ioProcID = nil
            }
            AudioHardwareDestroyAggregateDevice(aggregateDeviceID)
            self.aggregateDeviceID = kAudioObjectUnknown
        }
        if tapID != kAudioObjectUnknown {
            if #available(macOS 14.2, *) {
                AudioHardwareDestroyProcessTap(tapID)
            }
            self.tapID = kAudioObjectUnknown
        }
    }

    private func stopLocked() {
        cleanupLocked()
        // Drain ioQueue before resetting ioAnalyzer so no callback is in flight
        ioQueue.sync {
            self.ioAnalyzer.reset()
            self.pendingLocalBlock = .empty
        }
        sharedState.withLock { st in
            st.accumulated = .empty
            st.lastMeasurement = .silent
            st.lastTimestamp = 0
        }
        setStatusLocked(.stopped)
    }

    /// Runs exclusively on `ioQueue` (serial). Zero heap allocations; non-blocking `withLockIfAvailable` publish.
    private func handleAudioBuffers(_ inputListPtr: UnsafePointer<AudioBufferList>) {
        guard ioIsSupportedFloat32 else { return }
        let abl = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: inputListPtr))
        guard !abl.isEmpty else { return }

        let buf0 = abl[0]
        guard let mData0 = buf0.mData, buf0.mDataByteSize >= MemoryLayout<Float>.size else { return }

        let block: StereoLevelAnalyzer.EnergyBlock
        let isPlanarLayout = ioIsNonInterleaved || (buf0.mNumberChannels == 1 && abl.count >= 2)

        if isPlanarLayout {
            let framesL = Int(buf0.mDataByteSize) / MemoryLayout<Float>.size
            let ptrL = UnsafePointer(mData0.assumingMemoryBound(to: Float.self))
            if abl.count >= 2, let mData1 = abl[1].mData, abl[1].mDataByteSize >= MemoryLayout<Float>.size {
                let framesR = Int(abl[1].mDataByteSize) / MemoryLayout<Float>.size
                let safeFrames = min(framesL, framesR)
                let ptrR = UnsafePointer(mData1.assumingMemoryBound(to: Float.self))
                block = ioAnalyzer.accumulatePlanar(left: ptrL, right: ptrR, frameCount: safeFrames)
            } else {
                block = ioAnalyzer.accumulatePlanar(left: ptrL, right: nil, frameCount: framesL)
            }
        } else {
            let ch = max(Int(buf0.mNumberChannels), 1)
            let frames = Int(buf0.mDataByteSize) / (MemoryLayout<Float>.size * ch)
            let ptr = UnsafePointer(mData0.assumingMemoryBound(to: Float.self))
            block = ioAnalyzer.accumulateInterleaved(pointer: ptr, frameCount: frames, channelCount: ch)
        }

        guard block.frameCount > 0 else { return }
        pendingLocalBlock.merge(block)

        // Never stall audio callback: publish only if lock is immediately available, else carry over into next buffer
        let nowMono = ProcessInfo.processInfo.systemUptime
        let localToPublish = pendingLocalBlock
        let published: Bool = sharedState.withLockIfAvailable { st in
            st.accumulated.merge(localToPublish)
            st.lastTimestamp = nowMono
            st.sampleRate = ioSampleRate
            return true
        } ?? false

        if published {
            pendingLocalBlock = .empty
        }
    }
}
