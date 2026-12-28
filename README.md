# Pocketshell

Open-source iOS 17+ SSH terminal app built for **one-handed mobile workflows** with Swift 6, SwiftUI, [SwiftTerm](https://github.com/migueldeicaza/SwiftTerm), and [Citadel](https://github.com/orlandos-nl/Citadel). Packaged as an unsigned `Pocketshell.ipa` via GitHub Actions for easy sideloading with **LiveContainer** and **SideStore**.

## Highlights

- **Bundled Nerd Font (`JetBrainsMono Nerd Font Mono`)**: Renders Powerline prompts, Git branch glyphs, Devicons, and TUI indicators out of the box (with instant switching to `SF Mono` in Settings and bidirectional pinch-to-zoom font sizing).
- **Pause-Safe Voice Dictation + Whisper API**:
  - **Apple On-Device**: Uses Apple's native `SpeechAnalyzer` on iOS 26+ with automatic `SFSpeechRecognizer` fallback on iOS 17–18, enriched with curated + user-editable developer vocabulary (`contextualStrings`).
  - **OpenAI-Compatible Whisper API**: Plug in **Groq Whisper** (`whisper-large-v3-turbo`), **OpenAI**, or any self-hosted **`faster-whisper`** server over Tailscale/LAN (API key stored securely in iOS Keychain, optional for local servers).
  - **Pause-Safe Multi-Segment Accumulation**: Pausing mid-sentence never wipes prior text; a bounded scrollable transcript pill keeps long prompts readable, you can scroll the terminal unobstructed while speaking, and optional **Auto-Send After Pause Delay** (OFF by default) supports hands-free prompting.
- **Customizable 1-Finger Controls & Copy Screen Sheet**:
  - **Configurable Hold-on-Screen Zones**: Choose where a 1-finger hold triggers the directional **Arrow Trackpad** (`↑ ↓ ← →`) vs the native iOS selectable **Copy Screen Sheet** (e.g., *Right Half Arrows / Left Copy*, *Left Half Arrows / Right Copy*, *Top/Bottom*, *Full Screen Arrows*, or *Off / Full Screen Copy*).
  - **Native Copy Screen Sheet**: 1-finger selectable `UITextView` over unwrapped visible screen or recent scrollback with 1-tap **Copy Visible** and **Copy All** — works reliably even inside mouse-reporting TUIs (`tmux`, `herdr`, `agy`).
  - **Customizable Radial `⌘` Control Dial**: Swap the customizable tile slot between **Copy Screen** (default), **Select Mode**, **Arrow Pad**, **Tmux**, and **Snippets**, alongside `Voice`, `Input` (`Image` / `Paste` / `Snippets`), `Common keys`, and synced 1-tap `Keyboard` toggle.
- **Multi-Line TUI & OSC 8 Wrapped URL Detector**:
  - Reconstructs `http://` / `https://` links wrapped across 2–4 rows — including indented lists, box-bordered panes, and wide prose-margin TUI wraps (`agy`, `herdr`, `tmux`) — while respecting split-pane borders (`│`) and always confirming in `URLConfirmationSheet` before opening Safari.
- **1-Tap SFTP Image Upload**:
  - Select up to 10 photos from Photo Library, snap from Camera, or paste from Clipboard. Converts to EXIF-preserving upright JPEG (stripping GPS/IPTC), streams over active SFTP with live progress, applies optional Windows-to-WSL2 path rewrites, POSIX-escapes all paths, and injects them directly into the initiating tab's PTY.
- **Multi-Session Tabs, Keychain Ed25519 & TOFU Security**:
  - Concurrent SSH tabs with unread output dots, foreground auto-reconnect, on-device Ed25519 key generation with 1-tap OpenSSH public key copy, PEM/OpenSSH key import, password auth, Trust-On-First-Use (TOFU) `known_hosts` verification, and LiveContainer-compatible `kSecClassGenericPassword` Keychain storage (no custom entitlements required).

## System Architecture

The three Swift 6 packages stay strictly decoupled with zero circular dependencies; `App/` acts as the composition root:

```mermaid
flowchart TD
    App["App/ (Composition Root)\nPocketshellWorkspaceStore · AppShellView · Adapters"]

    Core["Packages/PocketshellCore\nCitadelSSHClient · KeychainHostStore · KnownHostsStore\nSwiftTermHostView · TerminalScrollEngine · WrappedURLDetector"]
    UI["Packages/PocketshellUI\nObsidianTheme · HostsListView · HostEditorView · SettingsView\nTerminalWorkspaceView · CommandDial · HoldArrowTrackpad · CopySheet"]
    VoiceMedia["Packages/PocketshellVoiceMedia\nVoiceSessionStateMachine · AppleSpeechVoiceEngine · WhisperAPIVoiceEngine\nVoiceCapsuleView · EXIFPreservingJPEGConverter · MediaUploadCoordinator"]

    App --> Core
    App --> UI
    App --> VoiceMedia

    subgraph TerminalPipeline["SSH / SFTP / PTY Pipeline"]
        SSH["Citadel SSH + SFTP Channel"]
        PTY["SwiftTerm VT100 / xterm-256color\nJetBrainsMono Nerd Font Mono"]
        URL["WrappedURLDetector\n(Soft-Wrap · TUI Prose Wrap · OSC 8)"]
    end

    subgraph VoicePipeline["Voice Dictation Pipeline"]
        Router["RoutingSpeechBackend"]
        Apple["Apple On-Device\nSpeechAnalyzer (iOS 26+) / SFSpeechRecognizer"]
        Whisper["OpenAI-Compatible Whisper API\n16 kHz WAV → /v1/audio/transcriptions"]
    end

    subgraph GesturePipeline["1-Finger Gesture Routing"]
        Zones["HoldArrowTrackpadOverlay\nConfigurable Arrow Zone vs Copy Zone"]
        Dial["Radial CommandDial\nCustomizable Tile Slot"]
        CopySheet["TerminalCopySheetView\nNative Selectable UITextView"]
    end

    Core --> SSH
    Core --> PTY
    Core --> URL
    VoiceMedia --> Router
    Router --> Apple
    Router --> Whisper
    UI --> Zones
    UI --> Dial
    UI --> CopySheet
```

### Repository Layout

- `App/` — SwiftUI app composition root (`PocketshellApp`, `AppShellView`, `PocketshellWorkspaceStore`, adapters, `Info.plist`, and bundled `Resources/Fonts/JetBrainsMonoNerdFontMono-Regular.ttf`).
- `Packages/PocketshellCore/` — SSH/SFTP (`Citadel`), Keychain host/secret store, TOFU `known_hosts`, `SwiftTerm` host & text extractor, scroll engine, and wrapped URL detector + `PocketshellCoreTests`.
- `Packages/PocketshellUI/` — Obsidian/mint SwiftUI screens, Radial `CommandDial`, configurable `HoldArrowTrackpadOverlay`, `TerminalCopySheetView`, `ExtraKeysDrawerView`, and `SettingsView` + `PocketshellUITests`.
- `Packages/PocketshellVoiceMedia/` — Pause-safe `VoiceSessionStateMachine`, `AppleSpeechVoiceEngine` (`SpeechAnalyzer` / `SFSpeechRecognizer`), `WhisperAPIVoiceEngine`, `RoutingSpeechBackend`, `VoiceCapsuleView`, EXIF-preserving JPEG converter, and SFTP `MediaUploadCoordinator` + `PocketshellVoiceMediaTests`.
- `Tests/PocketshellAppTests/` — App-level iOS Simulator integration tests verifying adapters, multi-tab routing, voice-to-PTY injection, SFTP upload + path rewrite, keyboard sync, bundled Nerd Font loading, and generic presets.
- `Licenses/` — Third-party font license (`JetBrainsMonoNerdFont-OFL.txt`).
- `project.yml` — XcodeGen specification generating `Pocketshell.xcodeproj` (Swift 6.0, iOS 17.0+).
- `scripts/build-unsigned-ipa.sh` — Builds unsigned `Release-iphoneos` `Pocketshell.app` and packages `build/Pocketshell.ipa`.
- `.github/workflows/ios-ci.yml` — GitHub Actions `macos-15` workflow running all four test suites and uploading the unsigned `Pocketshell.ipa` artifact.

## Starter Example Presets

On first launch, Pocketshell seeds two editable placeholder profiles so you can see both Linux/macOS SSH and Windows OpenSSH + WSL2 SFTP path-rewrite setups:

- `dev-box (Linux SSH)` — `user@your-tailscale-host.ts.net:22`, startup command `tmux attach || tmux`, remote upload directory `~/.term-uploads`
- `workstation (Windows SSH)` — `user@your-workstation.ts.net:22`, remote upload directory `C:/Users/user/.term-uploads`, path rewrite `C:/Users/user/` → `/mnt/c/Users/user/`

Edit or delete them anytime from the Hosts home screen.

## Sideloading with LiveContainer + SideStore

1. Download the `Pocketshell-unsigned-ipa` artifact (`Pocketshell.ipa`) from the latest green **iOS CI** run in GitHub Actions (`.github/workflows/ios-ci.yml` supports `push`, `pull_request`, and manual **Run workflow**).
2. Transfer `Pocketshell.ipa` to your iPhone via AirDrop, iCloud Drive, or Files.
3. Import into **LiveContainer** (installed and refreshed via **SideStore**):
   - Open **LiveContainer** → tap **+** → choose `Pocketshell.ipa`. LiveContainer runs the unsigned bundle directly without using an extra Apple ID App ID slot.
   - Alternatively, sideload directly via **SideStore** or AltStore.
4. On first launch, add or edit a host, tap **Copy Public Key** to add Pocketshell's Ed25519 key to `~/.ssh/authorized_keys` on your server, and connect over Tailscale or LAN.

## Optional: OpenAI-Compatible Whisper API Setup

Open **Settings → Voice Control → Voice Engine** and choose **OpenAI-Compatible Whisper API**:

| Provider | Endpoint URL | Example Model | API Key |
| --- | --- | --- | --- |
| **Groq** (default, fast) | `https://api.groq.com/openai/v1/audio/transcriptions` | `whisper-large-v3-turbo` | Required (Keychain) |
| **OpenAI** | `https://api.openai.com/v1/audio/transcriptions` | `gpt-4o-mini-transcribe` or `whisper-1` | Required (Keychain) |
| **Self-hosted `faster-whisper`** | `http://your-host.ts.net:8000/v1/audio/transcriptions` | `Systran/faster-whisper-small` | Optional (leave blank) |

API keys are stored exclusively in iOS Keychain (`kSecClassGenericPassword`) and never written to `UserDefaults` or committed to source.

## Build, Test & Package (macOS / CI)

Requires macOS 15+, Xcode 16+, and [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`).

```bash
# Generate Pocketshell.xcodeproj
xcodegen generate

# Run all 3 package test suites + PocketshellAppTests on an iPhone iOS Simulator
(cd Packages/PocketshellCore && xcodebuild test -scheme PocketshellCore -destination "platform=iOS Simulator,id=<SIM_ID>" -skipPackagePluginValidation)
(cd Packages/PocketshellUI && xcodebuild test -scheme PocketshellUI -destination "platform=iOS Simulator,id=<SIM_ID>" -skipPackagePluginValidation)
(cd Packages/PocketshellVoiceMedia && xcodebuild test -scheme PocketshellVoiceMedia -destination "platform=iOS Simulator,id=<SIM_ID>" -skipPackagePluginValidation)
xcodebuild test -project Pocketshell.xcodeproj -scheme Pocketshell -destination "platform=iOS Simulator,id=<SIM_ID>" -skipPackagePluginValidation

# Build unsigned LiveContainer/SideStore IPA -> build/Pocketshell.ipa
bash scripts/build-unsigned-ipa.sh
```

## Acknowledgments & Licenses

- [SwiftTerm](https://github.com/migueldeicaza/SwiftTerm) — VT100/xterm terminal emulator for Swift
- [Citadel](https://github.com/orlandos-nl/Citadel) — SwiftNIO-based SSH & SFTP client
- [JetBrainsMono Nerd Font Mono](https://github.com/ryanoasis/nerd-fonts) — Licensed under the SIL Open Font License 1.1 (see [Licenses/JetBrainsMonoNerdFont-OFL.txt](Licenses/JetBrainsMonoNerdFont-OFL.txt))
