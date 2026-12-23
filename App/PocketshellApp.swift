import PocketshellCore
import SwiftUI

@main
struct PocketshellApp: App {
    private let hostStore: KeychainHostStore

    init() {
        self.hostStore = KeychainHostStore()
    }

    var body: some Scene {
        WindowGroup {
            AppShellView(hostStore: hostStore)
                .preferredColorScheme(.dark)
        }
    }
}
