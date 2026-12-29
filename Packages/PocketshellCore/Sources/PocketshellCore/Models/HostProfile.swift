import Foundation

/// Saved SSH host connection profile and starter Tailscale/SSH presets.
public struct HostProfile: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    public var hostname: String
    public var port: Int
    public var username: String
    public var authMethod: AuthMethod
    public var startupCommand: String?
    public var remoteUploadDirectory: String
    public var pathRewriteRule: PathRewriteRule?
    public var themeID: String
    public var autoReconnect: Bool

    public init(
        id: UUID = UUID(),
        name: String,
        hostname: String,
        port: Int = 22,
        username: String,
        authMethod: AuthMethod,
        startupCommand: String? = nil,
        remoteUploadDirectory: String = "~/.term-uploads",
        pathRewriteRule: PathRewriteRule? = nil,
        themeID: String = TerminalThemePalette.obsidianMint.id,
        autoReconnect: Bool = true
    ) {
        self.id = id
        self.name = name
        self.hostname = hostname
        self.port = port
        self.username = username
        self.authMethod = authMethod
        self.startupCommand = startupCommand
        self.remoteUploadDirectory = remoteUploadDirectory
        self.pathRewriteRule = pathRewriteRule
        self.themeID = themeID
        self.autoReconnect = autoReconnect
    }

    /// Formatted `user@host:port` endpoint string for UI display.
    public var endpointDisplay: String {
        "\(username)@\(hostname):\(port)"
    }

    // MARK: - Generic Starter Presets

    /// Generic Linux/macOS SSH starter preset (`user@your-tailscale-host.ts.net:22`).
    public static func linuxDevBoxPreset(
        id: UUID = UUID(),
        authMethod: AuthMethod = .generatedEd25519(keyID: "preset-dev-box-linux")
    ) -> HostProfile {
        HostProfile(
            id: id,
            name: "dev-box (Linux SSH)",
            hostname: "your-tailscale-host.ts.net",
            port: 22,
            username: "user",
            authMethod: authMethod,
            startupCommand: "tmux attach || tmux",
            remoteUploadDirectory: "~/.term-uploads",
            pathRewriteRule: nil,
            themeID: TerminalThemePalette.obsidianMint.id,
            autoReconnect: true
        )
    }

    /// Generic Windows OpenSSH + WSL2 path-rewrite starter preset (`user@your-workstation.ts.net:22`).
    public static func windowsWorkstationPreset(
        id: UUID = UUID(),
        authMethod: AuthMethod = .generatedEd25519(keyID: "preset-workstation-winssh")
    ) -> HostProfile {
        HostProfile(
            id: id,
            name: "workstation (Windows SSH)",
            hostname: "your-workstation.ts.net",
            port: 22,
            username: "user",
            authMethod: authMethod,
            startupCommand: nil,
            remoteUploadDirectory: "C:/Users/user/.term-uploads",
            pathRewriteRule: PathRewriteRule(
                sftpPrefix: "C:/Users/user/",
                ptyPrefix: "/mnt/c/Users/user/"
            ),
            themeID: TerminalThemePalette.obsidianMint.id,
            autoReconnect: true
        )
    }

    /// Ordered default example preset list seeded on first launch.
    public static func defaultPresets() -> [HostProfile] {
        [
            linuxDevBoxPreset(),
            windowsWorkstationPreset()
        ]
    }
}
