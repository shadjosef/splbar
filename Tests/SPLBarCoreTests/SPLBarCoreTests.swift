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
}
