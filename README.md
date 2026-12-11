<div align="center">

<img src="DisplayTuner/Resources/Assets.xcassets/AppIcon.appiconset/icon_256x256.png" width="128" alt="DisplayTuner icon">

# DisplayTuner

**One native macOS menu bar app for your monitor, mouse, headset and keyboard.**

[English](README.md) · [Türkçe](README.tr.md)

![macOS 15+](https://img.shields.io/badge/macOS-15%2B-black?logo=apple)
![Apple Silicon](https://img.shields.io/badge/Apple%20Silicon-arm64-blue)
![Swift 6](https://img.shields.io/badge/Swift-6-orange?logo=swift)
![License: MIT](https://img.shields.io/badge/License-MIT-green)

</div>

---

> [!IMPORTANT]
> **This is a personal project.** I built it for my own Mac and my own devices. It is **tested only on the hardware listed below**, and there is **no guarantee it works on other devices**. It talks to hardware directly and uses private macOS APIs, so use it at your own risk. Contributions that add support for more hardware are very welcome.

DisplayTuner replaces a pile of separate apps (BetterDisplay, LinearMouse, Razer Synapse, ASUS Armoury Crate and vendor keyboard tools) with one lightweight, Apple-style app. It lives in the menu bar, follows macOS design, and shows iPhone-style battery notifications.

## Screenshots

| Display | Headset EQ |
| :---: | :---: |
| <img src="docs/screenshots/en/display.jpg" width="420"> | <img src="docs/screenshots/en/headset.jpg" width="420"> |
| **Mouse** | **Mouse device** |
| <img src="docs/screenshots/en/mouse.jpg" width="420"> | <img src="docs/screenshots/en/mouseDevice.jpg" width="420"> |
| **Keyboard** | **Notifications** |
| <img src="docs/screenshots/en/keyboard.jpg" width="420"> | <img src="docs/screenshots/en/notifications.jpg" width="420"> |
| **Connected devices** | **Settings** |
| <img src="docs/screenshots/en/devices.jpg" width="420"> | <img src="docs/screenshots/en/settings.jpg" width="420"> |

## Features

### Display
- Picks every connected display (external monitor or MacBook display): resolution, HiDPI scaling, **every supported refresh rate**, and choosing the **main display**
- Forces the monitor to **RGB Full range** and reapplies your saved color profile every time the dock is plugged in
- Hardware controls over DDC/CI: brightness, contrast, red/green/blue gain
- Software color: gamma table (contrast, gamma, highlights, shadows, color temperature, per-channel gain) and an overlay filter (saturation, vibrance, hue, sepia)
- Color profiles with hotkeys (⌃⌥1 … ⌃⌥4), plus test patterns
- **Eye comfort** (night mode) for each display: manual, sunset to sunrise, or a custom schedule (⌃⌥N)
- **Make Main Display** button, and in the menu bar panel: show, hide, rename and drag to reorder displays

### Headset (Razer BlackShark V2 HyperSpeed)
- Battery level with low-battery alerts
- **10-band EQ** with a draggable curve and 14 tuned presets (Balanced, Footsteps, Distant Sounds, Cinematic, Pop, Electronic, Hip-Hop, Rock, Acoustic, Bass Boost, Movie, Voice, Night…), each editable with **Reset**, plus your own saved presets. Presets are tuned for this headset's measured sound (bright, light on bass). The EQ is saved to the headset's memory.
- Sidetone, auto power-off and dongle light

### Wireless earbuds (any Bluetooth headphones)
- System-wide 10-band EQ with the same presets, turned on automatically when Bluetooth headphones are the sound output
- AirPods-style battery for the left and right earbud and the case

### Mouse (ASUS ROG Gladius II Wireless)
- Battery level, logo and wheel lighting (effect, color, brightness)
- Reverse scroll for the mouse only (the trackpad keeps natural scrolling), pointer speed beyond the macOS limit, linear movement (acceleration off)
- Cursor size, shape and color
- **Mouse buttons**: side buttons for Back / Forward like on Windows, middle button for trackpad gestures (Mission Control, app windows, show desktop, Launchpad, previous/next space, close/new tab), with a live preview of which button you pressed

### Keyboard (PUSAT K3 Pro)
- Profiles, lighting effect, brightness, speed and direction
- **Fix the `< >` key**: on this Windows keyboard macOS typed `"` instead of `<`. A switch fixes it for this keyboard only; the Mac's own keyboard is not affected

### Disk and Finder
- **Disk page**: see what takes up space with a DaisyDisk-style sunburst chart, then show items in Finder or move them to the Trash
- Fast scans that are remembered: the last result opens instantly and updates live while the Disk page is open
- Finder fixes: keep icons arranged (no gaps after deleting), folder sizes in list view, status and path bar
- **"New Text Document"** in the Finder right-click menu

### Everything else
- iPhone-style HUDs, notifications and a critical low-battery alert, with alert levels you choose
- Dock automation: when the dock connects, color is fixed and battery info refreshes
- Built-in color picker, light/dark theme, **English and Turkish**
- Launch at login

## Tested hardware

| Device | Model | ID |
| --- | --- | --- |
| Mac | MacBook Air M5, macOS 27 | — |
| Dock | Ugreen DisplayLink dock | — |
| Monitor | PR27R165QC | vendor 13924, model 9984 |
| Headset | Razer BlackShark V2 HyperSpeed | 1532:0565 |
| Mouse | ASUS ROG Gladius II Wireless | 0B05:18A0 |
| Keyboard | PUSAT K3 Pro | 0C45:5004 |

Device IDs are currently written in the code. Other devices will not be detected, and other monitors only get the general display features.

## Download

Get the latest `.zip` from [Releases](https://github.com/okmen1306/DisplayTuner/releases), unzip it and move **DisplayTuner.app** to `/Applications`.
The app is not notarized by Apple, so the first time **right-click → Open**, or run `xattr -dr com.apple.quarantine /Applications/DisplayTuner.app`.

## Build and install

Requirements: an Apple Silicon Mac, macOS 15 or later, and Xcode 16 or later.

```bash
git clone https://github.com/okmen1306/DisplayTuner.git
cd DisplayTuner
./scripts/create-signing-cert.sh   # optional, run once: keeps macOS permissions across updates
./scripts/install.sh               # builds Release, installs to /Applications and launches it
```

On first launch, macOS asks for **Accessibility** (scroll reversal and cursor) and **Input Monitoring** (keyboard). The app has no sandbox and uses private frameworks, so it cannot be distributed through the App Store.

## How it works

- **DDC/CI** through `IOAVService` for monitor brightness, contrast and gain
- **Connection mode** (RGB Full / YCbCr, bit depth) through private `CADisplay` APIs in a short-lived helper process
- **Gamma tables** through `CGSetDisplayTransferByTable`; color filters through a transparent `CABackdropLayer` overlay
- **HID** reports for the headset, mouse and keyboard; their protocols were reverse-engineered for interoperability and are documented in [`docs/AGENT_BRIEF.md`](docs/AGENT_BRIEF.md)
- Scroll reversal through a `CGEventTap`, and pointer speed through `IOHIDEventSystemClient`

## Contributing

Contributions are welcome, especially support for **more monitors, headsets, mice and keyboards**. See [CONTRIBUTING.md](CONTRIBUTING.md).

## Disclaimer

This software is provided "as is", without warranty of any kind. It writes settings to your monitor and peripherals. It is not affiliated with Apple, Razer, ASUS, PUSAT or any monitor maker; all trademarks belong to their owners.

## License

[MIT](LICENSE)
