import AppKit
import Foundation
import ServiceManagement
import SPLBarCore

/// Main menu-bar controller wiring CoreAudio hardware, Process Audio Tap, NIOSH Dose, Anti-Flashbang Guard, and AppKit UI.
@MainActor
public final class StatusBarController: NSObject, NSMenuDelegate {
    private let settings = SettingsStore()
    private let hardware = CoreAudioHardwareMonitor()
    private let tap = ProcessAudioTap()
    private var doseTracker: NIOSHDoseTracker

    private let statusItem: NSStatusItem
    private let menu = NSMenu()
    private let meterView = SPLMeterView()

    private var currentHardware: AudioOutputSnapshot = .empty
    private var smoothedSPL: Double = 0.0
    private var lastLiveSPL_A: Double = 0.0
    private var peakHoldSPL: Double = 0.0
    private var peakHoldTimestamp: Date = .distantPast
    private var lastTickDate: Date = Date()
    private var lastDoseSaveDate: Date = Date()

    // Anti-flashbang clamp state (anti-bypass re-check + quantization loop-breaker)
    private var lastClampDate: Date = .distantPast
    private var lastClampedObservedDB: Double = .nan
    private var consecutiveStuckClamps: Int = 0
    private var pendingClampCheck: DispatchWorkItem?
    private var flashCappedUntil: Date = .distantPast

    private var isMenuOpen = false
    private var isShutDown = false
    private var timer: Timer?
    private var workspaceObservers: [NSObjectProtocol] = []

    // Cached menu-bar state to avoid redundant AppKit NSStatusItem replicant redraws (~0.1% idle CPU)
    private var lastButtonSymbol: String = ""
    private var lastButtonTitle: String = ""
    private var lastButtonColorKey: Int = -1
    private var symbolCache: [String: NSImage] = [:]
    private let statusFont = NSFont.monospacedDigitSystemFont(ofSize: 12.5, weight: .medium)

    // In-place updatable preset menu items (never tear down an open NSMenu!)
    private var presetItems: [(ListeningPreset, NSMenuItem)] = []

    private static let euRegionCodes: Set<String> = [
        "AT", "BE", "BG", "CH", "CY", "CZ", "DE", "DK", "EE", "ES", "FI", "FR", "GB",
        "GR", "HR", "HU", "IE", "IS", "IT", "LI", "LT", "LU", "LV", "MT", "NL", "NO",
        "PL", "PT", "RO", "SE", "SI", "SK",
    ]

    public override init() {
        self.doseTracker = NIOSHDoseTracker(history: settings.loadDoseHistory())
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        super.init()

        menu.delegate = self
        statusItem.menu = menu
        configureInitialButton()
        rebuildMenu()

        tap.setStatusHandler { [weak self] _ in
            DispatchQueue.main.async {
                guard let self, !self.isShutDown else { return }
                if !self.isMenuOpen { self.rebuildMenu() }
                self.refreshDisplays(dt: 0)
            }
        }

        // Strict FIFO main-queue dispatch for CoreAudio events
        hardware.start { [weak self] snapshot in
            DispatchQueue.main.async {
                guard let self, !self.isShutDown else { return }
                self.handleHardwareUpdate(snapshot)
            }
        }

        registerWorkspaceSleepWake()
        startMeterLoop()
    }

    public func shutdown() {
        guard !isShutDown else { return }
        isShutDown = true
        pendingClampCheck?.cancel()
        pendingClampCheck = nil
        timer?.invalidate()
        timer = nil
        let nc = NSWorkspace.shared.notificationCenter
        for obs in workspaceObservers { nc.removeObserver(obs) }
        workspaceObservers.removeAll()
        tap.stopSync()
        hardware.stop()
        settings.saveDoseHistorySync(doseTracker.history)
    }

    private func configureInitialButton() {
        guard let button = statusItem.button else { return }
        button.imagePosition = .imageLeading
        button.font = statusFont
        button.title = " — dB"
        if let img = NSImage(systemSymbolName: "headphones", accessibilityDescription: "SPLBar") {
            img.isTemplate = true
            symbolCache["headphones"] = img
            lastButtonSymbol = "headphones"
            button.image = img
        }
    }

    // MARK: - CoreAudio & Tap Lifecycle

    private var shouldMonitorCurrentOutput: Bool {
        if !settings.headphonesOnly { return true }
        return currentHardware.isHeadphoneOrDAC
    }

    private var preferEURegionForUSBC: Bool {
        if let region = Locale.current.region?.identifier.uppercased() {
            return Self.euRegionCodes.contains(region)
        }
        return false
    }

    /// Automatically uses a calibrated AirPods/Bluetooth profile if the active output is Apple wireless and user hasn't picked a wireless profile.
    private func effectiveTransducer(for snap: AudioOutputSnapshot) -> TransducerProfile {
        let selected = settings.activeTransducer
        if snap.isBluetooth && !selected.isWireless {
            let lower = snap.name.lowercased()
            if lower.contains("airpods max") {
                return TransducerCatalog.profile(withID: "apple_airpods_max") ?? selected
            }
            if lower.contains("airpods pro") {
                return TransducerCatalog.profile(withID: "apple_airpods_pro") ?? selected
            }
            if lower.contains("airpods") {
                return TransducerCatalog.profile(withID: "apple_airpods_4") ?? selected
            }
        }
        return selected
    }

    private func resolvedDAC(for snap: AudioOutputSnapshot) -> ResolvedDACSpec {
        AcousticCalculator.resolveDAC(
            profile: settings.dacProfile,
            macModelIdentifier: snap.macModelIdentifier,
            outputDeviceName: snap.name,
            transducer: effectiveTransducer(for: snap),
            preferEURegionForUSBC: preferEURegionForUSBC
        )
    }

    private func currentFullScaleSPL(for snap: AudioOutputSnapshot? = nil) -> Double {
        let s = snap ?? currentHardware
        return AcousticCalculator.fullScaleSPL(
            transducer: effectiveTransducer(for: s),
            dac: resolvedDAC(for: s)
        )
    }

    private func handleHardwareUpdate(_ snap: AudioOutputSnapshot) {
        let deviceChanged = snap.deviceID != currentHardware.deviceID
        currentHardware = snap

        if deviceChanged {
            consecutiveStuckClamps = 0
            lastClampedObservedDB = .nan
        }

        if shouldMonitorCurrentOutput {
            // Enforce Anti-Flashbang Hardware Ceiling FIRST (<1 ms, never waits on audio tap / TCC)
            enforceAntiFlashbangCeilingIfNeeded(snap: snap)
            if deviceChanged {
                tap.restart()
            } else if tap.status == .stopped {
                tap.start()
            }
        } else {
            if tap.status == .running || tap.status == .starting {
                tap.stop()
            }
            smoothedSPL = 0
            lastLiveSPL_A = 0
            peakHoldSPL = 0
        }

        if deviceChanged {
            startMeterLoop()
        }

        // Never call rebuildMenu() while the user has the menu open (preserves submenu tracking!)
        if isMenuOpen {
            updatePresetMenuTitlesInPlace()
        } else if deviceChanged {
            rebuildMenu()
        }
        refreshDisplays(dt: 0)
    }

    private func enforceAntiFlashbangCeilingIfNeeded(snap: AudioOutputSnapshot) {
        guard shouldMonitorCurrentOutput, !snap.isMuted, snap.hasVolumeControl else { return }
        guard let maxAllowedDB = settings.ceilingGuard.maxAllowedHardwareDB(
            fullScaleSPL: currentFullScaleSPL(for: snap),
            minHardwareDB: snap.minHardwareDB,
            maxHardwareDB: snap.maxHardwareDB
        ) else { return }

        guard snap.hardwareAttenuationDB > maxAllowedDB + 0.4 else {
            consecutiveStuckClamps = 0
            lastClampedObservedDB = .nan
            return
        }

        let now = Date()
        if now.timeIntervalSince(lastClampDate) < 0.12 {
            // Schedule a post-debounce verification so rapid Volume-Up repeats cannot bypass the ceiling
            schedulePostDebounceClampCheck()
            return
        }

        // Loop-breaker for quantized/stepped devices (e.g. Bluetooth AVRCP 4 dB steps)
        if lastClampedObservedDB.isFinite && abs(snap.hardwareAttenuationDB - lastClampedObservedDB) < 0.25 {
            consecutiveStuckClamps += 1
            if consecutiveStuckClamps >= 2 {
                // Step down extra margin once, then stop looping if hardware refuses
                if consecutiveStuckClamps == 2 {
                    _ = hardware.setHardwareAttenuationDB(maxAllowedDB - 4.0)
                }
                return
            }
        } else {
            consecutiveStuckClamps = 0
        }

        lastClampDate = now
        lastClampedObservedDB = snap.hardwareAttenuationDB
        if hardware.setHardwareAttenuationDB(maxAllowedDB) {
            flashCappedUntil = now.addingTimeInterval(2.2)
            schedulePostDebounceClampCheck()
        }
    }

    private func schedulePostDebounceClampCheck() {
        pendingClampCheck?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self, !self.isShutDown else { return }
            let latest = self.hardware.currentSnapshot()
            self.currentHardware = latest
            self.enforceAntiFlashbangCeilingIfNeeded(snap: latest)
        }
        pendingClampCheck = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18, execute: item)
    }

    private func startMeterLoop() {
        timer?.invalidate()
        let interval: TimeInterval
        if isMenuOpen {
            interval = 0.10
        } else if !shouldMonitorCurrentOutput {
            interval = 1.0
        } else {
            interval = 0.25
        }
        timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            DispatchQueue.main.async {
                guard let self, !self.isShutDown else { return }
                self.onTimerTick()
            }
        }
        timer?.tolerance = interval * 0.2
        if let timer {
            RunLoop.main.add(timer, forMode: .common)
        }
    }

    private func onTimerTick() {
        let now = Date()
        let dt = min(max(now.timeIntervalSince(lastTickDate), 0.0), 1.0)
        lastTickDate = now
        refreshDisplays(dt: dt)
    }

    private func refreshDisplays(dt: Double) {
        let now = Date()
        let nowMono = ProcessInfo.processInfo.systemUptime
        let active = shouldMonitorCurrentOutput
        let snap = currentHardware
        let transducer = effectiveTransducer(for: snap)
        let dac = resolvedDAC(for: snap)
        let fsSPL = AcousticCalculator.fullScaleSPL(transducer: transducer, dac: dac)

        let reading = tap.consumeReading()
        let tapStatus = tap.status
        let tapRunning = (tapStatus == .running)

        // Fresh signal if we accumulated non-silent audio within the last 1.5s monotonic
        let hasRecentFreshSignal = tapRunning
            && !reading.measurement.isSilent
            && reading.monotonicTimestamp > 0
            && (nowMono - reading.monotonicTimestamp) < 1.5
            && !snap.isMuted

        let estContinuousSPL = AcousticCalculator.estimatedContinuousSPL(
            fullScaleSPL: fsSPL,
            hardwareAttenuationDB: snap.hardwareAttenuationDB
        )

        var displaySPL: Double = 0
        var isLive = false
        var isIdle = false
        var headline = "—"
        var unitText = settings.weighting.rawValue
        var badge = "Idle"
        var zone: SafetyZone = .safe

        if !active {
            isIdle = true
            unitText = ""
            badge = "Speakers / TV"
            headline = "—"
        } else if snap.isMuted {
            isIdle = true
            unitText = ""
            badge = "Muted"
            headline = "Muted"
        } else if hasRecentFreshSignal {
            isLive = true
            let sigDB = reading.measurement.rmsDBFS(for: settings.weighting)
            let rawSPL = max(0.0, AcousticCalculator.liveSPL(
                fullScaleSPL: fsSPL,
                hardwareAttenuationDB: snap.hardwareAttenuationDB,
                signalDBFS: sigDB
            ))
            let rawSPL_A = max(0.0, AcousticCalculator.liveSPL(
                fullScaleSPL: fsSPL,
                hardwareAttenuationDB: snap.hardwareAttenuationDB,
                signalDBFS: reading.measurement.rmsDBFS_A
            ))
            lastLiveSPL_A = rawSPL_A

            if smoothedSPL < 1.0 {
                smoothedSPL = rawSPL
            } else {
                let alpha = rawSPL > smoothedSPL ? 0.48 : 0.24
                smoothedSPL = alpha * rawSPL + (1.0 - alpha) * smoothedSPL
            }
            displaySPL = smoothedSPL

            // Peak hold using lossless accumulated peak across 100% of frames
            let rawPeakSPL = AcousticCalculator.liveSPL(
                fullScaleSPL: fsSPL,
                hardwareAttenuationDB: snap.hardwareAttenuationDB,
                signalDBFS: reading.measurement.peakDBFS
            )
            if rawPeakSPL >= peakHoldSPL || now.timeIntervalSince(peakHoldTimestamp) > 3.0 {
                peakHoldSPL = max(displaySPL, rawPeakSPL)
                peakHoldTimestamp = now
            }

            // Integrate NIOSH dose using exact frame duration when available (0% dropped audio energy!)
            let frameDuration = (reading.frameCount > 0 && reading.sampleRate >= 8000.0)
                ? Double(reading.frameCount) / reading.sampleRate
                : dt
            if frameDuration > 0 {
                doseTracker.record(splDBA: rawSPL_A, durationSeconds: min(frameDuration, 1.5), now: now)
                if now.timeIntervalSince(lastDoseSaveDate) > 30.0 {
                    lastDoseSaveDate = now
                    settings.saveDoseHistory(doseTracker.history)
                }
            }

            zone = SafetyZone.classify(spl: rawSPL_A)
            headline = String(format: "%.1f", displaySPL)
            badge = now < flashCappedUntil ? "Capped!" : zone.label
        } else {
            smoothedSPL = 0
            lastLiveSPL_A = 0
            if now.timeIntervalSince(peakHoldTimestamp) > 3.0 { peakHoldSPL = 0 }
            displaySPL = max(0.0, estContinuousSPL)
            zone = SafetyZone.classify(spl: displaySPL)

            if case .permissionOrInitFailed = tapStatus {
                headline = String(format: "~%.0f", displaySPL)
                badge = "Est · Grant Tap"
            } else if !reading.receivedAnyAudio && tapRunning {
                headline = String(format: "~%.0f", displaySPL)
                badge = now < flashCappedUntil ? "Capped!" : "Quiet · Est"
            } else {
                isIdle = true
                headline = "—"
                badge = now < flashCappedUntil ? "Capped!" : "Silent"
            }
        }

        updateStatusBarButton(
            active: active,
            isLive: isLive,
            isIdle: isIdle,
            spl: displaySPL,
            estSPL: estContinuousSPL,
            zone: zone,
            cappedFlash: now < flashCappedUntil
        )

        if isMenuOpen {
            let today = doseTracker.todayRecord(now: now)
            let leq5m = doseTracker.rolling5MinLeq(now: now)
            let leqStr = leq5m.map { String(format: "%.0f dB", $0) } ?? "—"
            let doseStr = today.dosePercent < 10.0
                ? String(format: "%.1f%%", today.dosePercent)
                : String(format: "%.0f%%", today.dosePercent)
            // Always pass A-weighted SPL to NIOSH remaining duration (never dBZ!)
            let nioshRefSPL = isLive ? lastLiveSPL_A : max(estContinuousSPL, 60.0)
            let remSecs = doseTracker.remainingSafeSeconds(at: nioshRefSPL, now: now)
            let remStr = NIOSHDoseTracker.formatDuration(remSecs)

            let sigForV = isLive ? reading.measurement.rmsDBFS(for: settings.weighting) : AcousticCalculator.referenceTrackLUFS
            let mv = AcousticCalculator.deliveredMillivolts(
                dac: dac,
                transducer: transducer,
                hardwareAttenuationDB: snap.hardwareAttenuationDB,
                signalDBFS: sigForV
            )
            let hwVolPct = Int(round(snap.volumeScalar * 100.0))
            let elecText: String
            if !snap.hasVolumeControl {
                elecText = String(format: "Fixed 0 dB · %.0f mV (Use Ext Knob)", mv)
            } else if transducer.isWireless {
                elecText = "Vol \(hwVolPct)% · FS ~\(Int(round(fsSPL))) dB"
            } else {
                elecText = String(format: "DAC %.1f dB (%d%%) · %.1f mV", snap.hardwareAttenuationDB, hwVolPct, mv)
            }

            let vm = MeterViewModel(
                headlineValue: headline,
                unitText: unitText,
                statusBadge: badge,
                zone: zone,
                isLiveTap: isLive,
                isIdle: isIdle,
                showCeilingMarker: active && snap.hasVolumeControl,
                currentSPL: displaySPL,
                peakSPL: peakHoldSPL,
                ceilingSPL: settings.ceilingGuard.maxContinuousSPL,
                leq5mText: leqStr,
                doseText: doseStr,
                remainingText: remStr,
                deviceLine: snap.name,
                electricalLine: elecText,
                transducerLine: "\(transducer.displayName) · \(dac.label)"
            )
            meterView.update(vm)
        }
    }

    private func updateStatusBarButton(
        active: Bool,
        isLive: Bool,
        isIdle: Bool,
        spl: Double,
        estSPL: Double,
        zone: SafetyZone,
        cappedFlash: Bool
    ) {
        guard let button = statusItem.button else { return }

        let symbolName: String
        if cappedFlash {
            symbolName = "shield.lefthalf.filled"
        } else if !active {
            symbolName = "speaker.wave.2"
        } else if zone == .danger && isLive {
            symbolName = "ear.trianglebadge.exclamationmark"
        } else {
            symbolName = "headphones"
        }

        if symbolName != lastButtonSymbol {
            lastButtonSymbol = symbolName
            if let cached = symbolCache[symbolName] {
                button.image = cached
            } else if let img = NSImage(systemSymbolName: symbolName, accessibilityDescription: "SPLBar") {
                img.isTemplate = true
                symbolCache[symbolName] = img
                button.image = img
            }
        }

        let title: String
        let color: NSColor?
        let colorKey: Int
        if cappedFlash {
            title = " CAP \(settings.ceilingGuard.shortLabel)"
            color = .systemOrange
            colorKey = 1
        } else if !active {
            title = " —"
            color = nil
            colorKey = 0
        } else if currentHardware.isMuted {
            title = " Mute"
            color = nil
            colorKey = 0
        } else if isLive {
            title = String(format: " %2.0f dB", spl)
            switch zone {
            case .safe: color = nil; colorKey = 0
            case .moderate: color = .systemOrange; colorKey = 1
            case .danger: color = .systemRed; colorKey = 2
            }
        } else if isIdle {
            title = " — dB"
            color = nil
            colorKey = 0
        } else {
            title = String(format: " ~%2.0f dB", max(0, estSPL))
            if estSPL > 80.0 {
                color = .systemOrange
                colorKey = 1
            } else {
                color = nil
                colorKey = 0
            }
        }

        if title != lastButtonTitle || colorKey != lastButtonColorKey {
            lastButtonTitle = title
            lastButtonColorKey = colorKey
            var attrs: [NSAttributedString.Key: Any] = [.font: statusFont]
            if let color {
                attrs[.foregroundColor] = color
            }
            button.attributedTitle = NSAttributedString(string: title, attributes: attrs)
        }
    }

    // MARK: - NSMenu Construction

    public func menuWillOpen(_ menu: NSMenu) {
        isMenuOpen = true
        rebuildMenu()
        startMeterLoop()
        refreshDisplays(dt: 0)
    }

    public func menuDidClose(_ menu: NSMenu) {
        isMenuOpen = false
        startMeterLoop()
    }

    private func updatePresetMenuTitlesInPlace() {
        let fs = currentFullScaleSPL()
        for (preset, item) in presetItems {
            let targetDB = AcousticCalculator.targetHardwareAttenuationDB(
                targetListeningSPL: preset.targetSPL,
                fullScaleSPL: fs,
                minHardwareDB: currentHardware.minHardwareDB,
                maxHardwareDB: currentHardware.maxHardwareDB
            )
            let pct = hardware.volumePercent(forHardwareDB: targetDB)
            item.title = "\(preset.name)  (\(Int(preset.targetSPL)) dB · \(pct)%)"
            item.isEnabled = currentHardware.hasVolumeControl
        }
    }

    private func rebuildMenu() {
        menu.removeAllItems()
        presetItems.removeAll()

        // 1. Live Meter Header Card
        let meterItem = NSMenuItem()
        meterItem.view = meterView
        menu.addItem(meterItem)

        // 2. Permission hint if CoreAudio Process Tap isn't running while on headphones
        if shouldMonitorCurrentOutput, case .permissionOrInitFailed(let msg) = tap.status {
            let pItem = NSMenuItem(
                title: "Enable Live Audio Metering… (\(msg))",
                action: #selector(openAudioCaptureSettings),
                keyEquivalent: ""
            )
            pItem.target = self
            menu.addItem(pItem)
            menu.addItem(.separator())
        }

        // 3. 1-Click Calibrated Volume Presets (Study / Focus / Music / Max Safe)
        let presetsHeader = NSMenuItem(title: "Calibrated Volume Presets (-14 LUFS)", action: nil, keyEquivalent: "")
        presetsHeader.isEnabled = false
        menu.addItem(presetsHeader)

        let fs = currentFullScaleSPL()
        for preset in ListeningPreset.defaults {
            let targetDB = AcousticCalculator.targetHardwareAttenuationDB(
                targetListeningSPL: preset.targetSPL,
                fullScaleSPL: fs,
                minHardwareDB: currentHardware.minHardwareDB,
                maxHardwareDB: currentHardware.maxHardwareDB
            )
            let pct = hardware.volumePercent(forHardwareDB: targetDB)
            let item = NSMenuItem(
                title: "\(preset.name)  (\(Int(preset.targetSPL)) dB · \(pct)%)",
                action: #selector(applyPreset(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.representedObject = preset
            item.toolTip = preset.subtitle
            item.isEnabled = currentHardware.hasVolumeControl
            menu.addItem(item)
            presetItems.append((preset, item))
        }

        menu.addItem(.separator())

        // 4. Anti-Flashbang Hardware Ceiling Guard
        let ceilingMenu = NSMenu()
        for mode in CeilingGuardMode.allCases {
            let item = NSMenuItem(title: mode.title, action: #selector(selectCeilingMode(_:)), keyEquivalent: "")
            item.target = self
            item.tag = mode.rawValue
            item.state = (settings.ceilingGuard == mode) ? .on : .off
            ceilingMenu.addItem(item)
        }
        let ceilingParent = NSMenuItem(
            title: "Anti-Flashbang Ceiling: \(settings.ceilingGuard.shortLabel)",
            action: nil,
            keyEquivalent: ""
        )
        ceilingParent.submenu = ceilingMenu
        menu.addItem(ceilingParent)

        // 5. Headphone / IEM Profile Picker (grouped by category)
        let transducerMenu = NSMenu()
        let activeID = settings.selectedTransducerID

        for category in [TransducerCategory.generic, .iemPopular, .iemAudiophile, .studioHeadphones, .appleWireless] {
            let profiles = TransducerCatalog.builtIn.filter { $0.category == category }
            if profiles.isEmpty { continue }
            let sub = NSMenu()
            for p in profiles {
                let item = NSMenuItem(
                    title: "\(p.displayName)  [\(p.sensitivity.summary)]",
                    action: #selector(selectTransducer(_:)),
                    keyEquivalent: ""
                )
                item.target = self
                item.representedObject = p.id
                item.state = (p.id == activeID) ? .on : .off
                sub.addItem(item)
            }
            let catItem = NSMenuItem(title: category.rawValue, action: nil, keyEquivalent: "")
            catItem.submenu = sub
            if profiles.contains(where: { $0.id == activeID }) {
                catItem.state = .mixed
            }
            transducerMenu.addItem(catItem)
        }

        transducerMenu.addItem(.separator())
        let customP = settings.customTransducer
        let customSelectItem = NSMenuItem(
            title: "Custom: \(customP.model) [\(customP.sensitivity.summary)]",
            action: #selector(selectTransducer(_:)),
            keyEquivalent: ""
        )
        customSelectItem.target = self
        customSelectItem.representedObject = "custom_user"
        customSelectItem.state = (activeID == "custom_user") ? .on : .off
        transducerMenu.addItem(customSelectItem)

        let editCustomItem = NSMenuItem(
            title: "Configure Custom IEM / Headphone…",
            action: #selector(promptCustomTransducer),
            keyEquivalent: ""
        )
        editCustomItem.target = self
        transducerMenu.addItem(editCustomItem)

        let shownTransducer = effectiveTransducer(for: currentHardware)
        let transducerParent = NSMenuItem(
            title: "IEM / Headphone: \(shownTransducer.displayName)",
            action: nil,
            keyEquivalent: ""
        )
        transducerParent.submenu = transducerMenu
        menu.addItem(transducerParent)

        // 6. DAC Output Voltage Picker
        let dacMenu = NSMenu()
        let dacChoices: [DACProfile] = [
            .autoDetect,
            .appleSiliconLowZ,
            .appleSiliconHighZ,
            .appleUSBC_EU,
            .appleUSBC_US,
            .standard1V,
            .desktop2V,
        ]
        for choice in dacChoices {
            let item = NSMenuItem(title: choice.displayName, action: #selector(selectDAC(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = choice.id
            item.state = (settings.dacProfile.id == choice.id) ? .on : .off
            dacMenu.addItem(item)
        }
        dacMenu.addItem(.separator())
        let customDACItem = NSMenuItem(
            title: "Custom DAC Voltage…",
            action: #selector(promptCustomDAC),
            keyEquivalent: ""
        )
        customDACItem.target = self
        if case .custom = settings.dacProfile {
            customDACItem.state = .on
        }
        dacMenu.addItem(customDACItem)

        let resolved = resolvedDAC(for: currentHardware)
        let dacParent = NSMenuItem(
            title: String(format: "DAC Output: %.2f Vrms (%@)", resolved.maxVrms, resolved.label),
            action: nil,
            keyEquivalent: ""
        )
        dacParent.submenu = dacMenu
        menu.addItem(dacParent)

        menu.addItem(.separator())

        // 7. Options Submenu
        let optsMenu = NSMenu()

        let hpOnlyItem = NSMenuItem(
            title: "Headphones & DACs Only (Auto-Idle on Speakers/TV)",
            action: #selector(toggleHeadphonesOnly),
            keyEquivalent: ""
        )
        hpOnlyItem.target = self
        hpOnlyItem.state = settings.headphonesOnly ? .on : .off
        optsMenu.addItem(hpOnlyItem)

        let aWeightItem = NSMenuItem(
            title: "A-Weighted (dBA · NIOSH / WHO Standard)",
            action: #selector(selectAWeighted),
            keyEquivalent: ""
        )
        aWeightItem.target = self
        aWeightItem.state = (settings.weighting == .aWeighted) ? .on : .off
        optsMenu.addItem(aWeightItem)

        let zWeightItem = NSMenuItem(
            title: "Unweighted Flat (dBZ)",
            action: #selector(selectZWeighted),
            keyEquivalent: ""
        )
        zWeightItem.target = self
        zWeightItem.state = (settings.weighting == .zWeighted) ? .on : .off
        optsMenu.addItem(zWeightItem)

        optsMenu.addItem(.separator())

        let loginStatus = SMAppService.mainApp.status
        let loginTitle = (loginStatus == .requiresApproval)
            ? "Launch SPLBar at Login (Approve in System Settings…)"
            : "Launch SPLBar at Login"
        let loginItem = NSMenuItem(
            title: loginTitle,
            action: #selector(toggleLaunchAtLogin),
            keyEquivalent: ""
        )
        loginItem.target = self
        loginItem.state = (loginStatus == .enabled) ? .on : (loginStatus == .requiresApproval ? .mixed : .off)
        optsMenu.addItem(loginItem)

        let permItem = NSMenuItem(
            title: "Audio Capture Permission Settings…",
            action: #selector(openAudioCaptureSettings),
            keyEquivalent: ""
        )
        permItem.target = self
        optsMenu.addItem(permItem)

        let restartTapItem = NSMenuItem(
            title: "Restart Audio Metering Tap",
            action: #selector(restartAudioTap),
            keyEquivalent: ""
        )
        restartTapItem.target = self
        optsMenu.addItem(restartTapItem)

        let resetDoseItem = NSMenuItem(
            title: "Reset Today's Exposure Dose",
            action: #selector(resetTodayDose),
            keyEquivalent: ""
        )
        resetDoseItem.target = self
        optsMenu.addItem(resetDoseItem)

        let optsParent = NSMenuItem(title: "Settings & Calibration", action: nil, keyEquivalent: "")
        optsParent.submenu = optsMenu
        menu.addItem(optsParent)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: "Quit SPLBar", action: #selector(quitApp), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)
    }

    // MARK: - Actions

    @objc private func applyPreset(_ sender: NSMenuItem) {
        guard let preset = sender.representedObject as? ListeningPreset else { return }
        let targetDB = AcousticCalculator.targetHardwareAttenuationDB(
            targetListeningSPL: preset.targetSPL,
            fullScaleSPL: currentFullScaleSPL(),
            minHardwareDB: currentHardware.minHardwareDB,
            maxHardwareDB: currentHardware.maxHardwareDB
        )
        hardware.setHardwareAttenuationDB(targetDB)
    }

    @objc private func selectCeilingMode(_ sender: NSMenuItem) {
        guard let mode = CeilingGuardMode(rawValue: sender.tag) else { return }
        settings.ceilingGuard = mode
        consecutiveStuckClamps = 0
        lastClampedObservedDB = .nan
        enforceAntiFlashbangCeilingIfNeeded(snap: hardware.currentSnapshot())
        if !isMenuOpen { rebuildMenu() }
        refreshDisplays(dt: 0)
    }

    @objc private func selectTransducer(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        settings.selectedTransducerID = id
        consecutiveStuckClamps = 0
        enforceAntiFlashbangCeilingIfNeeded(snap: hardware.currentSnapshot())
        if !isMenuOpen { rebuildMenu() }
        refreshDisplays(dt: 0)
    }

    @objc private func selectDAC(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        switch id {
        case "apple_m_lowz": settings.dacProfile = .appleSiliconLowZ
        case "apple_m_highz": settings.dacProfile = .appleSiliconHighZ
        case "apple_usbc_us": settings.dacProfile = .appleUSBC_US
        case "apple_usbc_eu": settings.dacProfile = .appleUSBC_EU
        case "standard_1v": settings.dacProfile = .standard1V
        case "desktop_2v": settings.dacProfile = .desktop2V
        default: settings.dacProfile = .autoDetect
        }
        consecutiveStuckClamps = 0
        enforceAntiFlashbangCeilingIfNeeded(snap: hardware.currentSnapshot())
        if !isMenuOpen { rebuildMenu() }
        refreshDisplays(dt: 0)
    }

    @objc private func toggleHeadphonesOnly() {
        settings.headphonesOnly.toggle()
        handleHardwareUpdate(hardware.currentSnapshot())
    }

    @objc private func selectAWeighted() {
        settings.weighting = .aWeighted
        refreshDisplays(dt: 0)
    }

    @objc private func selectZWeighted() {
        settings.weighting = .zWeighted
        refreshDisplays(dt: 0)
    }

    @objc private func toggleLaunchAtLogin() {
        let status = SMAppService.mainApp.status
        if status == .requiresApproval {
            SMAppService.openSystemSettingsLoginItems()
            return
        }
        do {
            if status == .enabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
                if SMAppService.mainApp.status == .requiresApproval {
                    SMAppService.openSystemSettingsLoginItems()
                }
            }
        } catch {
            NSApp.activate(ignoringOtherApps: true)
            let alert = NSAlert()
            alert.messageText = "Launch at Login"
            alert.informativeText = "Could not update Login Items: \(error.localizedDescription)"
            alert.runModal()
        }
    }

    @objc private func restartAudioTap() {
        if shouldMonitorCurrentOutput {
            tap.restart()
        }
        if !isMenuOpen { rebuildMenu() }
        refreshDisplays(dt: 0)
    }

    @objc private func resetTodayDose() {
        doseTracker.resetToday()
        settings.saveDoseHistory(doseTracker.history)
        peakHoldSPL = 0
        refreshDisplays(dt: 0)
    }

    @objc private func openAudioCaptureSettings() {
        let candidates = [
            "x-apple.systempreferences:com.apple.preference.security?Privacy_AudioCapture",
            "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture",
        ]
        for s in candidates {
            if let url = URL(string: s), NSWorkspace.shared.open(url) {
                break
            }
        }
        tap.restart()
    }

    @objc private func promptCustomTransducer() {
        NSApp.activate(ignoringOtherApps: true)
        let current = settings.customTransducer

        let alert = NSAlert()
        alert.messageText = "Custom IEM / Headphone Calibration"
        alert.informativeText = "Enter the manufacturer sensitivity (40–160 dB) and impedance (1–2000 Ω)."
        alert.addButton(withTitle: "Save & Apply")
        alert.addButton(withTitle: "Cancel")

        let container = NSView(frame: NSRect(x: 0, y: 0, width: 300, height: 112))

        let nameField = NSTextField(frame: NSRect(x: 90, y: 84, width: 205, height: 22))
        nameField.stringValue = current.model
        let nameLbl = NSTextField(labelWithString: "Name:")
        nameLbl.frame = NSRect(x: 0, y: 86, width: 84, height: 18)

        let unitPopup = NSPopUpButton(frame: NSRect(x: 90, y: 54, width: 205, height: 24), pullsDown: false)
        unitPopup.addItems(withTitles: ["dB / mW (most common)", "dB / Vrms (Moondrop / Truthear)"])
        let unitLbl = NSTextField(labelWithString: "Spec Unit:")
        unitLbl.frame = NSRect(x: 0, y: 57, width: 84, height: 18)

        let sensField = NSTextField(frame: NSRect(x: 90, y: 27, width: 205, height: 22))
        let sensLbl = NSTextField(labelWithString: "Sensitivity:")
        sensLbl.frame = NSRect(x: 0, y: 29, width: 84, height: 18)

        let impField = NSTextField(frame: NSRect(x: 90, y: 0, width: 205, height: 22))
        let impLbl = NSTextField(labelWithString: "Impedance (Ω):")
        impLbl.frame = NSRect(x: 0, y: 2, width: 88, height: 18)

        switch current.sensitivity {
        case .dbPerMilliwatt(let db, let z):
            unitPopup.selectItem(at: 0)
            sensField.stringValue = String(format: "%.1f", db)
            impField.stringValue = String(format: "%.1f", z)
        case .dbPerVrms(let db, let z):
            unitPopup.selectItem(at: 1)
            sensField.stringValue = String(format: "%.1f", db)
            impField.stringValue = String(format: "%.1f", z)
        case .bluetoothFullScale(let fs):
            unitPopup.selectItem(at: 1)
            sensField.stringValue = String(format: "%.1f", fs)
            impField.stringValue = "32"
        }

        [nameLbl, nameField, unitLbl, unitPopup, sensLbl, sensField, impLbl, impField].forEach { container.addSubview($0) }
        alert.accessoryView = container

        if alert.runModal() == .alertFirstButtonReturn {
            let sensText = sensField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: ",", with: ".")
            let impText = impField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: ",", with: ".")
            guard let sensVal = Double(sensText), sensVal.isFinite, (40.0...160.0).contains(sensVal),
                  let impVal = Double(impText), impVal.isFinite, (1.0...2000.0).contains(impVal) else {
                showValidationAlert(title: "Invalid Calibration Values", message: "Please enter a numeric sensitivity (40–160 dB) and impedance (1–2000 Ω).")
                return
            }

            let cleanName = nameField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            let spec: SensitivitySpec = (unitPopup.indexOfSelectedItem == 1)
                ? .dbPerVrms(db: sensVal, impedanceOhms: impVal)
                : .dbPerMilliwatt(db: sensVal, impedanceOhms: impVal)

            settings.customTransducer = TransducerProfile(
                id: "custom_user",
                brand: "",
                model: cleanName.isEmpty ? "Custom IEM" : cleanName,
                category: .custom,
                sensitivity: spec
            )
            settings.selectedTransducerID = "custom_user"
            consecutiveStuckClamps = 0
            enforceAntiFlashbangCeilingIfNeeded(snap: hardware.currentSnapshot())
            if !isMenuOpen { rebuildMenu() }
            refreshDisplays(dt: 0)
        }
    }

    @objc private func promptCustomDAC() {
        NSApp.activate(ignoringOtherApps: true)
        let resolved = resolvedDAC(for: currentHardware)

        let alert = NSAlert()
        alert.messageText = "Custom DAC Output Calibration"
        alert.informativeText = "Enter your DAC/amp maximum RMS output voltage (0.05–30 Vrms) and output impedance (0–500 Ω)."
        alert.addButton(withTitle: "Save & Apply")
        alert.addButton(withTitle: "Cancel")

        let container = NSView(frame: NSRect(x: 0, y: 0, width: 280, height: 56))
        let vLbl = NSTextField(labelWithString: "Max Output (Vrms):")
        vLbl.frame = NSRect(x: 0, y: 30, width: 130, height: 18)
        let vField = NSTextField(frame: NSRect(x: 135, y: 28, width: 140, height: 22))
        vField.stringValue = String(format: "%.2f", resolved.maxVrms)

        let zLbl = NSTextField(labelWithString: "Output Z (Ω):")
        zLbl.frame = NSRect(x: 0, y: 2, width: 130, height: 18)
        let zField = NSTextField(frame: NSRect(x: 135, y: 0, width: 140, height: 22))
        zField.stringValue = String(format: "%.1f", resolved.outputImpedanceOhms)

        [vLbl, vField, zLbl, zField].forEach { container.addSubview($0) }
        alert.accessoryView = container

        if alert.runModal() == .alertFirstButtonReturn {
            let vText = vField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: ",", with: ".")
            let zText = zField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: ",", with: ".")
            guard let v = Double(vText), v.isFinite, (0.05...30.0).contains(v),
                  let z = Double(zText), z.isFinite, (0.0...500.0).contains(z) else {
                showValidationAlert(title: "Invalid DAC Values", message: "Please enter numeric voltage (0.05–30 Vrms) and output impedance (0–500 Ω).")
                return
            }
            settings.dacProfile = .custom(vrms: v, outputImpedanceOhms: z)
            consecutiveStuckClamps = 0
            enforceAntiFlashbangCeilingIfNeeded(snap: hardware.currentSnapshot())
            if !isMenuOpen { rebuildMenu() }
            refreshDisplays(dt: 0)
        }
    }

    private func showValidationAlert(title: String, message: String) {
        let err = NSAlert()
        err.alertStyle = .warning
        err.messageText = title
        err.informativeText = message
        err.runModal()
    }

    @objc private func quitApp() {
        NSApp.terminate(nil)
    }

    // MARK: - Sleep / Wake Resilience

    private func registerWorkspaceSleepWake() {
        let nc = NSWorkspace.shared.notificationCenter
        let sleepObs = nc.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.isShutDown else { return }
                self.tap.stop()
                self.settings.saveDoseHistory(self.doseTracker.history)
            }
        }
        let wakeObs = nc.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
                guard let self, !self.isShutDown else { return }
                self.handleHardwareUpdate(self.hardware.currentSnapshot())
            }
        }
        workspaceObservers = [sleepObs, wakeObs]
    }
}
