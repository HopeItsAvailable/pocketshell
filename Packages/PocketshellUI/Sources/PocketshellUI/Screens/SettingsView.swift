import SwiftUI

/// Grouped obsidian preferences screen covering Terminal, Hold-Screen Arrow Trackpad,
/// Voice Control, SFTP Image Upload, and Connection resilience.
public struct SettingsView: View {
    @Binding private var settings: PocketshellSettingsModel
    private let onDone: (() -> Void)?

    public init(
        settings: Binding<PocketshellSettingsModel>,
        onDone: (() -> Void)? = nil
    ) {
        self._settings = settings
        self.onDone = onDone
    }

    public var body: some View {
        NavigationStack {
            Form {
                terminalSection
                trackpadSection
                voiceSection
                imageUploadSection
                connectionSection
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

                Text("cisco@windows-20:~$ fm --status")
                    .font(.system(size: settings.fontSize, design: .monospaced))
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

    // MARK: - Hold-Screen Arrow Trackpad Section

    private var trackpadSection: some View {
        let holdBinding = Binding<Double>(
            get: { Double(settings.trackpadHoldMilliseconds) },
            set: { settings.trackpadHoldMilliseconds = Int($0.rounded()) }
        )

        return Section {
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
            sectionHeader("HOLD-SCREEN ARROW TRACKPAD")
        } footer: {
            Text("Press and hold anywhere on the terminal to drag ↑ ↓ ← → arrow keys. Lower step distance emits arrows faster.")
                .font(ObsidianTheme.captionFont)
                .foregroundStyle(ObsidianTheme.textMuted)
        }
    }

    // MARK: - Voice Control Section

    private var voiceSection: some View {
        Section {
            Toggle("Auto-Enter After Dictation", isOn: $settings.voiceAutoEnter)
                .foregroundStyle(ObsidianTheme.textPrimary)
                .tint(ObsidianTheme.mintAccent)
                .listRowBackground(ObsidianTheme.surface)
        } header: {
            sectionHeader("VOICE CONTROL")
        } footer: {
            Text("When enabled, finishing dictation automatically appends Enter (\\r) after inserting the transcript.")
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
}
