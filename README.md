# Pocketshell

Personal sideloaded iOS SSH terminal app (Swift 6 + SwiftUI, SwiftTerm, Citadel SSH2/SFTP, on-device Apple Speech voice control, 1-tap SFTP image upload, touch-and-hold arrow trackpad, unsigned LiveContainer `.ipa`).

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
