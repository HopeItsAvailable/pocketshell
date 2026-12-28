import Foundation

/// Authentication methods supported in the Pocketshell Host Editor.
public enum HostAuthKind: String, CaseIterable, Identifiable, Equatable, Hashable, Sendable, Codable {
    case generatedEd25519
    case importedKey
    case password

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .generatedEd25519:
            return "Generated Ed25519"
        case .importedKey:
            return "Imported Key"
        case .password:
            return "Password"
        }
    }

    public var shortBadge: String {
        switch self {
        case .generatedEd25519, .importedKey:
            return "Key"
        case .password:
            return "Password"
        }
    }
}

/// Quick-fill generic SSH host presets offered in the Host Editor.
public enum HostPreset: String, CaseIterable, Identifiable, Equatable, Hashable, Sendable {
    case linuxDevBox
    case windowsWSL2
    case windowsOpenSSH

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .linuxDevBox:
            return "dev-box Linux :22"
        case .windowsWSL2:
            return "workstation WSL2 :2222"
        case .windowsOpenSSH:
            return "workstation WinSSH :22"
        }
    }

    public func makeDraft(existingPublicKey: String? = nil) -> HostDraft {
        switch self {
        case .linuxDevBox:
            return HostDraft(
                name: "dev-box (Linux SSH)",
                hostname: "your-tailscale-host.ts.net",
                port: 22,
                username: "user",
                authKind: .generatedEd25519,
                publicKey: existingPublicKey ?? "",
                startupCommand: "tmux attach || tmux",
                remoteUploadDirectory: "~/.term-uploads",
                sftpRewriteSourcePrefix: "",
                sftpRewriteTargetPrefix: "",
                themeID: TerminalThemePreset.obsidianMint.id
            )
        case .windowsWSL2:
            return HostDraft(
                name: "workstation (WSL2)",
                hostname: "your-workstation.ts.net",
                port: 2222,
                username: "user",
                authKind: .generatedEd25519,
                publicKey: existingPublicKey ?? "",
                startupCommand: "tmux attach || tmux",
                remoteUploadDirectory: "/home/user/.term-uploads",
                sftpRewriteSourcePrefix: "",
                sftpRewriteTargetPrefix: "",
                themeID: TerminalThemePreset.dracula.id
            )
        case .windowsOpenSSH:
            return HostDraft(
                name: "workstation (Windows SSH)",
                hostname: "your-workstation.ts.net",
                port: 22,
                username: "user",
                authKind: .generatedEd25519,
                publicKey: existingPublicKey ?? "",
                startupCommand: "",
                remoteUploadDirectory: "C:/Users/user/.term-uploads",
                sftpRewriteSourcePrefix: "C:/Users/user",
                sftpRewriteTargetPrefix: "/mnt/c/Users/user",
                themeID: TerminalThemePreset.tokyoNight.id
            )
        }
    }
}

/// UI-layer representation of a saved SSH host shown in `HostsListView`.
public struct HostCardModel: Identifiable, Equatable, Hashable, Sendable, Codable {
    public let id: UUID
    public var name: String
    public var hostname: String
    public var port: Int
    public var username: String
    public var authKind: HostAuthKind
    public var startupCommand: String
    public var remoteUploadDirectory: String
    public var sftpRewriteSourcePrefix: String
    public var sftpRewriteTargetPrefix: String
    public var themeID: String
    public var publicKey: String?

    public init(
        id: UUID = UUID(),
        name: String,
        hostname: String,
        port: Int = 22,
        username: String,
        authKind: HostAuthKind = .generatedEd25519,
        startupCommand: String = "",
        remoteUploadDirectory: String = "~/.term-uploads",
        sftpRewriteSourcePrefix: String = "",
        sftpRewriteTargetPrefix: String = "",
        themeID: String = TerminalThemePreset.obsidianMint.id,
        publicKey: String? = nil
    ) {
        self.id = id
        self.name = name
        self.hostname = hostname
        self.port = port
        self.username = username
        self.authKind = authKind
        self.startupCommand = startupCommand
        self.remoteUploadDirectory = remoteUploadDirectory
        self.sftpRewriteSourcePrefix = sftpRewriteSourcePrefix
        self.sftpRewriteTargetPrefix = sftpRewriteTargetPrefix
        self.themeID = themeID
        self.publicKey = publicKey
    }

    public var addressDisplay: String {
        "\(username)@\(hostname):\(port)"
    }

    public var subtitleDisplay: String {
        let trimmedCommand = startupCommand.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedCommand.isEmpty {
            return "\(authKind.shortBadge) · Plain shell"
        }
        let firstToken = trimmedCommand.split(whereSeparator: { $0.isWhitespace }).first.map(String.init) ?? trimmedCommand
        return "\(authKind.shortBadge) · \(firstToken)"
    }

    public var themePreset: TerminalThemePreset {
        TerminalThemePreset.preset(forID: themeID)
    }

    public func toDraft() -> HostDraft {
        HostDraft(
            id: id,
            name: name,
            hostname: hostname,
            port: port,
            username: username,
            authKind: authKind,
            publicKey: publicKey ?? "",
            startupCommand: startupCommand,
            remoteUploadDirectory: remoteUploadDirectory,
            sftpRewriteSourcePrefix: sftpRewriteSourcePrefix,
            sftpRewriteTargetPrefix: sftpRewriteTargetPrefix,
            themeID: themeID,
            existingAuthKind: authKind
        )
    }
}

/// Editable draft used by `HostEditorView` for creating or modifying a host profile.
public struct HostDraft: Equatable, Hashable, Sendable {
    public var id: UUID?
    public var name: String
    public var hostname: String
    public var portText: String
    public var username: String
    public var authKind: HostAuthKind
    public var existingAuthKind: HostAuthKind?
    public var publicKey: String
    public var importedPrivateKey: String
    public var password: String
    public var startupCommand: String
    public var remoteUploadDirectory: String
    public var sftpRewriteSourcePrefix: String
    public var sftpRewriteTargetPrefix: String
    public var themeID: String

    public init(
        id: UUID? = nil,
        name: String = "",
        hostname: String = "",
        port: Int = 2222,
        username: String = "",
        authKind: HostAuthKind = .generatedEd25519,
        publicKey: String = "",
        importedPrivateKey: String = "",
        password: String = "",
        startupCommand: String = "",
        remoteUploadDirectory: String = "~/.term-uploads",
        sftpRewriteSourcePrefix: String = "",
        sftpRewriteTargetPrefix: String = "",
        themeID: String = TerminalThemePreset.obsidianMint.id,
        existingAuthKind: HostAuthKind? = nil
    ) {
        self.id = id
        self.name = name
        self.hostname = hostname
        self.portText = String(port)
        self.username = username
        self.authKind = authKind
        self.existingAuthKind = existingAuthKind ?? (id != nil ? authKind : nil)
        self.publicKey = publicKey
        self.importedPrivateKey = importedPrivateKey
        self.password = password
        self.startupCommand = startupCommand
        self.remoteUploadDirectory = remoteUploadDirectory
        self.sftpRewriteSourcePrefix = sftpRewriteSourcePrefix
        self.sftpRewriteTargetPrefix = sftpRewriteTargetPrefix
        self.themeID = themeID
    }

    public var preservesSavedCredentialWhenBlank: Bool {
        guard id != nil else { return false }
        guard let existingAuthKind else { return true }
        return existingAuthKind == authKind
    }

    public var resolvedPort: Int? {
        guard let value = Int(portText.trimmingCharacters(in: .whitespacesAndNewlines)),
              (1...65535).contains(value) else {
            return nil
        }
        return value
    }

    public var isValid: Bool {
        validationError == nil
    }

    public var validationError: String? {
        if hostname.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "Hostname is required."
        }
        if username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "Username is required."
        }
        if resolvedPort == nil {
            return "Port must be between 1 and 65535."
        }
        if !preservesSavedCredentialWhenBlank {
            switch authKind {
            case .generatedEd25519:
                break
            case .importedKey:
                if importedPrivateKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    return "Private key is required."
                }
            case .password:
                if password.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    return "Password is required."
                }
            }
        }
        let hasSource = !sftpRewriteSourcePrefix.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let hasTarget = !sftpRewriteTargetPrefix.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if hasSource != hasTarget {
            return "Both SFTP rewrite source and target prefixes are required when path rewrite is enabled."
        }
        return nil
    }

    public var effectiveName: String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            return trimmed
        }
        return hostname.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public func toHostCardModel() -> HostCardModel {
        let trimmedUpload = remoteUploadDirectory.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedPublicKey = publicKey.trimmingCharacters(in: .whitespacesAndNewlines)
        return HostCardModel(
            id: id ?? UUID(),
            name: effectiveName,
            hostname: hostname.trimmingCharacters(in: .whitespacesAndNewlines),
            port: resolvedPort ?? 22,
            username: username.trimmingCharacters(in: .whitespacesAndNewlines),
            authKind: authKind,
            startupCommand: startupCommand.trimmingCharacters(in: .whitespacesAndNewlines),
            remoteUploadDirectory: trimmedUpload.isEmpty ? "~/.term-uploads" : trimmedUpload,
            sftpRewriteSourcePrefix: sftpRewriteSourcePrefix.trimmingCharacters(in: .whitespacesAndNewlines),
            sftpRewriteTargetPrefix: sftpRewriteTargetPrefix.trimmingCharacters(in: .whitespacesAndNewlines),
            themeID: themeID,
            publicKey: trimmedPublicKey.isEmpty ? nil : trimmedPublicKey
        )
    }
}
