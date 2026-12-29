<p align="center"><img src="Phone/Assets.xcassets/AppIcon.appiconset/icon-1024.png" width="92" alt=""></p>
<h1 align="center">Mac Remote</h1>
<p align="center"><strong>Turn your iPhone into a trackpad, keyboard and media remote for your Mac.</strong></p>
<p align="center">iOS 17+ · macOS 14+ · SwiftUI · Local Wi-Fi</p>
<p align="center"><a href="#build-and-pair">Build & pair</a> · <a href="README.ru.md">Инструкция на русском</a></p>

<p align="center">
<img src="Docs/screenshots/01-remote.png" width="23%" alt="Presentation remote">
<img src="Docs/screenshots/02-trackpad.png" width="23%" alt="Trackpad">
<img src="Docs/screenshots/03-keyboard.png" width="23%" alt="Keyboard shortcuts">
<img src="Docs/screenshots/04-media.png" width="23%" alt="Safari controls">
</p>

Watching a movie on a monitor connected to your Mac? Pick a HomePod, adjust the volume and pause playback without leaving the couch. Switch to the trackpad to find the next video or type a search from your phone.

| Screen | What you can do |
| --- | --- |
| Remote | Start with one of four layouts. Rearrange buttons and add shortcuts, text, websites or apps. |
| Trackpad | Move the pointer, drag, scroll with two fingers and right-click. |
| Keys | Type text, hold modifiers and send shortcuts or F1–F12. |
| Media | Control playback, navigate Safari and choose an audio output. |
| Apps | Launch Dock apps, switch between running apps and arrange windows. |

## Build and pair

This is a source distribution. The app interface is in Russian. You need Xcode, XcodeGen and an Apple development team for device signing.

```sh
git clone https://github.com/danya183521/MacRemote.git
cd MacRemote
brew install xcodegen
xcodegen generate
open MacRemote.xcodeproj
```

1. In **Signing & Capabilities** for both targets, select your team and replace the example bundle IDs with unique IDs. To keep these changes across regeneration, edit [project.yml](project.yml) before running XcodeGen again.
2. Run **Receiver** on your Mac. Grant Accessibility access for input control and allow incoming connections if prompted.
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
