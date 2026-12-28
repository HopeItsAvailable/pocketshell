import Foundation
import PocketshellCore
import SwiftUI

@main
struct PocketshellApp: App {
    private let workspaceStore: PocketshellWorkspaceStore

    init() {
        let isRunningTests = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
        if isRunningTests {
            let backend = InMemoryKeychainBackend()
            let suiteName = "com.pocketshell.tests.\(UUID().uuidString)"
            let testDefaults = UserDefaults(suiteName: suiteName) ?? .standard
            self.workspaceStore = PocketshellWorkspaceStore(
                hostStore: KeychainHostStore(backend: backend),
                knownHostsStore: KeychainKnownHostsStore(backend: backend),
                preferencesStore: AppPreferencesStore(userDefaults: testDefaults),
                voiceAPIKeyStore: VoiceAPIKeyStore(backend: backend)
            )
        } else {
            let keychainBackend = SecurityKeychainBackend()
            self.workspaceStore = PocketshellWorkspaceStore(
                hostStore: KeychainHostStore(backend: keychainBackend),
                knownHostsStore: KeychainKnownHostsStore(backend: keychainBackend),
                preferencesStore: AppPreferencesStore(userDefaults: .standard),
                voiceAPIKeyStore: VoiceAPIKeyStore(backend: keychainBackend)
            )
        }
    }

    var body: some Scene {
        WindowGroup {
            AppShellView(store: workspaceStore)
                .preferredColorScheme(.dark)
        }
    }
}
