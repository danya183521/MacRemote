<p align="center"><img src="Phone/Assets.xcassets/AppIcon.appiconset/icon-1024.png" width="92" alt=""></p>
<h1 align="center">Mac Remote</h1>
<p align="center"><strong>Turn your iPhone into a trackpad, keyboard and media remote for your Mac.</strong></p>
<p align="center">iOS 17+ · macOS 14+ · SwiftUI · Local Wi-Fi</p>
<p align="center"><a href="#build-and-pair">Build & pair</a> · <a href="README.ru.md">Инструкция на русском</a></p>

## See the desktop and control it from one screen

Open **Экран** and choose a display. Keep the trackpad below the live picture or turn the phone sideways to put it beside the video. Pinch to zoom, tap directly, or open the keyboard for shortcuts.

<p align="center"><img src="Docs/screenshots/demo.png" width="280" alt="Illustrative layout with a fictional Demo Mac and a trackpad"><br><em>SwiftUI layout illustration with sample data. Actual controls may differ.</em></p>

**[Download the Universal Mac receiver](https://github.com/danya183521/MacRemote/releases/tag/v0.8.0)** · [Screen and network guide (RU)](Docs/M8.md)

Verify the ZIP against the SHA-256 on the release page before extracting it. Move Mac Remote.app to Applications. The build is ad hoc signed and not notarized. Gatekeeper may block it. Build from source with your own team if needed. Keep system protections enabled.

Watching a movie on a monitor connected to your Mac? Pick a HomePod, adjust the volume and pause playback without leaving the couch. Switch to the trackpad to find the next video or type a search from your phone.

| Screen | What you can do |
| --- | --- |
| Remote | Start with one of four layouts. Rearrange buttons and add shortcuts, text, websites or apps. |
| Trackpad | Move the pointer, drag, scroll with two fingers and right-click. |
| Keys | Type text, hold modifiers and send shortcuts or F1–F12. |
| Media | Control playback, navigate Safari and choose an audio output. |
| Apps | Launch Dock apps, switch between running apps and arrange windows. |

## Build and pair

Install the iPhone app from source with Xcode. There is no App Store build. Connect and unlock the iPhone, trust the Mac and enable Developer Mode if prompted. The app interface is in Russian. You need Xcode, XcodeGen and an Apple development team for device signing.

```sh
git clone https://github.com/danya183521/MacRemote.git
cd MacRemote
brew install xcodegen
xcodegen generate
open MacRemote.xcodeproj
```

1. In **Signing & Capabilities** for each target you build, select your team and replace the example bundle IDs with unique IDs. To keep these changes across regeneration, edit [project.yml](project.yml) before running XcodeGen again.
2. Open the downloaded app or run **Receiver** on your Mac. Grant Accessibility access for input control and allow incoming connections if prompted.
3. Run **Remote** on your iPhone. Allow Local Network access and connect both devices to the same Wi-Fi network.
4. Choose **Добавить iPhone…** in the Mac menu bar, select your Mac on the phone and confirm only if both six-digit codes match.

### HomePod and Safari

Open **Медиа → Найти колонки**. The receiver briefly opens the macOS Sound menu to select a system output. Keep the Sound icon visible in the menu bar. Apple Music has separate AirPlay controls. The Safari play/pause button uses the system media key, so another active player may respond.

### Connection and trust

Bonjour discovers nearby Macs. Commands travel over an encrypted local connection. Pairing keys are stored in Keychain. Revoke a paired phone from the receiver menu if you no longer want it to control your Mac. No account or cloud service is required for pairing.

### Development

[Phone](Phone) contains the iOS controls, [Mac](Mac) the menu bar receiver and [Shared](Shared) the protocol. Run the [tests](Tests) from the generated project:

```sh
xcodebuild -project MacRemote.xcodeproj -scheme Receiver -destination 'platform=macOS' test
```

## Privacy and limits

Pair only devices you control. A paired phone can type, click and run shortcuts, including in sensitive windows. Revoke lost devices immediately. The receiver authenticates paired keys and protects commands and media with ChaCha20-Poly1305. Screen and optional system audio stream in memory. No cloud relay or recording file is required.

Approve screen sharing separately on the Mac and grant Screen Recording in System Settings. Prefer a single session. **Always allow** covers every display and system audio for that paired phone. Stop sharing from the menu bar or revoke screen access independently. Muting playback does not stop capture. Start without audio to exclude it.

On Personal Hotspot, join the iPhone network from the Mac. If discovery fails, choose **По локальному IP…** and enter the Mac’s private IPv4 address and current receiver port. Do not forward ports. Hotspot routing and Apple peer-to-peer discovery depend on the OS. Neither is guaranteed. 1080p and 60 fps are ceilings, not measured performance. Timed idle sleep prevention does not wake a Mac or guarantee operation with its lid closed.
