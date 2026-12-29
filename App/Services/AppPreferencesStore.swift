import Foundation
import os
import PocketshellCore
import PocketshellUI
import PocketshellVoiceMedia

/// Persists `PocketshellSettingsModel`, custom `QuickSnippetModel` items, and synchronized
/// `TerminalFontPreferences` in an injectable `UserDefaults` store.
final class AppPreferencesStore: @unchecked Sendable {
    static let settingsKey = "pocketshell.settings.v1"
    static let snippetsKey = "pocketshell.snippets.v1"

    let userDefaults: UserDefaults

    init(userDefaults: UserDefaults = .standard) {
        self.userDefaults = userDefaults
    }

    func loadSettings() -> PocketshellSettingsModel {
        var settings: PocketshellSettingsModel
        if let data = userDefaults.data(forKey: Self.settingsKey),
           let decoded = try? JSONDecoder().decode(PocketshellSettingsModel.self, from: data) {
            settings = decoded
        } else {
            settings = PocketshellSettingsModel()
        }

        // Reconcile terminal font size if pinch-to-zoom persisted a value directly in TerminalFontPreferences.
        let storedTerminalFontSize = userDefaults.double(forKey: TerminalFontPreferences.userDefaultsKey)
        if storedTerminalFontSize > 0 {
            let clamped = min(max(storedTerminalFontSize, 10.0), 24.0)
            settings.fontSize = clamped
            if abs(storedTerminalFontSize - clamped) >= 0.01 {
                TerminalFontPreferences.saveFontSize(clamped, to: userDefaults)
            }
        } else {
            TerminalFontPreferences.saveFontSize(settings.fontSize, to: userDefaults)
        }

        TerminalFontPreferences.saveFontFamily(
            TerminalFontAdapter.coreFamily(for: settings.terminalFont),
            to: userDefaults
        )

        return settings
    }

    func saveSettings(_ settings: PocketshellSettingsModel) {
        if let data = try? JSONEncoder().encode(settings) {
            userDefaults.set(data, forKey: Self.settingsKey)
        }
        TerminalFontPreferences.saveFontSize(settings.fontSize, to: userDefaults)
        TerminalFontPreferences.saveFontFamily(
            TerminalFontAdapter.coreFamily(for: settings.terminalFont),
            to: userDefaults
        )
    }

    func loadSnippets() -> [QuickSnippetModel] {
        guard let data = userDefaults.data(forKey: Self.snippetsKey),
              let decoded = try? JSONDecoder().decode([QuickSnippetModel].self, from: data) else {
            return QuickSnippetModel.defaults
        }
        return decoded
    }

    func saveSnippets(_ snippets: [QuickSnippetModel]) {
        if let data = try? JSONEncoder().encode(snippets) {
            userDefaults.set(data, forKey: Self.snippetsKey)
        }
    }
}

/// Bridges `PocketshellSettingsModel.hapticsEnabled` into `PocketshellVoiceMedia.VoiceHapticsProtocol`.
final class ConfigurableVoiceHaptics: VoiceHapticsProtocol {
    private let base: any VoiceHapticsProtocol
    private let enabledLock: OSAllocatedUnfairLock<Bool>

    init(
        base: any VoiceHapticsProtocol = SystemVoiceHaptics(),
        isEnabled: Bool = true
    ) {
        self.base = base
        self.enabledLock = OSAllocatedUnfairLock(initialState: isEnabled)
    }

    var isEnabled: Bool {
        get { enabledLock.withLock { $0 } }
        set { enabledLock.withLock { $0 = newValue } }
    }

    @MainActor
    func playStart() {
        guard isEnabled else { return }
        base.playStart()
    }

    @MainActor
    func playStop() {
        guard isEnabled else { return }
        base.playStop()
    }

    @MainActor
    func playCommit() {
        guard isEnabled else { return }
        base.playCommit()
    }

    @MainActor
    func playError() {
        guard isEnabled else { return }
        base.playError()
    }
}

/// Keychain-backed storage for optional OpenAI-compatible Whisper API keys (never stored in UserDefaults).
final class VoiceAPIKeyStore: Sendable {
    static let service = "com.pocketshell.voice"
    static let whisperAPIKeyAccount = "whisper-api-key"

    private let backend: any KeychainBackendProtocol

    init(backend: any KeychainBackendProtocol = SecurityKeychainBackend()) {
        self.backend = backend
    }

    func loadWhisperAPIKey() -> String? {
        guard let data = try? backend.load(service: Self.service, account: Self.whisperAPIKeyAccount),
              let key = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !key.isEmpty else {
            return nil
        }
        return key
    }

    func saveWhisperAPIKey(_ key: String) throws {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            try deleteWhisperAPIKey()
            return
        }
        try backend.save(
            Data(trimmed.utf8),
            service: Self.service,
            account: Self.whisperAPIKeyAccount
        )
    }

    func deleteWhisperAPIKey() throws {
        try backend.delete(service: Self.service, account: Self.whisperAPIKeyAccount)
    }
}
