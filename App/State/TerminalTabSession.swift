import Foundation
import Observation
import PocketshellCore
import PocketshellUI
import PocketshellVoiceMedia

/// Represents one live SSH terminal tab with its own PTY controller, SwiftTerm bridge,
/// SFTP upload coordinator, and lifecycle task state.
@MainActor
@Observable
final class TerminalTabSession: Identifiable {
    let id: UUID
    var host: HostProfile
    let transport: any TerminalTransportProtocol
    let controller: TerminalSessionController
    let terminalBridge: TerminalViewBridge
    let uploadCoordinator: MediaUploadCoordinator

    var terminalTitle: String?
    var hasUnreadOutput: Bool = false
    var lastErrorMessage: String?

    @ObservationIgnored
    var lifecycleTask: Task<Void, Never>?
    @ObservationIgnored
    var lifecycleAttemptID: UInt64 = 0

    init(
        id: UUID = UUID(),
        host: HostProfile,
        transport: any TerminalTransportProtocol,
        controller: TerminalSessionController,
        terminalBridge: TerminalViewBridge = TerminalViewBridge(),
        uploadCoordinator: MediaUploadCoordinator
    ) {
        self.id = id
        self.host = host
        self.transport = transport
        self.controller = controller
        self.terminalBridge = terminalBridge
        self.uploadCoordinator = uploadCoordinator
    }

    var connectionStatus: SessionConnectionStatus {
        SessionStatusAdapter.toConnectionStatus(
            controller.state,
            fallbackError: lastErrorMessage
        )
    }

    var tabModel: SessionTabModel {
        let cleanedTitle = terminalTitle?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let subtitle: String?
        if let cleanedTitle, !cleanedTitle.isEmpty, cleanedTitle != host.name {
            subtitle = cleanedTitle
        } else {
            subtitle = nil
        }

        return SessionTabModel(
            id: id,
            hostID: host.id,
            title: host.name,
            subtitle: subtitle,
            status: connectionStatus,
            hasUnreadOutput: hasUnreadOutput
        )
    }

    func updateUploadConfiguration(settings: PocketshellSettingsModel) {
        uploadCoordinator.configuration = HostProfileAdapter.makeUploadConfiguration(
            for: host,
            settings: settings
        )
    }

    func cancelLifecycle() {
        lifecycleAttemptID &+= 1
        lifecycleTask?.cancel()
        lifecycleTask = nil
    }

    /// Resolves the best remote path string to feed into `RemotePathFormatter.formatForTerminal`.
    /// Handles standard POSIX paths, Windows drive paths (`C:/...` and `/C:/...`), and
    /// tilde-prefixed rewrite rules (e.g., `~/.term-uploads/` -> `/mnt/c/Users/HaMik/.term-uploads/`).
    nonisolated static func resolveUploadPathForFormatting(
        remoteSFTPPath: String,
        requestedDirectory: String,
        filename: String,
        pathRewrite: PathRewriteConfig?
    ) -> String {
        guard let pathRewrite else {
            return remoteSFTPPath
        }

        if RemotePathFormatter.rewrite(remoteSFTPPath, config: pathRewrite) != remoteSFTPPath {
            return remoteSFTPPath
        }

        // Windows OpenSSH SFTP servers may return `/C:/Users/...` with a leading slash.
        if remoteSFTPPath.count >= 3, remoteSFTPPath.first == "/" {
            let withoutLeadingSlash = String(remoteSFTPPath.dropFirst())
            let prefixChars = Array(withoutLeadingSlash.prefix(2))
            if prefixChars.count == 2,
               prefixChars[0].isLetter,
               prefixChars[0].isASCII,
               prefixChars[1] == ":" {
                if RemotePathFormatter.rewrite(withoutLeadingSlash, config: pathRewrite) != withoutLeadingSlash {
                    return withoutLeadingSlash
                }
            }
        }

        // Support user-configured tilde rewrite rules (e.g. `~/.term-uploads/` -> `/mnt/c/...`)
        // even after SFTP expands `~` via `realpath(".")`.
        let trimmedSource = pathRewrite.sftpPrefix.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedDir = requestedDirectory.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedSource.hasPrefix("~"), trimmedDir.hasPrefix("~") {
            let tildeCandidate = RemotePathBuilder.join(directory: trimmedDir, filename: filename)
            if RemotePathFormatter.rewrite(tildeCandidate, config: pathRewrite) != tildeCandidate {
                return tildeCandidate
            }
        }

        return remoteSFTPPath
    }
}
