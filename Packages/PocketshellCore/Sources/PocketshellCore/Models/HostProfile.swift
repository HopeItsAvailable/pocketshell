import Foundation

/// Saved SSH host connection profile and Tailscale/WSL2 presets.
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

    // MARK: - Built-in Tailscale + WSL2 / macOS Presets

    /// Primary direct WSL2 SSH preset (`cisco@windows-20:2222`, startup `fm`, native Linux SFTP).
    public static func windows20WSL2Preset(
        id: UUID = UUID(),
        authMethod: AuthMethod = .generatedEd25519(keyID: "preset-windows-20-wsl2")
    ) -> HostProfile {
        HostProfile(
            id: id,
            name: "windows-20 (WSL2)",
            hostname: "windows-20",
            port: 2222,
            username: "cisco",
            authMethod: authMethod,
            startupCommand: "fm",
            remoteUploadDirectory: "/home/cisco/.term-uploads",
            pathRewriteRule: nil,
            themeID: TerminalThemePalette.obsidianMint.id,
            autoReconnect: true
        )
    }

    /// Windows OpenSSH fallback (`HaMik@windows-20:22`, SFTP upload to Windows path with `/mnt/c` PTY rewrite).
    public static func windows20OpenSSHPreset(
        id: UUID = UUID(),
        authMethod: AuthMethod = .generatedEd25519(keyID: "preset-windows-20-winssh")
    ) -> HostProfile {
        HostProfile(
            id: id,
            name: "windows-20 (WinSSH)",
            hostname: "windows-20",
            port: 22,
            username: "HaMik",
            authMethod: authMethod,
            startupCommand: nil,
            remoteUploadDirectory: "C:/Users/HaMik/.term-uploads",
            pathRewriteRule: PathRewriteRule(
                sftpPrefix: "C:/Users/HaMik/",
                ptyPrefix: "/mnt/c/Users/HaMik/"
            ),
            themeID: TerminalThemePalette.obsidianMint.id,
            autoReconnect: true
        )
    }

    /// macOS build/dev host preset (`macbook-20:22`).
    public static func macbook20Preset(
        id: UUID = UUID(),
        username: String = "cisco",
        authMethod: AuthMethod = .generatedEd25519(keyID: "preset-macbook-20")
    ) -> HostProfile {
        HostProfile(
            id: id,
            name: "macbook-20",
            hostname: "macbook-20",
            port: 22,
            username: username,
            authMethod: authMethod,
            startupCommand: nil,
            remoteUploadDirectory: "~/.term-uploads",
            pathRewriteRule: nil,
            themeID: TerminalThemePalette.obsidianMint.id,
            autoReconnect: true
        )
    }

    /// Ordered default preset list seeded on first launch.
    public static func defaultPresets() -> [HostProfile] {
        [
            windows20WSL2Preset(),
            windows20OpenSSHPreset(),
            macbook20Preset()
        ]
    }
}
