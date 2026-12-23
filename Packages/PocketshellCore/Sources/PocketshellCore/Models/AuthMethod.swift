import Foundation

/// Supported SSH authentication methods for a saved host profile.
public enum AuthMethod: Codable, Hashable, Sendable {
    /// On-device generated Ed25519 key stored in the iOS Keychain under `keyID`.
    case generatedEd25519(keyID: String)
    /// User-imported PEM or OpenSSH private key stored in the iOS Keychain under `keyID`.
    case importedPrivateKey(keyID: String)
    /// Password stored in the iOS Keychain under `secretID`.
    case password(secretID: String)

    public var displayLabel: String {
        switch self {
        case .generatedEd25519:
            return "Ed25519 Key"
        case .importedPrivateKey:
            return "Imported Key"
        case .password:
            return "Password"
        }
    }
}
