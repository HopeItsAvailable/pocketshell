import SwiftUI
import UIKit

/// Dark obsidian host configuration sheet for creating or editing SSH host profiles.
///
/// Includes quick-fill starter presets (`dev-box Linux :22`, `workstation WSL2 :2222`,
/// `workstation WinSSH :22`), Ed25519 public key display with 1-tap Copy, startup command,
/// remote SFTP upload directory, optional SFTP-to-PTY path rewrite prefixes, and a 5-dot theme
/// swatch selector.
public struct HostEditorView: View {
    public let isEditing: Bool
    public let onGenerateEd25519Key: (() -> String)?
    public let onSave: (HostDraft) -> Void
    public let onCancel: () -> Void

    @State private var draft: HostDraft
    @State private var didCopyPublicKey = false

    public init(
        initialDraft: HostDraft = HostDraft(),
        isEditing: Bool = false,
        onGenerateEd25519Key: (() -> String)? = nil,
        onSave: @escaping (HostDraft) -> Void,
        onCancel: @escaping () -> Void
    ) {
        self._draft = State(initialValue: initialDraft)
        self.isEditing = isEditing
        self.onGenerateEd25519Key = onGenerateEd25519Key
        self.onSave = onSave
        self.onCancel = onCancel
    }

    public var body: some View {
        NavigationStack {
            Form {
                presetsSection
                connectionSection
                authenticationSection
                sessionAndSFTPSection
                themeSection

                if let error = draft.validationError {
                    Section {
                        Label(error, systemImage: "exclamationmark.triangle.fill")
                            .font(ObsidianTheme.captionFont)
                            .foregroundStyle(ObsidianTheme.amberAccent)
                    }
                    .listRowBackground(ObsidianTheme.surface)
                }
            }
            .scrollContentBackground(.hidden)
            .background(ObsidianTheme.background)
            .navigationTitle(isEditing ? "Edit Host" : "Add Host")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", action: onCancel)
                        .foregroundStyle(ObsidianTheme.textSecondary)
                }

                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        onSave(draft)
                    }
                    .fontWeight(.semibold)
                    .foregroundStyle(draft.isValid ? ObsidianTheme.mintAccent : ObsidianTheme.textMuted)
                    .disabled(!draft.isValid)
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    // MARK: - Quick Presets

    private var presetsSection: some View {
        Section {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(HostPreset.allCases) { preset in
                        Button {
                            applyPreset(preset)
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "bolt.fill")
                                    .font(.system(size: 11, weight: .bold))
                                    .foregroundStyle(ObsidianTheme.mintAccent)

                                Text(preset.title)
                                    .font(.system(size: 13, weight: .semibold, design: .monospaced))
                                    .foregroundStyle(ObsidianTheme.textPrimary)
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .obsidianCard(cornerRadius: 10, fill: ObsidianTheme.elevatedSurface)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.vertical, 2)
            }
            .listRowInsets(EdgeInsets(top: 10, leading: 14, bottom: 10, trailing: 14))
            .listRowBackground(ObsidianTheme.surface)
        } header: {
            sectionHeader("QUICK PRESETS")
        }
    }

    // MARK: - Connection Section

    private var connectionSection: some View {
        Section {
            labeledTextField("Display Name", placeholder: "dev-box (Linux SSH)", text: $draft.name)
            labeledTextField(
                "Hostname / Tailscale",
                placeholder: "your-tailscale-host.ts.net",
                text: $draft.hostname,
                monospaced: true
            )

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Port")
                        .font(ObsidianTheme.captionFont)
                        .foregroundStyle(ObsidianTheme.textSecondary)

                    Spacer()

                    HStack(spacing: 6) {
                        portQuickChip(2222)
                        portQuickChip(22)
                    }
                }

                TextField("2222", text: $draft.portText)
                    .keyboardType(.numberPad)
                    .font(ObsidianTheme.monoCodeFont)
                    .foregroundStyle(ObsidianTheme.textPrimary)
            }
            .padding(.vertical, 2)
            .listRowBackground(ObsidianTheme.surface)

            labeledTextField("Username", placeholder: "user", text: $draft.username, monospaced: true)
        } header: {
            sectionHeader("CONNECTION")
        }
    }

    private func portQuickChip(_ port: Int) -> some View {
        let isSelected = draft.resolvedPort == port
        return Button {
            draft.portText = String(port)
        } label: {
            Text(":\(port)")
                .font(.system(size: 12, weight: .semibold, design: .monospaced))
                .foregroundStyle(isSelected ? ObsidianTheme.background : ObsidianTheme.textSecondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(
                    Capsule(style: .continuous)
                        .fill(isSelected ? ObsidianTheme.mintAccent : ObsidianTheme.elevatedSurface)
                )
                .overlay(
                    Capsule(style: .continuous)
                        .strokeBorder(isSelected ? ObsidianTheme.mintAccent : ObsidianTheme.border, lineWidth: 1)
                )
        }
        .buttonStyle(.plain)
    }

    // MARK: - Authentication Section

    private var authenticationSection: some View {
        Section {
            Picker("Auth Method", selection: $draft.authKind) {
                ForEach(HostAuthKind.allCases) { kind in
                    Text(kind.displayName).tag(kind)
                }
            }
            .foregroundStyle(ObsidianTheme.textPrimary)
            .tint(ObsidianTheme.mintAccent)
            .listRowBackground(ObsidianTheme.surface)

            switch draft.authKind {
            case .generatedEd25519:
                ed25519KeyBlock
                    .listRowBackground(ObsidianTheme.surface)

            case .importedKey:
                VStack(alignment: .leading, spacing: 6) {
                    Text("Private Key (OpenSSH / PEM)")
                        .font(ObsidianTheme.captionFont)
                        .foregroundStyle(ObsidianTheme.textSecondary)

                    TextEditor(text: $draft.importedPrivateKey)
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(ObsidianTheme.textPrimary)
                        .scrollContentBackground(.hidden)
                        .frame(minHeight: 110)
                        .padding(8)
                        .obsidianCard(cornerRadius: 10, fill: ObsidianTheme.background)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()

                    if draft.preservesSavedCredentialWhenBlank {
                        Text("Leave blank to keep saved key.")
                            .font(ObsidianTheme.captionFont)
                            .foregroundStyle(ObsidianTheme.textMuted)
                    }
                }
                .padding(.vertical, 4)
                .listRowBackground(ObsidianTheme.surface)

            case .password:
                VStack(alignment: .leading, spacing: 6) {
                    Text("SSH Password")
                        .font(ObsidianTheme.captionFont)
                        .foregroundStyle(ObsidianTheme.textSecondary)

                    SecureField(
                        draft.preservesSavedCredentialWhenBlank
                            ? "Leave blank to keep saved password"
                            : "Enter password",
                        text: $draft.password
                    )
                    .font(ObsidianTheme.bodyFont)
                    .foregroundStyle(ObsidianTheme.textPrimary)

                    if draft.preservesSavedCredentialWhenBlank {
                        Text("Leave blank to keep saved password.")
                            .font(ObsidianTheme.captionFont)
                            .foregroundStyle(ObsidianTheme.textMuted)
                    }
                }
                .padding(.vertical, 2)
                .listRowBackground(ObsidianTheme.surface)
            }
        } header: {
            sectionHeader("AUTHENTICATION")
        }
    }

    private var ed25519KeyBlock: some View {
        let trimmedKey = draft.publicKey.trimmingCharacters(in: .whitespacesAndNewlines)

        return VStack(alignment: .leading, spacing: 10) {
            Text("Ed25519 Public Key (~/.ssh/authorized_keys)")
                .font(ObsidianTheme.captionFont)
                .foregroundStyle(ObsidianTheme.textSecondary)

            Text(trimmedKey.isEmpty ? "Keypair will be generated in Keychain on save." : trimmedKey)
                .font(.system(size: 12, design: .monospaced))
                .foregroundStyle(trimmedKey.isEmpty ? ObsidianTheme.textMuted : ObsidianTheme.mintAccent)
                .lineLimit(3)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
                .obsidianCard(cornerRadius: 10, fill: ObsidianTheme.background)

            HStack(spacing: 10) {
                Button {
                    guard !trimmedKey.isEmpty else { return }
                    UIPasteboard.general.string = trimmedKey
                    withAnimation(.easeOut(duration: 0.16)) {
                        didCopyPublicKey = true
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: didCopyPublicKey ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 12, weight: .semibold))
                        Text(didCopyPublicKey ? "Copied Public Key" : "Copy Public Key")
                            .font(.system(size: 13, weight: .semibold))
                    }
                    .foregroundStyle(trimmedKey.isEmpty ? ObsidianTheme.textMuted : ObsidianTheme.background)
                    .padding(.horizontal, 12)
                    .frame(height: 34)
                    .background(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .fill(trimmedKey.isEmpty ? ObsidianTheme.elevatedSurface : ObsidianTheme.mintAccent)
                    )
                }
                .buttonStyle(.plain)
                .disabled(trimmedKey.isEmpty)

                if let onGenerateEd25519Key {
                    Button {
                        draft.publicKey = onGenerateEd25519Key()
                        didCopyPublicKey = false
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "key.fill")
                                .font(.system(size: 12, weight: .semibold))
                            Text(trimmedKey.isEmpty ? "Generate Key" : "Regenerate")
                                .font(.system(size: 13, weight: .semibold))
                        }
                        .foregroundStyle(ObsidianTheme.textPrimary)
                        .padding(.horizontal, 12)
                        .frame(height: 34)
                        .obsidianCard(cornerRadius: 9, fill: ObsidianTheme.elevatedSurface)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(.vertical, 4)
    }

    // MARK: - Session & SFTP Section

    private var sessionAndSFTPSection: some View {
        Section {
            labeledTextField(
                "Startup Command",
                placeholder: "tmux attach || tmux",
                text: $draft.startupCommand,
                monospaced: true
            )
            labeledTextField(
                "Remote Upload Directory",
                placeholder: "~/.term-uploads",
                text: $draft.remoteUploadDirectory,
                monospaced: true
            )
            labeledTextField(
                "SFTP Rewrite Source Prefix (Optional)",
                placeholder: "C:/Users/user",
                text: $draft.sftpRewriteSourcePrefix,
                monospaced: true
            )
            labeledTextField(
                "SFTP Rewrite PTY Target Prefix (Optional)",
                placeholder: "/mnt/c/Users/user",
                text: $draft.sftpRewriteTargetPrefix,
                monospaced: true
            )
        } header: {
            sectionHeader("SESSION & SFTP UPLOAD")
        } footer: {
            Text("Use path rewrite on Windows OpenSSH (:22) when SFTP uploads to Windows paths while your shell runs inside WSL2.")
                .font(ObsidianTheme.captionFont)
                .foregroundStyle(ObsidianTheme.textMuted)
        }
    }

    // MARK: - Terminal Theme Swatch Selector

    private var themeSection: some View {
        Section {
            ForEach(TerminalThemePreset.allPresets) { preset in
                let isSelected = draft.themeID == preset.id
                Button {
                    draft.themeID = preset.id
                } label: {
                    HStack(spacing: 12) {
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(preset.backgroundColor)
                            .frame(width: 24, height: 24)
                            .overlay(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .strokeBorder(
                                        isSelected ? ObsidianTheme.mintAccent : ObsidianTheme.border,
                                        lineWidth: isSelected ? 1.5 : 1
                                    )
                            )

                        Text(preset.name)
                            .font(ObsidianTheme.bodyFont)
                            .foregroundStyle(ObsidianTheme.textPrimary)

                        Spacer()

                        ThemeSwatchDotsView(preset: preset, dotSize: 12)

                        Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(isSelected ? ObsidianTheme.mintAccent : ObsidianTheme.border)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .listRowBackground(ObsidianTheme.surface)
                .listRowSeparatorTint(ObsidianTheme.border)
            }
        } header: {
            sectionHeader("TERMINAL THEME")
        }
    }

    // MARK: - Helpers

    private func applyPreset(_ preset: HostPreset) {
        let existingID = draft.id
        let existingAuthKind = draft.existingAuthKind
        var next = preset.makeDraft(existingPublicKey: draft.publicKey)
        next.id = existingID
        next.existingAuthKind = existingAuthKind
        draft = next
    }

    private func sectionHeader(_ text: String) -> some View {
        Text(text)
            .font(ObsidianTheme.sectionHeaderFont)
            .foregroundStyle(ObsidianTheme.textSecondary)
            .tracking(0.8)
    }

    private func labeledTextField(
        _ title: String,
        placeholder: String,
        text: Binding<String>,
        monospaced: Bool = false
    ) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title)
                .font(ObsidianTheme.captionFont)
                .foregroundStyle(ObsidianTheme.textSecondary)

            TextField(placeholder, text: text)
                .font(monospaced ? ObsidianTheme.monoCodeFont : ObsidianTheme.bodyFont)
                .foregroundStyle(ObsidianTheme.textPrimary)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
        }
        .padding(.vertical, 2)
        .listRowBackground(ObsidianTheme.surface)
        .listRowSeparatorTint(ObsidianTheme.border)
    }
}
