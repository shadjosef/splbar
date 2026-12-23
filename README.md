<p align="center"><img src="Resources/AppIcon-1024.png" alt="SPLBar" width="112"></p>

<h1 align="center">SPLBar</h1>

<p align="center"><b>Your Mac's missing headphone dB meter, minus the virtual audio driver bloat.</b><br>Real-time calibrated dB(A) SPL, NIOSH hearing-safety dose, and an anti-flashbang hardware volume guard — built natively in Swift 6 + CoreAudio.</p>

<p align="center">
  <a href="https://github.com/shadjosef/splbar/releases/latest"><img src="https://img.shields.io/github/v/release/shadjosef/splbar?style=for-the-badge&logo=github&label=release&color=2EA043" alt="Latest release"></a>
  <a href="https://github.com/shadjosef/splbar/actions/workflows/ci.yml"><img src="https://img.shields.io/github/actions/workflow/status/shadjosef/splbar/ci.yml?branch=main&style=for-the-badge&logo=githubactions&logoColor=white&label=build" alt="CI Build"></a>
  <img src="https://img.shields.io/badge/macOS-14.2%2B-111318?style=for-the-badge&logo=apple&logoColor=white" alt="macOS 14.2+">
</p>
<p align="center">
  <img src="https://img.shields.io/badge/built%20with-Swift%206-F05138?style=flat-square&logo=swift&logoColor=white" alt="Swift 6">
  <img src="https://img.shields.io/badge/no%20HAL%20driver%20%C2%B7%20no%20Electron-2EA043?style=flat-square" alt="No virtual audio drivers, no Electron">
  <img src="https://img.shields.io/badge/bundle-708%20KB%20ARM64%20%C2%B7%201.1%20MB%20Univ-0078D4?style=flat-square" alt="708 KB ARM64 / 1.1 MB Universal bundle">
  <img src="https://img.shields.io/badge/RAM-15%20MB-2EA043?style=flat-square" alt="15 MB physical RAM">
  <img src="https://img.shields.io/badge/idle%20CPU-0.0%25-2EA043?style=flat-square" alt="0.0% idle CPU">
  <img src="https://img.shields.io/badge/license-MIT-555?style=flat-square" alt="MIT License">
  <a href="https://github.com/shadjosef/splbar/stargazers"><img src="https://img.shields.io/github/stars/shadjosef/splbar?style=flat-square&logo=github&color=E3B341" alt="Stars"></a>
</p>

<p align="center">
  <a href="https://github.com/shadjosef/splbar/releases/latest"><b>Download SPLBar.app</b></a> ·
  <a href="#install">Install</a> ·
  <a href="#comparison">Comparison</a> ·
  <a href="#benchmarks">Benchmarks</a> ·
  <a href="#acoustic-physics">Acoustic Physics</a> ·
  <a href="#remove">Remove</a>
</p>

<p align="center"><img src="docs/screenshots/splbar-showcase.png" alt="SPLBar native macOS menu bar showing live calibrated dB(A) SPL metering, NIOSH exposure dose, calibrated volume presets, and the Anti-Flashbang Hardware Ceiling Guard" width="100%"></p>

> [!NOTE]
> **Permissions & Code Signing (macOS 15+ Gatekeeper).** SPLBar uses Apple's native macOS 14.2+ **CoreAudio Process Tap** (`CATapDescription` with `muteBehavior = .unmuted`), so macOS prompts once for **System Audio Recording Only**. SPLBar **never records, saves, or transmits audio** — buffers are reduced to RMS floats in memory and discarded immediately. Prebuilt GitHub Releases are ad-hoc signed; because macOS 15+ removed `right-click → Open` for quarantined downloads, install via `brew install --cask --no-quarantine shadjosef/tap/splbar`, open **System Settings → Privacy & Security → Open Anyway**, run `xattr -dr com.apple.quarantine /Applications/SPLBar.app`, or build from source in ~5 seconds with `make run`.

<details>
<summary><b>Table of contents</b></summary>

- [Why SPLBar](#why-splbar)
- [Comparison](#comparison)
- [What's inside](#whats-inside)
- [Install](#install)
- [Benchmarks](#benchmarks)
- [Acoustic Physics](#acoustic-physics)
- [Privacy & Safety](#privacy--safety)
- [Remove](#remove)
- [For developers](#for-developers)
- [License](#license)

</details>

## Why SPLBar

<p align="center"><b>708 KB</b> ARM64 (<b>1.1 MB</b> Universal) · <b>15 MB</b> physical RAM (<b>4.2 MB</b> live heap) · <b>0.0%</b> idle CPU · <b>0</b> virtual audio drivers · <b>≤ 0.20 dB</b> IEC 61672-1 Table 3 accuracy</p>

macOS ships **no native headphone loudness meter** (unlike iOS Control Center), even though Apple Silicon MacBooks (`M1 Pro/Max`, `M2/M3/M4`) drive their 3.5mm jack at **`1.25 Vrms`** (`< 150 Ω`) and **`3.0 Vrms`** (`≥ 150 Ω`). Plugging sensitive wired IEMs (`105–126 dB/Vrms`) into a Mac whose volume was left at 80–90% can blast **105–115+ dB SPL** from a single loud video or notification.

Existing macOS audio utilities either install invasive AudioHAL virtual drivers (causing dropouts, latency, or memory leaks), only measure uncalibrated digital `dBFS`, or calibrate only Bluetooth AirPods. **SPLBar** combines real electrical & acoustic physics with Apple's zero-driver CoreAudio Process Tap so wired IEMs, studio headphones, USB-C dongles, and AirPods all get accurate ear-level `dB(A)` metering and instant hardware flashbang protection.

---

## Comparison

| Capability | **SPLBar** | Auricle | eqMac | SoundSource | iOS Headphone Levels |
| :--- | :---: | :---: | :---: | :---: | :---: |
| **Platform** | macOS 14.2+ | macOS 15+ | macOS | macOS | iOS / iPadOS only |
| **Zero Virtual Audio Drivers (0 ms latency)** | **Yes** (`.unmuted` tap) | Yes | No (HAL driver) | No (ARK plugin) | Native |
| **Wired IEM Physics (`dB/mW` + `Ω` + `Vrms` + `Zout`)** | **Yes** (40 profiles + custom) | Bluetooth-focused | No (`dBFS` only) | No (`dBFS` only) | Rough voltage est. |
| **Exact CoreAudio Hardware DAC dB (`-63.5..0 dB`)** | **Yes** | Scalar slope est. | N/A | N/A | Apple/Beats only |
| **Smart Signal-Aware Hearing Guard & Plug-In Protection** | **Yes** (opt-in) | No | No | Manual limiter | "Reduce Loud Audio" |
| **1-Click Calibrated SPL Presets (`55/65/75/80 dB`)** | **Yes** (exact HUD %) | No | No | No | No |
| **IEC 61672-1 A-Weighting + NIOSH 3 dB Dose** | **Yes** (`≤ 0.20 dB`) | Yes | No | No | Yes |
| **Bundle Size & Price** | **`708 KB` ARM64 / `1.1 MB` Univ · Free (MIT)** | Free (MIT) | Freemium / Pro | ~$49 | Built-in |

> **Why Native Swift 6 instead of Rust?** We benchmarked a bare 40-line Objective-C/C `NSStatusItem` + `AudioHardwareCreateProcessTap` skeleton with `footprint` on macOS: Apple's own `AppKit` + `CoreAudio` frameworks alone set a hard **`12 MB`** physical RAM floor in *any* language (C, Rust, or Swift). Because macOS bundles the ABI-stable Swift runtime in the OS dyld shared cache, Swift 6 compiles directly against `CATapDescription`, `CoreAudio`, `AppKit`, and `SMAppService` with **zero third-party crates**, **zero FFI glue**, a **`421 KB` stripped ARM64 binary** (**`708 KB`** total `.app` bundle), **`4.2 MB` live heap (`15 MB` total physical footprint — only `+3 MB` above the bare C floor)**, and **`0` memory leaks**. A Rust rewrite (`objc2` + `coreaudio-sys`) would hit the exact same `12 MB+` AppKit/CoreAudio RAM floor while shipping a larger static binary.

---

## What's inside

| Feature | How it works |
| :--- | :--- |
| **Live Calibrated `dB(A)` Menu-Bar Meter** | Reads live CoreAudio DAC attenuation (`kAudioDevicePropertyVolumeDecibels`), combines it with your transducer sensitivity + DAC `Vrms` + `Zout` voltage divider, and continuously integrates **100% of audio frames** through a custom 3-biquad IEC 61672-1 A-weighting filter — automatically accounting for Spotify/YouTube/Chrome in-app volume sliders (`Sig -XX dBFS`). |
| **Opt-In Smart Hearing Guard (Zero Volume Fighting)** | **Off (Monitor Only) by default** — never hijacks your volume keys without permission. When enabled, choose **Smart Live Limiter** (signal-aware: only steps down if *actual* measured live `dB(A)` exceeds your cap or hits a flashbang spike — never clamps quiet tracks or lowered app sliders), **Plug-In Anti-Flashbang** (clamps unsafe leftover volume once on connect, then leaves keys free), or **Strict Hardware Lock**, with a 1-click **Pause 30m** button. |
| **1-Click Calibrated Presets + Exact macOS HUD `%`** | Instantly sets exact hardware DAC dB for **`Study (55 dB)`**, **`Focus (65 dB)`**, **`Music (75 dB)`**, and **`Max Safe (80 dB)`**. Dynamically infers each device's real perceptual `VirtualMainVolume` taper exponent ($s = x^k$, exact $k = 2.0$ on Apple Silicon) so displayed `%` matches the macOS Volume HUD to ±1%. |
| **Smart TCC Zero-Buffer Detection** | Queries `kAudioHardwarePropertyProcessObjectList` (zero permissions) to distinguish true silence from a macOS `System Audio Recording Only` permission block, showing an actionable 1-click System Settings link whenever audio is playing but TCC is silencing the tap. |
| **Inline Volume Slider + Low-App-Volume Detection** | Smooth native `NSSlider` right inside the dropdown lets you adjust volume while watching live `dB(A)` respond in real time. Automatically flags **`Low App Vol`** when your Mac is near `100%` while a browser/player slider (e.g., YouTube Music / Spotify web) is attenuating the digital stream below `-42 dBFS`. |
| **Zero-Bloat Lazy UI Lifecycle** | Menu items, submenus, and the meter view are allocated **only while the dropdown is open**, torn down immediately on close with `malloc_zone_pressure_relief` — keeping idle RAM at **`15 MB`** (`4.2 MB` live heap, `0` leaks). |
| **NIOSH / WHO Daily Safe Exposure Dose + 7-Day History** | Tracks daily exposure with the 3 dB exchange rate (`85 dBA × 8h = 100%`, `< 70 dBA = 0%`), rolling 5-minute `Leq`, safe time remaining, and a 7-day local JSON history viewable right inside `Settings & Calibration`. |
| **40 Built-In IEM / Headphone Profiles + Custom** | Includes Moondrop, Truthear, 7Hz, Simgot, Kiwi Ears, Tangzu, Letshuoer, Sennheiser, Beyerdynamic, Sony, Audio-Technica, HiFiMAN, Shure, ThieAudio, Koss, and Apple EarPods/AirPods — plus Custom Calibration (`dB/mW @ Ω` or `dB/Vrms @ Ω`) and Custom DAC `Vrms`. |
| **Locale-Independent Auto-Idle (0 Wakeups/sec)** | Detects built-in headphones via CoreAudio UID & `'hdpn'`/`'ispk'` FourCC (works across every macOS language) and completely stops both the audio tap and polling timer when switched to MacBook Speakers, AirPlay, HDMI, or TV/soundbars. |

---

## Install

### Option 1: Install with Homebrew (macOS 14.2+ Apple Silicon & Intel Universal)

```bash
# Prebuilt Universal binary is ad-hoc signed; --no-quarantine avoids the macOS 15+ Gatekeeper prompt
brew install --cask --no-quarantine shadjosef/tap/splbar
```

### Option 2: Download prebuilt Universal `SPLBar.app`

1. Download `SPLBar-0.3.1-universal.zip` from [**GitHub Releases**](https://github.com/shadjosef/splbar/releases/latest).
2. Unzip and move `SPLBar.app` into `/Applications/`.
3. Remove quarantine (`xattr -dr com.apple.quarantine /Applications/SPLBar.app`) or launch once and click **System Settings → Privacy & Security → Open Anyway** (macOS 15+ no longer supports `right-click → Open` for ad-hoc signed downloads).
4. Allow **System Audio Recording Only** when macOS prompts (needed solely to read real-time loudness levels).
5. *(Tip for Ice / Bartender / notched MacBook users: if your menu-bar manager tucks new icons into the hidden section, click its dot and `⌘`-drag `SPLBar` into your visible section — SPLBar saves its menu-bar position automatically.)*

### Option 3: Build & install from source (Xcode / Swift 6+)

```bash
git clone https://github.com/shadjosef/splbar.git
cd splbar

# Run all 21 acoustic physics, IEC 61672-1 A-weighting, volume curve, and limiter tests
swift test --parallel

# Build release binary, ad-hoc sign, install to /Applications/SPLBar.app, and launch
make run

# Optional: run non-interactive read-only live hardware & CoreAudio tap probe
/Applications/SPLBar.app/Contents/MacOS/SPLBar --probe
```

*(Optionally sign with your own Apple Developer ID via `SIGN_IDENTITY="Developer ID Application: ..." make install` so macOS TCC retains Audio Capture permission across rebuilds.)*

---

## Benchmarks

Measured live on a **MacBook Air M2 (`Mac14,2`, 16 GB, macOS 27.2.1)** driving `External Headphones` (`AppleCS42L84Audio`):

| Metric | Measured Result |
| :--- | :--- |
| **App Bundle Size (`/Applications/SPLBar.app`)** | **`708 KB`** native ARM64 (`421 KB` stripped binary) · `1.1 MB` Universal |
| **Physical RAM (`footprint`) & Live Heap (`leaks`)** | **`15 MB` total footprint** (`4.2 MB` live heap, `0` leaks — bare C/ObjC floor is `12 MB`) |
| **Steady-State Idle CPU / Active 48 kHz Metering CPU** | **`0.0%` idle** · **`~0.1%` active 48 kHz live metering** |
| **Audio Playback Latency Added** | **`0.0 ms`** (read-only `.unmuted` Process Tap) |
| **External Third-Party Dependencies** | **`0`** (100% Apple system frameworks) |
| **IEC 61672-1 A-Weighting Error (`31.5 Hz – 16 kHz`)** | **`≤ 0.20 dB`** vs IEC Table 3 nominal (`≤ 0.30 dB` analytical) @ `44.1 / 48 / 96 kHz` |
| **Apple Silicon HUD Volume Curve Accuracy (`k = 2.0000`)** | **`±0.5%`** across measured HUD points (`50%–81%`, live-inferred $s = x^k$ per device) |
| **Release Build Time (`swift build -c release`)** | **`~4.9 s`** incremental / **`~8.3 s`** clean |

---

## Acoustic Physics

SPLBar computes calibrated ear-level sound pressure directly from physical electrical & acoustic terms:

1. **Sensitivity conversion** (`dB/mW @ Z` → `dB/Vrms`):
   $$S_{\text{Vrms}} = S_{\text{mW}} + 10 \log_{10}\left(\frac{1000}{Z_{\text{load}}}\right)$$

2. **Full-scale acoustic ceiling** (accounting for DAC max RMS voltage $V_{\max}$ and output impedance divider $Z_{\text{out}}$):
   $$L_{\text{FS}} = S_{\text{Vrms}} + 20 \log_{10}\left(V_{\max} \cdot \frac{Z_{\text{load}}}{Z_{\text{load}} + Z_{\text{out}}}\right)$$

3. **Live calibrated `dB(A)` SPL:**
   $$L_{\text{live}} = L_{\text{FS}} + G_{\text{hw,dB}} + L_{\text{A-weighted,dBFS}}$$
   - $G_{\text{hw,dB}} \le 0$: Exact hardware DAC attenuation from `kAudioDevicePropertyVolumeDecibels` (`-63.5 dB` to `0.0 dB` on Apple Silicon). Fixed-output USB DACs without OS volume control default conservatively to `0.0 dB` (full scale) and display `Fixed 0 dB (Use Ext Knob)` so SPL is never dangerously under-reported.
   - $L_{\text{A-weighted,dBFS}} \le 0$: Losslessly accumulated stereo RMS (`max(L, R)`) through 2 bilinear HPF biquads (`20.6 Hz`, `107.7 Hz`, `737.9 Hz`) + 1 matched-Z LPF biquad (`12,194 Hz`) with Nyquist zero compensation (`r = 0.11`), normalized to `0.00 dB` at `1 kHz`.

4. **NIOSH / WHO 3 dB Exchange-Rate Dose:**
   $$T_{\text{allowed}}(L) = 8\text{ h} \times 2^{(85 - L)/3} \quad (L \ge 70\text{ dBA})$$

### Auto-Detected Apple & External DAC Profiles

| Hardware | Default Voltage | Output Impedance |
| :--- | :---: | :---: |
| Apple Silicon 3.5mm (`Mac13+` built-in, `Z < 150 Ω`) | `1.25 Vrms` | `0.4 Ω` |
| Apple Silicon 3.5mm (`Mac13+` built-in, `Z ≥ 150 Ω`) | `3.00 Vrms` | `0.4 Ω` |
| Apple USB-C Dongle (macOS region default: EU `A2155` / US `A2049`, manual override in menu) | `0.50` / `1.00 Vrms` | `0.9 Ω` |
| Third-Party External USB DAC (non-built-in transport; set exact `Vrms` in Custom DAC) | `1.00 Vrms` | `1.0 Ω` |
| Standard Mac 3.5mm Jack | `1.00 Vrms` | `1.0 Ω` |

---

## Privacy & Safety

- **100% Local · Zero Network Calls:** SPLBar contains no networking code, analytics, or update telemetry.
- **Zero Audio Recording:** Audio samples are summed in-memory inside the CoreAudio callback and never touch disk.
- **Non-Invasive Read-Only Tap:** Uses `muteBehavior = .unmuted` — killing or uninstalling SPLBar can never interrupt audio output.
- **Disclaimer:** Acoustic estimates are typically within ~1–3 dB when transducer specs and DAC voltage match manufacturer data. SPLBar is an educational hearing-safety utility, not a certified medical Class 1 sound level meter.

---

## Remove

SPLBar installs **zero** kernel extensions, **zero** virtual audio drivers (`/Library/Audio/Plug-Ins/HAL`), and **zero** system daemons. To uninstall completely:

```bash
osascript -e 'tell application "SPLBar" to quit' 2>/dev/null || true
rm -rf /Applications/SPLBar.app ~/Library/Application\ Support/SPLBar
defaults delete com.shadjosef.splbar 2>/dev/null || true
```

---

## For developers

```text
Sources/
├── SPLBarCore/                   # Pure Swift 6 physics, DSP & dose library (21 XCTest unit tests)
│   ├── AcousticModels.swift      # 40 IEM/headphone profiles, DAC auto-detect, voltage divider math
│   ├── AWeightingFilter.swift    # IEC 61672-1 3-biquad filter (NaN-safe, zero-alloc EnergyBlock)
│   ├── NIOSHDoseTracker.swift    # 3 dB exchange-rate dose, 5m Leq, 7-day persistence model
│   └── SafetyZone.swift          # Safety zones, calibrated presets, ceiling guard math
└── SPLBarApp/                    # Native AppKit + CoreAudio menu-bar executable
    ├── CoreAudioHardware.swift   # Locale-independent device monitor, exact ch0/ch1/ch2 dB read/write
    ├── ProcessAudioTap.swift     # macOS 14.2+ read-only CATapDescription + lock-free accumulator
    ├── SettingsStore.swift       # Local UserDefaults & async atomic 7-day dose persistence
    ├── SPLMeterView.swift        # Native CoreGraphics live segmented SPL meter card
    ├── StatusBarController.swift # Cached 0.1%-CPU status item, ceiling guard, custom sheets
    └── main.swift                # LSUIElement entry point, Edit menu (Cmd+C/V), single-instance guard
```

```bash
make test      # Run SPLBarCore unit tests
make build     # Compile release binary
make app       # Package dist/SPLBar.app without installing
make install   # Build, sign & install into /Applications/SPLBar.app
make run       # Install & launch SPLBar.app
```

---

## License

MIT License — see [LICENSE](LICENSE).
