# Pocketshell

Personal sideloaded iOS SSH terminal app built with Swift 6, SwiftUI (iOS 17+), [SwiftTerm](https://github.com/migueldeicaza/SwiftTerm), and [Citadel](https://github.com/orlandos-nl/Citadel), packaged as an unsigned `Pocketshell.ipa` for LiveContainer + SideStore (not intended for App Store distribution).

## Features

- **Native Terminal (`SwiftTerm`)**: VT100/`xterm-256color`, truecolor, UTF-8, bold/italic/underline, mouse reporting, 5,000-line scrollback, and pinch-to-zoom font sizing persisted in `UserDefaults`.
- **Wrapped URL Tap Confirmation**: Reconstructs soft-wrapped multi-line `http://`/`https://` URLs and supports explicit OSC 8 hyperlinks, routing taps to a confirmation dialog instead of opening Safari directly.
- **SSH2 PTY & SFTP (`Citadel`)**: Pure-Swift SwiftNIO SSH2 transport with 15-second keepalive liveness probes, foreground reconnect detection (`scenePhase == .active`), Trust-On-First-Use (TOFU) host-key pinning, and chunked SFTP upload with automatic remote parent directory creation (`mkdir -p`), tilde expansion, optional SFTP-to-PTY path prefix rewriting, and POSIX shell escaping.
- **LiveContainer-Compatible Keychain Storage**: Single-target bundle using standard `kSecClassGenericPassword` (no custom Keychain Access Group entitlement or App Extensions). Supports on-device Ed25519 keypair generation with 1-tap OpenSSH public key copy, PEM/OpenSSH private key import (Ed25519, OpenSSH RSA, PEM ECDSA), and password authentication.
- **Built-in Host Presets** (seeded on first launch):
  - `windows-20 (WSL2)` — `cisco@windows-20:2222`, startup command `fm`, remote upload directory `/home/cisco/.term-uploads`
  - `windows-20 (WinSSH)` — `HaMik@windows-20:22`, remote upload directory `C:/Users/HaMik/.term-uploads`, path rewrite `C:/Users/HaMik/` → `/mnt/c/Users/HaMik/`
  - `macbook-20` — `cisco@macbook-20:22`, remote upload directory `~/.term-uploads`
- **Privacy Usage Descriptions**: `App/Info.plist` declares Microphone, Speech Recognition, Photo Library, and Camera usage descriptions for planned voice dictation and photo/camera SFTP upload UI.

## `Packages/PocketshellUI`

Swift 6 SwiftPM package targeting iOS 17+ containing Pocketshell's hybrid obsidian/mint SwiftUI interface and interaction engines:

- **Theme** (`Theme/ObsidianTheme.swift`): Obsidian/mint design tokens (`#0B0E14` canvas, `#141922` surface, `#232B38` border, `#6EF2A6` mint accent, `#F87171` coral accent) and five built-in `TerminalThemePreset` palettes with 5-dot `ThemeSwatchDotsView` previews.
- **Screens** (`Screens/`):
  - `HostsListView`: Minimal Connections home screen with grouped `CONNECTIONS` cards, 1-tap connect, and swipe/context-menu edit, duplicate, or delete.
  - `HostEditorView`: Host profile editor with Tailscale quick presets (`windows-20 WSL2 :2222`, `windows-20 WinSSH :22`, `macbook-20 :22`), Generated Ed25519 (with 1-tap Copy Public Key) / Imported Key / Password auth, startup command, remote upload directory, optional SFTP-to-PTY path-rewrite prefixes, and theme picker.
  - `TerminalWorkspaceView`: Composable terminal workspace uniting the tab strip, terminal canvas slot, arrow trackpad overlay, dismissible reconnect banner, floating CommandDial, voice/upload overlay slots, collapsible Extra Keys / Snippets drawer, and URL confirmation sheet.
  - `SettingsView`: Terminal font size/theme/haptics, arrow trackpad hold delay and drag sensitivity, voice auto-enter, SFTP image compression/dimension, and auto-reconnect settings.
- **Controls & Engines** (`Controls/`, `Models/`):
  - `SessionTabStripView`: Compact multi-session tab bar that hides automatically when `<= 1` tab is open.
  - `CommandDialView` & `CommandDialStateMachine`: Floating bottom-right radial `⌘` dial with tap/drag quarter-circle arc selection and live breadcrumb pill (`Voice`, `Tmux`, `Input`, `Common keys`, `Keyboard`).
  - `HoldArrowTrackpadOverlay` & `ArrowTrackpadEngine`: Press-and-hold screen arrow trackpad (~250 ms default hold) with directional HUD emitting ANSI arrow sequences (`\x1b[A`–`\x1b[D`) while passing normal taps, scrolling, and pinch-to-zoom through.
  - `ExtraKeysDrawerView` & `QuickKeyEncoder`: Compact keyboard accessory bar with sticky `Ctrl`/`Alt` xterm CSI modifier encoding, expandable 4-column symbol/modifier/function-key grid (`⊞`), and searchable shell snippets drawer (`{}`) pre-seeded with `fm`, `git status`, `tmux attach || tmux`, and `/compact`.
  - `URLConfirmationSheet` & `URLConfirmationPayload`: Reconstructs multi-line wrapped `http`/`https` URLs for explicit **Open in Browser**, **Copy Link**, or **Cancel** confirmation.

### Running UI Package Tests

Requires macOS with Xcode 16+ and an available iOS 17+ Simulator (also run automatically by `.github/workflows/ui-package-ci.yml`):

```bash
cd Packages/PocketshellUI
xcodebuild test -scheme PocketshellUI -destination "platform=iOS Simulator,name=<iPhone Simulator>"
```

## Repository Layout

- `Packages/PocketshellCore/` — Core Swift 6 package (`Models`, `Protocols`, `SSH`, `Terminal`) and `PocketshellCoreTests`.
- `Packages/PocketshellUI/` — Swift 6 UI package (`Theme`, `Screens`, `Controls`, `Models`) and `PocketshellUITests`.
- `App/` — SwiftUI app shell (`PocketshellApp.swift`, `AppShellView.swift`) and `Info.plist`.
- `project.yml` — XcodeGen project definition generating `Pocketshell.xcodeproj`.
- `scripts/build-unsigned-ipa.sh` — Builds unsigned `Release-iphoneos` `Pocketshell.app` and zips `Payload/Pocketshell.app` into `build/Pocketshell.ipa`.
- `.github/workflows/ios-ci.yml` — GitHub Actions `macos-15` CI workflow (unit tests, simulator build, and unsigned `.ipa` artifact).
- `.github/workflows/ui-package-ci.yml` — GitHub Actions `macos-15` CI workflow running `PocketshellUI` tests on iOS Simulator.

## Build, Test & Package (macOS)

Requires macOS 15+, Xcode 16+, and [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`).

Generate the Xcode project:

```bash
xcodegen generate
```

Run `PocketshellCore` unit tests on an available iPhone iOS Simulator (list IDs with `xcrun simctl list devices available`):

```bash
cd Packages/PocketshellCore
xcodebuild test \
  -scheme PocketshellCore \
  -destination "platform=iOS Simulator,id=<SIM_ID>" \
  -skipPackagePluginValidation
```

Build the unsigned `.ipa` for LiveContainer + SideStore:

```bash
bash scripts/build-unsigned-ipa.sh
```

The packaged archive is written to `build/Pocketshell.ipa`. The `iOS CI` workflow in `.github/workflows/ios-ci.yml` also builds and uploads this file as the `Pocketshell-unsigned-ipa` artifact on pushes to `main` and pull requests.
