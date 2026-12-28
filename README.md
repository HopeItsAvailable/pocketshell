# Pocketshell

Personal sideloaded iOS 17+ SSH terminal app built with Swift 6, SwiftUI, [SwiftTerm](https://github.com/migueldeicaza/SwiftTerm), and [Citadel](https://github.com/orlandos-nl/Citadel), packaged as an unsigned `Pocketshell.ipa` for **LiveContainer + SideStore** (not intended for App Store distribution).

## Features

- **Connections Home & Host Management**:
  - Grouped obsidian/mint `HostsListView` with 1-tap connect, swipe/context-menu edit, duplicate, and delete, plus an active-sessions return pill when sessions stay running in the background.
  - `HostEditorView` wired to `KeychainHostStore` with Tailscale quick presets (`windows-20 WSL2 :2222`, `windows-20 WinSSH :22`, `macbook-20 :22`), on-device Ed25519 keypair generation with 1-tap OpenSSH public key copy, PEM/OpenSSH private key import, password auth, startup commands (such as `fm`), terminal theme swatches, and optional SFTP-to-PTY path rewrite rules (e.g. `C:/Users/HaMik/` → `/mnt/c/Users/HaMik/` or `~/.term-uploads/` → `/mnt/c/Users/HaMik/.term-uploads/`).
  - LiveContainer-compatible Keychain storage using standard `kSecClassGenericPassword` (no custom Keychain Access Group entitlement or App Extensions).
- **Hybrid Terminal Workspace & Multi-Session Tabs**:
  - Native `SwiftTerm` VT100/`xterm-256color` truecolor terminal with UTF-8, mouse reporting, 5,000-line scrollback, smooth single-finger vertical scrolling (normal scrollback plus mouse-wheel / alternate-screen arrow translation for `tmux`/`herdr`/`agy` without accidental drag-selection), a finger-friendly right-edge draggable scrollbar (`TerminalScrollbarOverlay`), and bidirectional pinch-to-zoom ↔ Settings font-size persistence.
  - Concurrent multi-session tabs (`SessionTabStripView` auto-hides when `<= 1` tab is open), per-tab unread output indicators, foreground auto-reconnect (`scenePhase == .active`), and queued Trust-On-First-Use (TOFU) `known_hosts` verification and mismatch alerts.
  - Floating bottom-right radial `CommandDialView` (`Voice`, `Tmux`, `Input` — Image/Paste/Snippets, `Common keys` — `Esc`/`Tab`/`Shift+Tab`/`Ctrl+C`/`Ctrl+D`/`Ctrl+Z`/`Enter`, `Keyboard`), press-and-hold `HoldArrowTrackpadOverlay` emitting ANSI arrow keys, collapsible `ExtraKeysDrawerView` (sole keyboard accessory bar, hiding SwiftTerm's built-in bar) with sticky `Ctrl`/`Alt` xterm CSI modifiers and searchable custom snippets, and `URLConfirmationSheet` for soft-wrapped, TUI-wrapped, and OSC 8 `http://`/`https://` links (never auto-opens Safari).
- **On-Device Voice Control**:
  - Offline `SFSpeechRecognizer` (`requiresOnDeviceRecognition = true`) + `AVAudioEngine` via `AppleSpeechVoiceEngine`, `VoiceSessionStateMachine`, `VoiceCapsuleView` (`✕` cancel, coral live waveform, `✓` insert without Enter, mint `↵` insert + Enter `\r`), and single-tap hands-free `VoicePushToTalkButton` (tap once to speak, then tap `✓`, `↵`, or `✕` to finish; auto-hides while `ExtraKeysDrawerView` is visible).
- **1-Tap SFTP Image Upload**:
  - `MediaIntakeSheet` (multi-photo Photo Library selection up to 10 images at once, Camera, and automatic Clipboard image detection) converts HEIC/PNG/JPEG to EXIF-preserving upright JPEG (stripping GPS/IPTC), streams over the active `CitadelSSHClient` SFTP channel with live single or batch progress (`Uploading 2 of 3`) and explicit coral error surfacing (`UploadProgressBanner`), applies optional Windows-to-WSL2 or tilde prefix rewrites (`RemotePathFormatter`), POSIX-escapes all uploaded remote paths separated by spaces with a trailing space, and injects them directly into the initiating tab's PTY.

## Architecture

The three Swift 6 packages remain strictly decoupled with no circular dependencies; `App/` acts as the composition root:

```
App/ (Pocketshell composition root)
 ├── PocketshellApp.swift, AppShellView.swift
 ├── Adapters/  (HostProfileAdapter, ThemeAdapter, SessionAndURLAdapters)
 ├── Services/  (AppPreferencesStore, HostKeyPromptCoordinator)
 ├── State/     (PocketshellWorkspaceStore, TerminalTabSession)
 └── Views/     (NewTabHostPickerSheet)
        │
        ├──▶ Packages/PocketshellCore       (Keychain, Citadel SSH/SFTP, SwiftTerm, TOFU, URL detector)
        ├──▶ Packages/PocketshellUI         (Obsidian theme, screens, CommandDial, ExtraKeys, ArrowTrackpad)
        └──▶ Packages/PocketshellVoiceMedia (Apple Speech voice control, EXIF JPEG converter, SFTP intake)
```

### Repository Layout

- `App/` — SwiftUI app composition root (`PocketshellApp`, `AppShellView`, adapters, workspace state, and `Info.plist` privacy usage descriptions).
- `Tests/PocketshellAppTests/` — App-level iOS Simulator integration tests verifying cross-package adapters, multi-tab routing, voice-to-PTY injection, SFTP upload + path rewrite + PTY injection, wrapped URL confirmation, and CommandDial/ExtraKeys/ArrowTrackpad encoding.
- `Packages/PocketshellCore/` — Core SSH/SFTP, Keychain, TOFU `known_hosts`, and `SwiftTerm` package + `PocketshellCoreTests`.
- `Packages/PocketshellUI/` — Obsidian/mint SwiftUI screens and interaction engines + `PocketshellUITests`.
- `Packages/PocketshellVoiceMedia/` — On-device voice dictation and EXIF-preserving SFTP image intake + `PocketshellVoiceMediaTests`.
- `project.yml` — XcodeGen definition generating `Pocketshell.xcodeproj` (Swift 6.0, iOS 17.0+, `Pocketshell` app + `PocketshellAppTests`).
- `scripts/build-unsigned-ipa.sh` — Builds unsigned `Release-iphoneos` `Pocketshell.app` and zips `Payload/Pocketshell.app` into `build/Pocketshell.ipa`.
- `.github/workflows/ios-ci.yml` — Unified `macos-15` GitHub Actions workflow (`push` to `main`, `pull_request`, and manual `workflow_dispatch`) running all three package test suites, `PocketshellAppTests`, iOS Simulator build, and unsigned `.ipa` packaging + artifact upload.

## Built-in Host Presets

Seeded automatically on first launch:

- `windows-20 (WSL2)` — `cisco@windows-20:2222`, startup command `fm`, remote upload directory `/home/cisco/.term-uploads`
- `windows-20 (WinSSH)` — `Cisco@windows-20:22`, remote upload directory `C:/Users/HaMik/.term-uploads`, path rewrite `C:/Users/HaMik/` → `/mnt/c/Users/HaMik/`
- `macbook-20` — `cisco@macbook-20:22`, remote upload directory `~/.term-uploads`

## Build, Test & Package (macOS / CI)

Requires macOS 15+, Xcode 16+, and [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`).

```bash
# Generate Pocketshell.xcodeproj
xcodegen generate

# Run package & app integration tests on an available iPhone iOS Simulator
(cd Packages/PocketshellCore && xcodebuild test -scheme PocketshellCore -destination "platform=iOS Simulator,id=<SIM_ID>" -skipPackagePluginValidation)
(cd Packages/PocketshellUI && xcodebuild test -scheme PocketshellUI -destination "platform=iOS Simulator,id=<SIM_ID>" -skipPackagePluginValidation)
(cd Packages/PocketshellVoiceMedia && xcodebuild test -scheme PocketshellVoiceMedia -destination "platform=iOS Simulator,id=<SIM_ID>" -skipPackagePluginValidation)
xcodebuild test -project Pocketshell.xcodeproj -scheme Pocketshell -destination "platform=iOS Simulator,id=<SIM_ID>" -skipPackagePluginValidation

# Build unsigned LiveContainer/SideStore IPA -> build/Pocketshell.ipa
bash scripts/build-unsigned-ipa.sh
```

## Sideloading with LiveContainer + SideStore

1. Download the `Pocketshell-unsigned-ipa` artifact (`Pocketshell.ipa`) from the latest green **iOS CI** workflow run in GitHub Actions (`.github/workflows/ios-ci.yml`, which can also be triggered manually via **Run workflow**).
2. Transfer `Pocketshell.ipa` to your iPhone (Files / iCloud Drive / AirDrop).
3. Install in **LiveContainer** (installed and refreshed via **SideStore**):
   - Open **LiveContainer** → tap **+** → select `Pocketshell.ipa` to import the unsigned bundle directly without consuming an additional Apple ID App ID slot.
   - Or sideload directly through **SideStore** if preferred.
4. On first launch, tap a saved host (or add one in **+**), copy its generated Ed25519 public key into `~/.ssh/authorized_keys` on your target host, and connect over Tailscale or LAN.
