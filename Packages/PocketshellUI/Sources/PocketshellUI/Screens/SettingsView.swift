import SwiftUI
import UIKit

/// Grouped obsidian preferences screen covering Terminal Font & Size, Radial Control Dial,
/// 1-Finger Hold-on-Screen Zones & Arrow Trackpad, Voice Control (Apple Speech / Whisper API),
/// SFTP Image Upload, and Connection resilience.
public struct SettingsView: View {
    @Binding private var settings: PocketshellSettingsModel
    private let hasSavedWhisperAPIKey: Bool
    private let onSaveWhisperAPIKey: ((String) -> Void)?
    private let onClearWhisperAPIKey: (() -> Void)?
    private let onDone: (() -> Void)?

    @State private var whisperAPIKeyDraft: String = ""
    @State private var didSaveAPIKey = false

    public init(
        settings: Binding<PocketshellSettingsModel>,
        hasSavedWhisperAPIKey: Bool = false,
        onSaveWhisperAPIKey: ((String) -> Void)? = nil,
        onClearWhisperAPIKey: (() -> Void)? = nil,
        onDone: (() -> Void)? = nil
    ) {
        self._settings = settings
        self.hasSavedWhisperAPIKey = hasSavedWhisperAPIKey
        self.onSaveWhisperAPIKey = onSaveWhisperAPIKey
        self.onClearWhisperAPIKey = onClearWhisperAPIKey
        self.onDone = onDone
    }

    public var body: some View {
        NavigationStack {
            Form {
                terminalSection
                radialDialSection
                trackpadSection
                voiceSection
                imageUploadSection
                connectionSection
                versionFooter
            }
            .scrollContentBackground(.hidden)
            .background(ObsidianTheme.background)
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if let onDone {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done", action: onDone)
                            .fontWeight(.semibold)
                            .foregroundStyle(ObsidianTheme.mintAccent)
                    }
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    // MARK: - Terminal Section

    private var terminalSection: some View {
        Section {
            Picker("Terminal Font", selection: $settings.terminalFont) {
                ForEach(TerminalFontOption.allCases) { option in
                    Text(option.displayName).tag(option)
                }
            }
            .foregroundStyle(ObsidianTheme.textPrimary)
            .tint(ObsidianTheme.mintAccent)
            .listRowBackground(ObsidianTheme.surface)

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Font Size")
                        .font(ObsidianTheme.bodyFont)
                        .foregroundStyle(ObsidianTheme.textPrimary)

                    Spacer()

                    Text("\(Int(settings.fontSize)) pt")
                        .font(ObsidianTheme.monoCodeFont)
                        .foregroundStyle(ObsidianTheme.mintAccent)
                }

                Slider(value: $settings.fontSize, in: 10...24, step: 1)
                    .tint(ObsidianTheme.mintAccent)

                Text("dev@workstation:~$ \u{E0A0} main · git status")
                    .font(previewFont)
                    .foregroundStyle(ObsidianTheme.textPrimary)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
                    .obsidianCard(cornerRadius: 10, fill: ObsidianTheme.background)
            }
            .padding(.vertical, 4)
            .listRowBackground(ObsidianTheme.surface)

            Picker("Default Theme", selection: $settings.defaultThemeID) {
                ForEach(TerminalThemePreset.allPresets) { preset in
                    Text(preset.name).tag(preset.id)
                }
            }
            .foregroundStyle(ObsidianTheme.textPrimary)
            .tint(ObsidianTheme.mintAccent)
            .listRowBackground(ObsidianTheme.surface)

            Toggle("Haptic Feedback", isOn: $settings.hapticsEnabled)
                .foregroundStyle(ObsidianTheme.textPrimary)
                .tint(ObsidianTheme.mintAccent)
                .listRowBackground(ObsidianTheme.surface)
        } header: {
            sectionHeader("TERMINAL")
        }
    }

    private var previewFont: Font {
        if let postScriptName = settings.terminalFont.postScriptName,
           UIFont(name: postScriptName, size: CGFloat(settings.fontSize)) != nil {
            return .custom(postScriptName, size: settings.fontSize)
        }
        return .system(size: settings.fontSize, design: .monospaced)
    }

    // MARK: - Radial Control Dial Section

    private var radialDialSection: some View {
        Section {
            Picker("Custom Dial Tile", selection: $settings.dialCustomSlot) {
                ForEach(CommandDialCustomSlot.allCases) { slot in
                    Text(slot.displayName).tag(slot)
                }
            }
            .foregroundStyle(ObsidianTheme.textPrimary)
            .tint(ObsidianTheme.mintAccent)
            .listRowBackground(ObsidianTheme.surface)
        } header: {
            sectionHeader("RADIAL CONTROL DIAL")
        } footer: {
            Text("Choose which action appears in the customizable slot of the bottom-right ⌘ dial (Tmux, Snippets, Paste, Arrow Pad, or Clear).")
                .font(ObsidianTheme.captionFont)
                .foregroundStyle(ObsidianTheme.textMuted)
        }
    }

    // MARK: - Hold-on-Screen Zones & Arrows Section

    private var trackpadSection: some View {
        let holdBinding = Binding<Double>(
            get: { Double(settings.trackpadHoldMilliseconds) },
            set: { settings.trackpadHoldMilliseconds = Int($0.rounded()) }
        )

        return Section {
            Toggle("1-Finger Hold Arrow Trackpad", isOn: $settings.holdArrowEnabled)
                .foregroundStyle(ObsidianTheme.textPrimary)
                .tint(ObsidianTheme.mintAccent)
                .listRowBackground(ObsidianTheme.surface)

            Picker("Hold-on-Screen Zone", selection: $settings.holdArrowZone) {
                ForEach(HoldArrowZone.allCases) { zone in
                    Text(zone.displayName).tag(zone)
                }
            }
            .foregroundStyle(ObsidianTheme.textPrimary)
            .tint(ObsidianTheme.mintAccent)
            .disabled(!settings.holdArrowEnabled)
            .listRowBackground(ObsidianTheme.surface)

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Hold Activation Delay")
                        .font(ObsidianTheme.bodyFont)
                        .foregroundStyle(ObsidianTheme.textPrimary)

                    Spacer()

                    Text("\(settings.trackpadHoldMilliseconds) ms")
                        .font(ObsidianTheme.monoCodeFont)
                        .foregroundStyle(ObsidianTheme.mintAccent)
                }

                Slider(value: holdBinding, in: 120...600, step: 10)
                    .tint(ObsidianTheme.mintAccent)
            }
            .padding(.vertical, 4)
            .listRowBackground(ObsidianTheme.surface)

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Drag Sensitivity")
                        .font(ObsidianTheme.bodyFont)
                        .foregroundStyle(ObsidianTheme.textPrimary)

                    Spacer()

                    Text("\(Int(settings.trackpadStepPoints)) pt / step")
                        .font(ObsidianTheme.monoCodeFont)
                        .foregroundStyle(ObsidianTheme.mintAccent)
                }

                Slider(value: $settings.trackpadStepPoints, in: 12...60, step: 2)
                    .tint(ObsidianTheme.mintAccent)
            }
            .padding(.vertical, 4)
            .listRowBackground(ObsidianTheme.surface)
        } header: {
            sectionHeader("HOLD-ON-SCREEN ZONES & ARROWS")
        } footer: {
            Text("Hold inside the Arrow zone to drag ↑ ↓ ← → arrow keys; hold outside it anywhere on the terminal to select text inline with native iOS drag handles and Copy.")
                .font(ObsidianTheme.captionFont)
                .foregroundStyle(ObsidianTheme.textMuted)
        }
    }

    // MARK: - Voice Control Section

    private var voiceSection: some View {
        Section {
            Picker("Voice Engine", selection: $settings.voiceEngine) {
                ForEach(VoiceEngineOption.allCases) { engine in
                    Text(engine.displayName).tag(engine)
                }
            }
            .foregroundStyle(ObsidianTheme.textPrimary)
            .tint(ObsidianTheme.mintAccent)
            .listRowBackground(ObsidianTheme.surface)

            if settings.voiceEngine == .whisperAPI {
                VStack(alignment: .leading, spacing: 5) {
                    Text("Whisper Endpoint URL")
                        .font(ObsidianTheme.captionFont)
                        .foregroundStyle(ObsidianTheme.textSecondary)

                    TextField(
                        PocketshellSettingsModel.defaultWhisperEndpointURL,
                        text: $settings.whisperEndpointURL
                    )
                    .font(ObsidianTheme.monoCodeFont)
                    .foregroundStyle(ObsidianTheme.textPrimary)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                }
                .padding(.vertical, 2)
                .listRowBackground(ObsidianTheme.surface)

                VStack(alignment: .leading, spacing: 5) {
                    Text("Model Name")
                        .font(ObsidianTheme.captionFont)
                        .foregroundStyle(ObsidianTheme.textSecondary)

                    TextField(
                        PocketshellSettingsModel.defaultWhisperModel,
                        text: $settings.whisperModel
                    )
                    .font(ObsidianTheme.monoCodeFont)
                    .foregroundStyle(ObsidianTheme.textPrimary)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                }
                .padding(.vertical, 2)
                .listRowBackground(ObsidianTheme.surface)

                if onSaveWhisperAPIKey != nil || onClearWhisperAPIKey != nil {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("API Key (Optional · Keychain)")
                                .font(ObsidianTheme.captionFont)
                                .foregroundStyle(ObsidianTheme.textSecondary)

                            Spacer()

                            if hasSavedWhisperAPIKey {
                                Text("Saved")
                                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                    .foregroundStyle(ObsidianTheme.mintAccent)
                            }
                        }

                        SecureField(
                            hasSavedWhisperAPIKey
                                ? "Enter new key to replace saved key"
                                : "Optional for local faster-whisper",
                            text: $whisperAPIKeyDraft
                        )
                        .font(ObsidianTheme.monoCodeFont)
                        .foregroundStyle(ObsidianTheme.textPrimary)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()

                        HStack(spacing: 10) {
                            let trimmedKey = whisperAPIKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                            Button {
                                guard !trimmedKey.isEmpty else { return }
                                onSaveWhisperAPIKey?(trimmedKey)
                                whisperAPIKeyDraft = ""
                                didSaveAPIKey = true
                            } label: {
                                Text(didSaveAPIKey ? "Saved to Keychain" : "Save Key")
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(trimmedKey.isEmpty ? ObsidianTheme.textMuted : ObsidianTheme.background)
                                    .padding(.horizontal, 12)
                                    .frame(height: 32)
                                    .background(
                                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                                            .fill(trimmedKey.isEmpty ? ObsidianTheme.elevatedSurface : ObsidianTheme.mintAccent)
                                    )
                            }
                            .buttonStyle(.plain)
                            .disabled(trimmedKey.isEmpty)

                            if hasSavedWhisperAPIKey, let onClearWhisperAPIKey {
                                Button("Clear Saved Key") {
                                    onClearWhisperAPIKey()
                                    didSaveAPIKey = false
                                }
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(ObsidianTheme.coralAccent)
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    .padding(.vertical, 4)
                    .listRowBackground(ObsidianTheme.surface)
                }
            }

            VStack(alignment: .leading, spacing: 5) {
                Text("Custom Developer Vocabulary (Comma-Separated)")
                    .font(ObsidianTheme.captionFont)
                    .foregroundStyle(ObsidianTheme.textSecondary)

                TextField(
                    "e.g. pocketshell, kubernetes, tailnet",
                    text: $settings.voiceCustomVocabulary
                )
                .font(ObsidianTheme.monoCodeFont)
                .foregroundStyle(ObsidianTheme.textPrimary)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            }
            .padding(.vertical, 2)
            .listRowBackground(ObsidianTheme.surface)

            Toggle("Auto-Enter After Dictation", isOn: $settings.voiceAutoEnter)
                .foregroundStyle(ObsidianTheme.textPrimary)
                .tint(ObsidianTheme.mintAccent)
                .listRowBackground(ObsidianTheme.surface)

            Toggle("Auto-Send After Pause Delay", isOn: $settings.voiceAutoSendAfterPause)
                .foregroundStyle(ObsidianTheme.textPrimary)
                .tint(ObsidianTheme.mintAccent)
                .listRowBackground(ObsidianTheme.surface)

            if settings.voiceAutoSendAfterPause {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("Pause Delay Before Auto-Send")
                            .font(ObsidianTheme.bodyFont)
                            .foregroundStyle(ObsidianTheme.textPrimary)

                        Spacer()

                        Text(String(format: "%.1f s", settings.voiceAutoSendDelaySeconds))
                            .font(ObsidianTheme.monoCodeFont)
                            .foregroundStyle(ObsidianTheme.mintAccent)
                    }

                    Slider(value: $settings.voiceAutoSendDelaySeconds, in: 1.0...8.0, step: 0.5)
                        .tint(ObsidianTheme.mintAccent)
                }
                .padding(.vertical, 4)
                .listRowBackground(ObsidianTheme.surface)
            }
        } header: {
            sectionHeader("VOICE CONTROL")
        } footer: {
            Text("Apple On-Device uses SpeechAnalyzer on iOS 26+ (SFSpeechRecognizer on iOS 17–18). Whisper API works with Groq, OpenAI, or self-hosted faster-whisper endpoints.")
                .font(ObsidianTheme.captionFont)
                .foregroundStyle(ObsidianTheme.textMuted)
        }
    }

    // MARK: - Image Upload Section

    private var imageUploadSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("JPEG Compression Quality")
                        .font(ObsidianTheme.bodyFont)
                        .foregroundStyle(ObsidianTheme.textPrimary)

                    Spacer()

                    Text("\(Int((settings.jpegQuality * 100).rounded()))%")
                        .font(ObsidianTheme.monoCodeFont)
                        .foregroundStyle(ObsidianTheme.mintAccent)
                }

                Slider(value: $settings.jpegQuality, in: 0.40...1.0, step: 0.05)
                    .tint(ObsidianTheme.mintAccent)
            }
            .padding(.vertical, 4)
            .listRowBackground(ObsidianTheme.surface)

            Picker("Max Image Dimension", selection: $settings.maxImageDimensionPx) {
                ForEach(PocketshellSettingsModel.supportedImageDimensions, id: \.self) { dimension in
                    Text("\(dimension) px").tag(dimension)
                }
            }
            .foregroundStyle(ObsidianTheme.textPrimary)
            .tint(ObsidianTheme.mintAccent)
            .listRowBackground(ObsidianTheme.surface)
        } header: {
            sectionHeader("IMAGE UPLOAD (SFTP)")
        }
    }

    // MARK: - Connection Section

    private var connectionSection: some View {
        Section {
            Toggle("Auto-Reconnect on Foreground", isOn: $settings.autoReconnect)
                .foregroundStyle(ObsidianTheme.textPrimary)
                .tint(ObsidianTheme.mintAccent)
                .listRowBackground(ObsidianTheme.surface)
        } header: {
            sectionHeader("CONNECTION")
        } footer: {
            Text("Automatically re-establishes dropped SSH sessions when returning from iOS backgrounding.")
                .font(ObsidianTheme.captionFont)
                .foregroundStyle(ObsidianTheme.textMuted)
        }
    }

    private func sectionHeader(_ text: String) -> some View {
        Text(text)
            .font(ObsidianTheme.sectionHeaderFont)
            .foregroundStyle(ObsidianTheme.textSecondary)
            .tracking(0.8)
    }

    // MARK: - Version Footer

    private var versionFooter: some View {
        Section {
            Text(AppVersionInfo.currentDisplayString())
                .font(ObsidianTheme.captionFont)
                .foregroundStyle(ObsidianTheme.textSecondary)
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(.vertical, 8)
                .listRowBackground(Color.clear)
                .accessibilityIdentifier("settings.versionFooter")
        }
    }
}
