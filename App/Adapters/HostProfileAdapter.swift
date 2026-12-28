import CoreGraphics
import Foundation
import PocketshellCore
import PocketshellUI
import PocketshellVoiceMedia

/// Pure adapters bridging `PocketshellCore.HostProfile` / `PathRewriteRule` with
/// `PocketshellUI.HostCardModel` / `HostDraft` and `PocketshellVoiceMedia.MediaUploadConfiguration`.
enum HostProfileAdapter {
    static func authKind(for authMethod: AuthMethod) -> HostAuthKind {
        switch authMethod {
        case .generatedEd25519:
            return .generatedEd25519
        case .importedPrivateKey:
            return .importedKey
        case .password:
            return .password
        }
    }

    static func toCardModel(
        _ profile: HostProfile,
        hostStore: any HostStoreProtocol
    ) -> HostCardModel {
        let publicKey: String?
        switch profile.authMethod {
        case .generatedEd25519(let keyID), .importedPrivateKey(let keyID):
            publicKey = try? hostStore.loadOpenSSHPublicKey(keyID: keyID)
        case .password:
            publicKey = nil
        }

        return HostCardModel(
            id: profile.id,
            name: profile.name,
            hostname: profile.hostname,
            port: profile.port,
            username: profile.username,
            authKind: authKind(for: profile.authMethod),
            startupCommand: profile.startupCommand ?? "",
            remoteUploadDirectory: profile.remoteUploadDirectory,
            sftpRewriteSourcePrefix: profile.pathRewriteRule?.sftpPrefix ?? "",
            sftpRewriteTargetPrefix: profile.pathRewriteRule?.ptyPrefix ?? "",
            themeID: profile.themeID,
            publicKey: publicKey
        )
    }

    static func pathRewriteRule(
        sourcePrefix: String,
        targetPrefix: String
    ) -> PathRewriteRule? {
        let trimmedSource = sourcePrefix.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedTarget = targetPrefix.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedSource.isEmpty, !trimmedTarget.isEmpty else {
            return nil
        }
        return PathRewriteRule(sftpPrefix: trimmedSource, ptyPrefix: trimmedTarget)
    }

    static func pathRewriteConfig(from rule: PathRewriteRule?) -> PathRewriteConfig? {
        guard let rule else { return nil }
        let trimmedSource = rule.sftpPrefix.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedTarget = rule.ptyPrefix.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedSource.isEmpty, !trimmedTarget.isEmpty else {
            return nil
        }
        return PathRewriteConfig(sftpPrefix: trimmedSource, ptyPrefix: trimmedTarget)
    }

    static func makeUploadConfiguration(
        for host: HostProfile,
        settings: PocketshellSettingsModel
    ) -> MediaUploadConfiguration {
        let trimmedDir = host.remoteUploadDirectory.trimmingCharacters(in: .whitespacesAndNewlines)
        return MediaUploadConfiguration(
            remoteDirectory: trimmedDir.isEmpty ? "~/.term-uploads" : trimmedDir,
            conversionOptions: JPEGConversionOptions(
                quality: CGFloat(settings.jpegQuality),
                maxDimension: settings.maxImageDimensionPx
            ),
            pathRewrite: pathRewriteConfig(from: host.pathRewriteRule),
            appendTrailingSpace: true
        )
    }

    /// Resolves and persists credentials for `draft`, returning the built `HostProfile` along with
    /// any previously attached `AuthMethod` that was superseded and may be cleaned up if unreferenced.
    static func makeProfile(
        from draft: HostDraft,
        existing: HostProfile?,
        stagedGeneratedKeyID: String?,
        defaultAutoReconnect: Bool,
        hostStore: any HostStoreProtocol
    ) throws -> (profile: HostProfile, supersededAuthMethod: AuthMethod?) {
        let hostID = draft.id ?? existing?.id ?? UUID()
        let trimmedName = draft.effectiveName
        let trimmedHostname = draft.hostname.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedUsername = draft.username.trimmingCharacters(in: .whitespacesAndNewlines)
        let port = draft.resolvedPort ?? 22
        let trimmedStartup = draft.startupCommand.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedUploadDir = draft.remoteUploadDirectory.trimmingCharacters(in: .whitespacesAndNewlines)
        let rewriteRule = pathRewriteRule(
            sourcePrefix: draft.sftpRewriteSourcePrefix,
            targetPrefix: draft.sftpRewriteTargetPrefix
        )

        let resolvedAuthMethod: AuthMethod
        switch draft.authKind {
        case .generatedEd25519:
            if let stagedGeneratedKeyID,
               try hostStore.loadPrivateKeyMaterial(keyID: stagedGeneratedKeyID) != nil {
                resolvedAuthMethod = .generatedEd25519(keyID: stagedGeneratedKeyID)
            } else if case .generatedEd25519(let existingKeyID) = existing?.authMethod {
                if try hostStore.loadPrivateKeyMaterial(keyID: existingKeyID) == nil {
                    _ = try hostStore.generateEd25519KeyPair(keyID: existingKeyID, comment: "pocketshell")
                }
                resolvedAuthMethod = .generatedEd25519(keyID: existingKeyID)
            } else {
                let newKeyID = "ed25519-\(hostID.uuidString.lowercased())"
                _ = try hostStore.generateEd25519KeyPair(keyID: newKeyID, comment: "pocketshell")
                resolvedAuthMethod = .generatedEd25519(keyID: newKeyID)
            }

        case .importedKey:
            let trimmedKey = draft.importedPrivateKey.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedKey.isEmpty {
                let newKeyID = "imported-\(UUID().uuidString.lowercased())"
                _ = try hostStore.importPrivateKey(trimmedKey, keyID: newKeyID, passphrase: nil)
                resolvedAuthMethod = .importedPrivateKey(keyID: newKeyID)
            } else if case .importedPrivateKey(let existingKeyID) = existing?.authMethod {
                resolvedAuthMethod = .importedPrivateKey(keyID: existingKeyID)
            } else {
                throw HostStoreError.invalidPrivateKey("Private key is required.")
            }

        case .password:
            if !draft.password.isEmpty {
                let newSecretID = "password-\(UUID().uuidString.lowercased())"
                try hostStore.savePassword(draft.password, secretID: newSecretID)
                resolvedAuthMethod = .password(secretID: newSecretID)
            } else if case .password(let existingSecretID) = existing?.authMethod {
                resolvedAuthMethod = .password(secretID: existingSecretID)
            } else {
                throw HostStoreError.secretNotFound("Password is required.")
            }
        }

        let profile = HostProfile(
            id: hostID,
            name: trimmedName,
            hostname: trimmedHostname,
            port: port,
            username: trimmedUsername,
            authMethod: resolvedAuthMethod,
            startupCommand: trimmedStartup.isEmpty ? nil : trimmedStartup,
            remoteUploadDirectory: trimmedUploadDir.isEmpty ? "~/.term-uploads" : trimmedUploadDir,
            pathRewriteRule: rewriteRule,
            themeID: draft.themeID,
            autoReconnect: existing?.autoReconnect ?? defaultAutoReconnect
        )

        let superseded: AuthMethod?
        if let existingAuth = existing?.authMethod, existingAuth != resolvedAuthMethod {
            superseded = existingAuth
        } else {
            superseded = nil
        }

        return (profile, superseded)
    }

    /// Removes Keychain key/password material for `authMethod` only when no remaining saved host references it.
    static func deleteCredentialIfUnreferenced(
        _ authMethod: AuthMethod,
        remainingHosts: [HostProfile],
        hostStore: any HostStoreProtocol
    ) {
        switch authMethod {
        case .generatedEd25519(let keyID), .importedPrivateKey(let keyID):
            let stillReferenced = remainingHosts.contains { host in
                switch host.authMethod {
                case .generatedEd25519(let id), .importedPrivateKey(let id):
                    return id == keyID
                case .password:
                    return false
                }
            }
            if !stillReferenced {
                try? hostStore.deleteKey(keyID: keyID)
            }

        case .password(let secretID):
            let stillReferenced = remainingHosts.contains { host in
                if case .password(let id) = host.authMethod {
                    return id == secretID
                }
                return false
            }
            if !stillReferenced {
                try? hostStore.deletePassword(secretID: secretID)
            }
        }
    }
}
