import XCTest
@testable import SPLBarCore

final class SPLBarCoreTests: XCTestCase {

    // MARK: - Sensitivity & Electrical Conversion Tests

    func testMilliwattToVrmsConversion() {
        // 110 dB/mW @ 16 Ohm -> 110 + 10*log10(1000/16) = 127.9588 dB/Vrms
        let spec = SensitivitySpec.dbPerMilliwatt(db: 110.0, impedanceOhms: 16.0)
        XCTAssertEqual(spec.sensitivityDBPerVrms ?? 0, 127.9588, accuracy: 0.01)

        // 100 dB/mW @ 1000 Ohm -> 100.0 dB/Vrms
        let highZ = SensitivitySpec.dbPerMilliwatt(db: 100.0, impedanceOhms: 1000.0)
        XCTAssertEqual(highZ.sensitivityDBPerVrms ?? 0, 100.0, accuracy: 0.001)
    }

    func testAppleSiliconDACAutoDetection() {
        XCTAssertTrue(AcousticCalculator.supportsHighImpedanceJack(macModelIdentifier: "Mac14,2"))
        XCTAssertTrue(AcousticCalculator.supportsHighImpedanceJack(macModelIdentifier: "Mac15,12"))
        XCTAssertTrue(AcousticCalculator.supportsHighImpedanceJack(macModelIdentifier: "MacBookPro18,1"))
        XCTAssertFalse(AcousticCalculator.supportsHighImpedanceJack(macModelIdentifier: "MacBookAir10,1"))

        let iem = TransducerCatalog.profile(withID: "moondrop_chu2")! // 18 Ohm
        let hd600 = TransducerCatalog.profile(withID: "sennheiser_hd600")! // 300 Ohm

        let lowZDAC = AcousticCalculator.resolveDAC(
            profile: .autoDetect,
            macModelIdentifier: "Mac14,2",
            outputDeviceName: "External Headphones",
            transducer: iem
        )
        XCTAssertEqual(lowZDAC.maxVrms, 1.25, accuracy: 0.001)

        let highZDAC = AcousticCalculator.resolveDAC(
            profile: .autoDetect,
            macModelIdentifier: "Mac14,2",
            outputDeviceName: "External Headphones",
            transducer: hd600
        )
        XCTAssertEqual(highZDAC.maxVrms, 3.00, accuracy: 0.001)

        let dongleEU = AcousticCalculator.resolveDAC(
            profile: .autoDetect,
            macModelIdentifier: "Mac14,2",
            outputDeviceName: "USB-C to 3.5mm Headphone Jack Adapter",
            transducer: iem,
            preferEURegionForUSBC: true
        )
        XCTAssertEqual(dongleEU.maxVrms, 0.50, accuracy: 0.001)
    }

    func testFullScaleSPLWithOutputImpedanceDivider() {
        // Moondrop Chu II: 119 dB/Vrms @ 18 Ohm on MacBook Air M2 (1.25 Vrms, 0.4 Ohm Zout)
        // Effective Vrms = 1.25 * (18 / 18.4) = 1.22283 Vrms -> +1.747 dBV -> 120.75 dB SPL FS
        let chu2 = TransducerCatalog.profile(withID: "moondrop_chu2")!
        let dac = ResolvedDACSpec(label: "M2 Low-Z", maxVrms: 1.25, outputImpedanceOhms: 0.4)
        let fs = AcousticCalculator.fullScaleSPL(transducer: chu2, dac: dac)
        XCTAssertEqual(fs, 120.75, accuracy: 0.05)

        // At -47.62 dB hardware attenuation (25% on M2) and -14 dBFS music -> ~59.1 dB SPL
        let live = AcousticCalculator.liveSPL(fullScaleSPL: fs, hardwareAttenuationDB: -47.62, signalDBFS: -14.0)
        XCTAssertEqual(live, 59.13, accuracy: 0.05)
    }

    func testPresetAndCeilingRoundTrip() {
        let iem = TransducerCatalog.profile(withID: "generic_iem_high_sens")! // 112 dB/mW @ 16 Ohm (~129.96 dB/V)
        let dac = ResolvedDACSpec(label: "M2 Low-Z", maxVrms: 1.25, outputImpedanceOhms: 0.4)
        let fs = AcousticCalculator.fullScaleSPL(transducer: iem, dac: dac)

        let targetDB = AcousticCalculator.targetHardwareAttenuationDB(
            targetListeningSPL: 65.0,
            fullScaleSPL: fs,
            minHardwareDB: -63.5,
            maxHardwareDB: 0.0
        )
        let resulting = AcousticCalculator.estimatedContinuousSPL(fullScaleSPL: fs, hardwareAttenuationDB: targetDB)
        XCTAssertEqual(resulting, 65.0, accuracy: 0.01)

        // Ceiling at 80 dB must enforce a strictly negative hardware attenuation on high-sens IEMs
        let cap80DB = CeilingGuardMode.cap80.maxAllowedHardwareDB(fullScaleSPL: fs)
        XCTAssertNotNil(cap80DB)
        XCTAssertLessThan(cap80DB!, -30.0)
    }

    // MARK: - IEC 61672-1 A-Weighting Filter Accuracy Tests

    func testIEC61672AWeightingFrequencyResponseAllSampleRates() {
        // IEC 61672-1 Table 3 nominal values (dB) — verified across 44.1 / 48 / 96 kHz within <= 0.25 dB!
        let referencePoints: [(hz: Double, expectedDB: Double, tolerance: Double)] = [
            (31.5,   -39.4, 0.25),
            (63.0,   -26.2, 0.25),
            (125.0,  -16.1, 0.25),
            (250.0,   -8.6, 0.25),
            (500.0,   -3.2, 0.25),
            (1000.0,   0.0, 0.02),
            (2000.0,  +1.2, 0.20),
            (4000.0,  +1.0, 0.20),
            (8000.0,  -1.1, 0.25),
            (12500.0, -4.3, 0.25),
            (16000.0, -6.6, 0.25),
        ]

        for fs in [44_100.0, 48_000.0, 96_000.0] {
            let filter = AWeightingFilter(sampleRate: fs)
            for pt in referencePoints {
                let actual = filter.gainDB(at: pt.hz)
                XCTAssertEqual(
                    actual,
                    pt.expectedDB,
                    accuracy: pt.tolerance,
                    "A-weighting mismatch at \(pt.hz) Hz (fs=\(Int(fs))): got \(actual) dB, expected \(pt.expectedDB) dB"
                )
            }
        }
    }

    func testAWeightingTimeDomainSineSweep() {
        let fs = 48_000.0
        // Test 1 kHz sine (0 dB A-weight) vs 100 Hz sine (-19.1 dB A-weight)
        func measureSine(freq: Double) -> StereoLevelAnalyzer.Measurement {
            var analyzer = StereoLevelAnalyzer(sampleRate: fs)
            let frames = 24_000 // 0.5 seconds for full filter settling
            var buf = [Float](repeating: 0, count: frames * 2)
            for i in 0..<frames {
                let v = Float(sin(2.0 * Double.pi * freq * Double(i) / fs))
                buf[i * 2] = v
                buf[i * 2 + 1] = v
            }
            // Warm up on first half, measure steady-state second half
            return buf.withUnsafeBufferPointer { ptr in
                _ = analyzer.analyzeInterleaved(pointer: ptr.baseAddress!, frameCount: frames / 2, channelCount: 2)
                return analyzer.analyzeInterleaved(pointer: ptr.baseAddress! + frames, frameCount: frames / 2, channelCount: 2)
            }
        }

        let m1k = measureSine(freq: 1000.0)
        // Full-scale sine RMS = -3.0103 dBFS
        XCTAssertEqual(m1k.rmsDBFS_Z, -3.01, accuracy: 0.05)
        XCTAssertEqual(m1k.rmsDBFS_A, -3.01, accuracy: 0.08)
        XCTAssertEqual(m1k.peakDBFS, 0.0, accuracy: 0.05)

        let m100 = measureSine(freq: 100.0)
        // 100 Hz IEC A-weighting is -19.1 dB -> -3.01 - 19.1 = -22.11 dBFS
        XCTAssertEqual(m100.rmsDBFS_Z, -3.01, accuracy: 0.05)
        XCTAssertEqual(m100.rmsDBFS_A, -22.11, accuracy: 0.35)
    }

    // MARK: - NIOSH / WHO Dose Tracker Tests

    func testNIOSHExchangeRateMath() {
        // 85 dBA for 8 hours = 100%
        XCTAssertEqual(NIOSHDoseTracker.doseDeltaPercent(splDBA: 85.0, durationSeconds: 8 * 3600), 100.0, accuracy: 0.01)
        // 88 dBA for 4 hours = 100%
        XCTAssertEqual(NIOSHDoseTracker.doseDeltaPercent(splDBA: 88.0, durationSeconds: 4 * 3600), 100.0, accuracy: 0.01)
        // 94 dBA for 1 hour = 100%
        XCTAssertEqual(NIOSHDoseTracker.doseDeltaPercent(splDBA: 94.0, durationSeconds: 3600), 100.0, accuracy: 0.01)
        // 65 dBA (below WHO 70 dBA threshold) = 0%
        XCTAssertEqual(NIOSHDoseTracker.doseDeltaPercent(splDBA: 65.0, durationSeconds: 8 * 3600), 0.0, accuracy: 0.0001)
    }

    func testDoseTrackerLeqAndRemainingTime() {
        var tracker = NIOSHDoseTracker()
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)

        // Record 4 hours at 85 dBA -> 50% dose
        tracker.record(splDBA: 85.0, durationSeconds: 4 * 3600, now: t0)
        let today = tracker.todayRecord(now: t0)
        XCTAssertEqual(today.dosePercent, 50.0, accuracy: 0.05)
        XCTAssertEqual(today.dailyLeq ?? 0, 85.0, accuracy: 0.05)

        // At 85 dBA, remaining time should be 4 hours (14400 s)
        let rem = tracker.remainingSafeSeconds(at: 85.0, now: t0)
        XCTAssertEqual(rem, 4 * 3600, accuracy: 5.0)

        // Rolling 5-min Leq at t0 should be 85 dBA
        XCTAssertEqual(tracker.rolling5MinLeq(now: t0) ?? 0, 85.0, accuracy: 0.05)
    }

    func testCatalogIntegrity() {
        // Every built-in profile must have a unique ID and valid positive sensitivity/impedance
        let ids = Set(TransducerCatalog.builtIn.map(\.id))
        XCTAssertEqual(ids.count, TransducerCatalog.builtIn.count)
        XCTAssertNotNil(TransducerCatalog.profile(withID: TransducerCatalog.defaultProfileID))

        let m2DAC = ResolvedDACSpec(label: "M2", maxVrms: 1.25, outputImpedanceOhms: 0.4)
        for p in TransducerCatalog.builtIn {
            let fs = AcousticCalculator.fullScaleSPL(transducer: p, dac: m2DAC)
            XCTAssertGreaterThan(fs, 85.0, "Suspiciously low FS SPL for \(p.displayName)")
            XCTAssertLessThan(fs, 145.0, "Suspiciously high FS SPL for \(p.displayName)")
        }
    }

    func testNaNAndInfinityFilterRecovery() {
        var analyzer = StereoLevelAnalyzer(sampleRate: 48_000.0)
        // Poison with NaN / +Inf / -Inf samples first
        let poisoned: [Float] = [Float.nan, Float.infinity, -Float.infinity, 0.5, 0.5, -0.5]
        _ = poisoned.withUnsafeBufferPointer { ptr in
            analyzer.accumulateInterleaved(pointer: ptr.baseAddress!, frameCount: 3, channelCount: 2)
        }
        // Subsequent clean 1 kHz sine must recover cleanly with zero NaN contamination
        let frames = 12_000
        var clean = [Float](repeating: 0, count: frames * 2)
        for i in 0..<frames {
            let v = Float(sin(2.0 * Double.pi * 1000.0 * Double(i) / 48_000.0))
            clean[i * 2] = v
            clean[i * 2 + 1] = v
        }
        let m = clean.withUnsafeBufferPointer { ptr in
            analyzer.analyzeInterleaved(pointer: ptr.baseAddress!, frameCount: frames, channelCount: 2)
        }
        XCTAssertTrue(m.rmsDBFS_A.isFinite)
        XCTAssertTrue(m.rmsDBFS_Z.isFinite)
        XCTAssertEqual(m.rmsDBFS_A, -3.01, accuracy: 0.15)
    }

    func testContinuousEnergyBlockAccumulation() {
        var analyzer = StereoLevelAnalyzer(sampleRate: 48_000.0)
        // Simulate 10 consecutive short IOProc buffers where buffer #3 has a loud transient peak
        var combined = StereoLevelAnalyzer.EnergyBlock.empty
        for chunk in 0..<10 {
            let amp: Float = (chunk == 3) ? 0.9 : 0.1
            var buf = [Float](repeating: 0, count: 512 * 2)
            for i in 0..<512 {
                let s = amp * Float(sin(2.0 * Double.pi * 1000.0 * Double(chunk * 512 + i) / 48_000.0))
                buf[i * 2] = s
                buf[i * 2 + 1] = s
            }
            let block = buf.withUnsafeBufferPointer { ptr in
                analyzer.accumulateInterleaved(pointer: ptr.baseAddress!, frameCount: 512, channelCount: 2)
            }
            combined.merge(block)
        }
        let m = combined.toMeasurement()
        XCTAssertEqual(combined.frameCount, 5120)
        // Peak from chunk #3 (~-0.92 dBFS) must NEVER be lost between polls!
        XCTAssertEqual(m.peakDBFS, 20.0 * log10(0.9), accuracy: 0.15)
    }

    func testExtremeSPLNIOSHSafety() {
        XCTAssertEqual(NIOSHDoseTracker.doseDeltaPercent(splDBA: .nan, durationSeconds: 60), 0.0)
        XCTAssertEqual(NIOSHDoseTracker.doseDeltaPercent(splDBA: .infinity, durationSeconds: 60), 0.0)
        // Extreme finite SPL (150 dBA) must still accumulate high positive finite dose (never underflow to 0)
        let extremeDose = NIOSHDoseTracker.doseDeltaPercent(splDBA: 150.0, durationSeconds: 1.0)
        XCTAssertTrue(extremeDose.isFinite)
        XCTAssertGreaterThan(extremeDose, 1000.0)
    }

    // MARK: - v0.2.0 Smart Live Limiter & Apple Silicon Volume Curve Tests

    func testAppleSiliconQuadraticVolumeCurveExactFit() {
        // Real measured AppleCS42L84Audio (Mac14,2 External Headphones & Speakers) HUD scalar <-> hardware dB points
        let measured: [(scalar: Double, db: Double)] = [
            (0.5000, -18.59872),
            (0.5625, -15.87500),
            (0.7500, -8.507388),
            (0.8125, -6.26000),
        ]
        // Inferring k from a single mid-range point must recover k = 2.0000
        let k = VolumeCurveMath.inferExponent(scalar: 0.5000, db: -18.59872, minDB: -63.5, maxDB: 0.0)
        XCTAssertNotNil(k)
        XCTAssertEqual(k!, 2.0, accuracy: 0.005)

        for pt in measured {
            let predScalar = VolumeCurveMath.scalar(forDB: pt.db, minDB: -63.5, maxDB: 0.0, exponent: k!)
            XCTAssertEqual(predScalar, pt.scalar, accuracy: 0.005, "HUD scalar mismatch at \(pt.db) dB")
            let predDB = VolumeCurveMath.db(forScalar: pt.scalar, minDB: -63.5, maxDB: 0.0, exponent: k!)
            XCTAssertEqual(predDB, pt.db, accuracy: 0.10, "dB mismatch at scalar \(pt.scalar)")
        }

        // Endpoint values must safely return nil exponent without NaN/Inf
        XCTAssertNil(VolumeCurveMath.inferExponent(scalar: 0.0, db: -63.5, minDB: -63.5, maxDB: 0.0))
        XCTAssertNil(VolumeCurveMath.inferExponent(scalar: 1.0, db: 0.0, minDB: -63.5, maxDB: 0.0))
    }

    func testSmartLiveLimiterIgnoresQuietAudio() {
        // Playing quiet -38 dBFS Chrome music at 50% Mac volume (-18.6 dB) -> real ear SPL is ~62 dBA.
        // Smart Live Limiter MUST return nil (never fight the user's volume keys!).
        let result80 = CeilingGuardMode.cap80.liveLimitedHardwareDB(
            liveSPLDBA: 62.0,
            currentHardwareDB: -18.6,
            sustainedOverSeconds: 10.0
        )
        XCTAssertNil(result80)

        let result75 = CeilingGuardMode.cap75.liveLimitedHardwareDB(
            liveSPLDBA: 75.5,
            currentHardwareDB: -15.0,
            sustainedOverSeconds: 5.0
        )
        XCTAssertNil(result75, "Within 1 dB hysteresis band should not jitter volume")
    }

    func testSmartLiveLimiterInstantFlashbangClamp() {
        // Sudden 95 dBA flashbang spike on an 80 dB cap must trigger IMMEDIATELY (sustained = 0.0s)
        let target = CeilingGuardMode.cap80.liveLimitedHardwareDB(
            liveSPLDBA: 95.0,
            currentHardwareDB: -18.6,
            sustainedOverSeconds: 0.0
        )
        XCTAssertNotNil(target)
        // Excess = 15 dB + 1.5 dB flashbang margin = 16.5 dB reduction -> -35.1 dB
        XCTAssertEqual(target!, -35.1, accuracy: 0.05)
    }

    func testSmartLiveLimiterSustainedOverCap() {
        // Moderate 83 dBA on 80 dB cap: brief 0.25s transient should NOT trigger; 0.80s sustained SHOULD step down
        let brief = CeilingGuardMode.cap80.liveLimitedHardwareDB(
            liveSPLDBA: 83.0,
            currentHardwareDB: -15.0,
            sustainedOverSeconds: 0.25
        )
        XCTAssertNil(brief)

        let sustained = CeilingGuardMode.cap80.liveLimitedHardwareDB(
            liveSPLDBA: 83.0,
            currentHardwareDB: -15.0,
            sustainedOverSeconds: 0.80
        )
        XCTAssertNotNil(sustained)
        XCTAssertEqual(sustained!, -19.0, accuracy: 0.05)
    }

    func testDefaultProfileIsBalancedNotExtreme() {
        XCTAssertEqual(TransducerCatalog.defaultProfileID, "generic_iem_standard")
        let def = TransducerCatalog.profile(withID: TransducerCatalog.defaultProfileID)!
        let vrms = def.sensitivity.sensitivityDBPerVrms ?? 0
        XCTAssertGreaterThan(vrms, 118.0)
        XCTAssertLessThan(vrms, 124.0)
    }

    // MARK: - v0.3.1 Acoustic Spec & DAC Transport Regression Tests

    func testThieAudioMonarchMkIIISensitivityIsDBPerMilliwatt() {
        let mk3 = TransducerCatalog.profile(withID: "thieaudio_monarch_mk3")!
        let vrms = mk3.sensitivity.sensitivityDBPerVrms!
        // 99 dB/mW @ 20 ohm = 99 + 10*log10(1000/20) = 115.99 dB/Vrms (must not be 99 dB/Vrms!)
        XCTAssertEqual(vrms, 115.99, accuracy: 0.05)
    }

    func testAirPodsFullScaleMatchesIOSHeadphoneLevels() {
        let pro = TransducerCatalog.profile(withID: "apple_airpods_pro")!
        let dac = AcousticCalculator.resolveDAC(
            profile: .autoDetect,
            macModelIdentifier: "Mac14,2",
            outputDeviceName: "AirPods Pro",
            transducer: pro,
            isBuiltInOutput: false
        )
        let fs = AcousticCalculator.fullScaleSPL(transducer: pro, dac: dac)
        let typicalAtMax = AcousticCalculator.liveSPL(fullScaleSPL: fs, hardwareAttenuationDB: 0.0, signalDBFS: -14.0)
        // Must align with iOS Headphone Audio Levels (~100.5 dBA on -14 dBFS music at 100% volume)
        XCTAssertEqual(typicalAtMax, 100.5, accuracy: 0.6)
    }

    func testThirdPartyUSBDACNotMisidentifiedAsAppleSiliconJack() {
        let chu = TransducerCatalog.profile(withID: "moondrop_chu2")!
        let usbDac = AcousticCalculator.resolveDAC(
            profile: .autoDetect,
            macModelIdentifier: "Mac14,2",
            outputDeviceName: "Qudelix-5K USB DAC 96KHz",
            transducer: chu,
            isBuiltInOutput: false
        )
        XCTAssertFalse(usbDac.label.contains("Mac14,2"), "3rd-party USB DAC must not claim built-in Mac14,2 jack")
        XCTAssertEqual(usbDac.maxVrms, 1.00, accuracy: 0.01)
    }

    func testAppleUSBCDongleRegionDefault() {
        let chu = TransducerCatalog.profile(withID: "moondrop_chu2")!
        let eu = AcousticCalculator.resolveDAC(
            profile: .autoDetect,
            macModelIdentifier: "Mac14,2",
            outputDeviceName: "USB-C to 3.5mm Headphone Jack Adapter",
            transducer: chu,
            preferEURegionForUSBC: true,
            isBuiltInOutput: false
        )
        let us = AcousticCalculator.resolveDAC(
            profile: .autoDetect,
            macModelIdentifier: "Mac14,2",
            outputDeviceName: "USB-C to 3.5mm Headphone Jack Adapter",
            transducer: chu,
            preferEURegionForUSBC: false,
            isBuiltInOutput: false
        )
        XCTAssertEqual(eu.maxVrms, 0.50, accuracy: 0.01)
        XCTAssertEqual(us.maxVrms, 1.00, accuracy: 0.01)
    }
}
