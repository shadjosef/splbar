import AppKit
import Foundation
import SPLBarCore

/// Non-interactive diagnostic probe (`SPLBar --probe`): inspects live CoreAudio hardware, volume curve,
/// active audio apps, and Process Tap capture for 1.5s without ever modifying system volume.
func runDiagnosticProbe() {
    let hw = CoreAudioHardwareMonitor()
    let snap = hw.currentSnapshot()
    let hasExtAudio = hw.hasActiveExternalAudioProcess()
    let tap = ProcessAudioTap()
    tap.start()
    Thread.sleep(forTimeInterval: 1.5)
    let reading = tap.consumeReading()
    let status = tap.status
    tap.stopSync()

    let exp = VolumeCurveMath.inferExponent(
        scalar: snap.volumeScalar,
        db: snap.hardwareAttenuationDB,
        minDB: snap.minHardwareDB,
        maxDB: snap.maxHardwareDB
    )
    print("SPLBar Diagnostic Probe")
    print("  Device: \(snap.name) (id=\(snap.deviceID), uid=\(snap.uid), isHeadphone=\(snap.isHeadphoneOrDAC))")
    print("  Hardware Volume: \(String(format: "%.2f", snap.hardwareAttenuationDB)) dB (range [\(snap.minHardwareDB), \(snap.maxHardwareDB)]), HUD scalar=\(Int(round(snap.volumeScalar * 100)))%, inferred k=\(exp.map { String(format: "%.4f", $0) } ?? "n/a")")
    print("  External Audio Playing: \(hasExtAudio)")
    print("  Tap Status: \(status)")
    print("  Tap Sample Rate: \(reading.sampleRate) Hz, frames=\(reading.frameCount), receivedAnyAudio=\(reading.receivedAnyAudio)")
    print("  Tap Levels: rmsA=\(String(format: "%.2f", reading.measurement.rmsDBFS_A)) dBFS, rmsZ=\(String(format: "%.2f", reading.measurement.rmsDBFS_Z)) dBFS, peak=\(String(format: "%.2f", reading.measurement.peakDBFS)) dBFS, isSilent=\(reading.measurement.isSilent)")

    let defT = TransducerCatalog.profile(withID: TransducerCatalog.defaultProfileID)!
    let dac = AcousticCalculator.resolveDAC(profile: .autoDetect, macModelIdentifier: snap.macModelIdentifier, outputDeviceName: snap.name, transducer: defT, preferEURegionForUSBC: true)
    let fs = AcousticCalculator.fullScaleSPL(transducer: defT, dac: dac)
    let liveA = AcousticCalculator.liveSPL(fullScaleSPL: fs, hardwareAttenuationDB: snap.hardwareAttenuationDB, signalDBFS: reading.measurement.rmsDBFS_A)
    print("  Calibrated Preview (\(defT.displayName) @ \(dac.label), FS=\(String(format: "%.1f", fs)) dB): live=\(String(format: "%.1f", liveA)) dBA")
}

if CommandLine.arguments.contains("--probe") {
    runDiagnosticProbe()
    exit(0)
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusController: StatusBarController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Prevent duplicate menu-bar instances if relaunched
        if let bundleID = Bundle.main.bundleIdentifier {
            let others = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
                .filter { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }
            if !others.isEmpty {
                NSApp.terminate(nil)
                return
            }
        }
        installStandardEditMenu()
        statusController = StatusBarController()
    }

    func applicationWillTerminate(_ notification: Notification) {
        statusController?.shutdown()
    }

    /// Enables Cmd+C / Cmd+V / Cmd+X / Cmd+A inside Custom Calibration NSAlert text fields for .accessory apps.
    private func installStandardEditMenu() {
        let mainMenu = NSMenu()
        let editRoot = NSMenuItem()
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editRoot.submenu = editMenu
        mainMenu.addItem(editRoot)
        NSApp.mainMenu = mainMenu
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let delegate = AppDelegate()
app.delegate = delegate
app.run()
