@preconcurrency import Citadel
import CryptoKit
import Foundation
import os

/// Formats Ed25519 public keys in OpenSSH wire format (`ssh-ed25519 <base64> <comment>`).
public enum OpenSSHPublicKeyFormatter {
    public static let ed25519AlgorithmName = "ssh-ed25519"

    /// Encodes a 32-byte Curve25519 public key into the RFC 8709 / OpenSSH wire blob:
    /// `uint32(11) || "ssh-ed25519" || uint32(32) || rawPublicKeyBytes`.
    public static func ed25519WireBlob(publicKeyRawRepresentation: Data) -> Data {
        var blob = Data()
        appendSSHString(Data(ed25519AlgorithmName.utf8), to: &blob)
        appendSSHString(publicKeyRawRepresentation, to: &blob)
        return blob
    }

    /// Formats a 32-byte Curve25519 public key as an `authorized_keys` line.
    public static func formatEd25519(
        publicKeyRawRepresentation: Data,
        comment: String = "pocketshell"
    ) -> String {
        let blob = ed25519WireBlob(publicKeyRawRepresentation: publicKeyRawRepresentation)
        let base64 = blob.base64EncodedString()
        let trimmedComment = comment.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedComment.isEmpty {
            return "\(ed25519AlgorithmName) \(base64)"
        }
        return "\(ed25519AlgorithmName) \(base64) \(trimmedComment)"
    }

    /// Computes an OpenSSH-style `SHA256:<unpadded-base64>` fingerprint for a public key wire blob.
    public static func sha256Fingerprint(of wireBlob: Data) -> String {
        let digest = SHA256.hash(data: wireBlob)
        let encoded = Data(digest)
            .base64EncodedString()
            .replacingOccurrences(of: "=", with: "")
        return "SHA256:\(encoded)"
    }

    private static func appendSSHString(_ bytes: Data, to output: inout Data) {
        var length = UInt32(bytes.count).bigEndian
        withUnsafeBytes(of: &length) { output.append(contentsOf: $0) }
        output.append(bytes)
    }
}

/// Result of on-device Ed25519 keypair generation.
public struct GeneratedSSHKeyPair: Equatable, Hashable, Sendable {
    public let keyID: String
    public let openSSHPublicKey: String
    public let fingerprintSHA256: String

    public init(keyID: String, openSSHPublicKey: String, fingerprintSHA256: String) {
        self.keyID = keyID
        self.openSSHPublicKey = openSSHPublicKey
        self.fingerprintSHA256 = fingerprintSHA256
    }
}

/// Detected private key format for user-imported PEM/OpenSSH keys.
public enum ImportedKeyFormat: String, Codable, Equatable, Hashable, Sendable {
    case openSSHEd25519
    case openSSHRSA
    case openSSHECDSA
    case pemECDSA
    case pemPKCS8Ed25519
    case pemRSA
}

/// Metadata returned when importing a private key into the Keychain.
public struct ImportedSSHKey: Equatable, Hashable, Sendable {
    public let keyID: String
    public let format: ImportedKeyFormat

    public init(keyID: String, format: ImportedKeyFormat) {
        self.keyID = keyID
        self.format = format
    }
}

/// Errors raised by `KeychainHostStore` and key validation routines.
public enum HostStoreError: Error, Equatable, LocalizedError, Sendable {
    case hostNotFound(UUID)
    case keyNotFound(String)
    case secretNotFound(String)
    case invalidPrivateKey(String)
    case encodingFailed
    case decodingFailed

    public var errorDescription: String? {
        switch self {
        case .hostNotFound(let id):
            return "Host profile \(id.uuidString) not found."
        case .keyNotFound(let keyID):
            return "SSH key '\(keyID)' not found in Keychain."
        case .secretNotFound(let secretID):
            return "Password '\(secretID)' not found in Keychain."
        case .invalidPrivateKey(let reason):
            return "Invalid private key: \(reason)"
        case .encodingFailed:
            return "Failed to encode host profiles for Keychain storage."
        case .decodingFailed:
            return "Failed to decode host profiles from Keychain storage."
        }
    }
}

/// Persistence interface for saved host profiles, SSH keys, and passwords.
public protocol HostStoreProtocol: Sendable {
    func loadHosts() throws -> [HostProfile]
    func saveHost(_ host: HostProfile) throws
    func deleteHost(id: UUID) throws
    func seedDefaultPresetsIfEmpty() throws -> [HostProfile]

    func generateEd25519KeyPair(keyID: String, comment: String) throws -> GeneratedSSHKeyPair
    func loadOpenSSHPublicKey(keyID: String) throws -> String?
    func loadPrivateKeyMaterial(keyID: String) throws -> Data?
    func loadPrivateKeyPassphrase(keyID: String) throws -> String?
    func importPrivateKey(_ pemOrOpenSSH: String, keyID: String, passphrase: String?) throws -> ImportedSSHKey
    func deleteKey(keyID: String) throws

    func savePassword(_ password: String, secretID: String) throws
    func loadPassword(secretID: String) throws -> String?
    func deletePassword(secretID: String) throws
}

public extension HostStoreProtocol {
    func generateEd25519KeyPair(keyID: String) throws -> GeneratedSSHKeyPair {
        try generateEd25519KeyPair(keyID: keyID, comment: "pocketshell")
    }

    func importPrivateKey(_ pemOrOpenSSH: String, keyID: String) throws -> ImportedSSHKey {
        try importPrivateKey(pemOrOpenSSH, keyID: keyID, passphrase: nil)
    }
}

/// Validates and parses OpenSSH and PEM private keys for import and SSH authentication.
public enum PrivateKeyParser {
    /// Normalizes line endings and validates a user-supplied PEM or OpenSSH private key string.
    public static func validate(
        _ rawKey: String,
        passphrase: String? = nil
    ) throws -> (normalized: String, format: ImportedKeyFormat) {
        let normalized = rawKey
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        guard !normalized.isEmpty else {
            throw HostStoreError.invalidPrivateKey("Key content is empty.")
        }

        let decryptionData = passphrase.flatMap { $0.isEmpty ? nil : Data($0.utf8) }

        if normalized.hasPrefix("-----BEGIN OPENSSH PRIVATE KEY-----") {
            guard normalized.hasSuffix("-----END OPENSSH PRIVATE KEY-----") else {
                throw HostStoreError.invalidPrivateKey("Missing OpenSSH private key footer.")
            }

            let detectedType: SSHKeyType
            do {
                detectedType = try SSHKeyDetection.detectPrivateKeyType(from: normalized)
            } catch {
                throw HostStoreError.invalidPrivateKey(error.localizedDescription)
            }

            switch detectedType {
            case .ed25519:
                do {
                    _ = try Curve25519.Signing.PrivateKey(
                        sshEd25519: normalized,
                        decryptionKey: decryptionData
                    )
                } catch {
                    throw HostStoreError.invalidPrivateKey("Failed to parse OpenSSH Ed25519 key: \(error)")
                }
                return (normalized, .openSSHEd25519)

            case .rsa:
                do {
                    _ = try Insecure.RSA.PrivateKey(
                        sshRsa: normalized,
                        decryptionKey: decryptionData
                    )
                } catch {
                    throw HostStoreError.invalidPrivateKey("Failed to parse OpenSSH RSA key: \(error)")
                }
                return (normalized, .openSSHRSA)

            case .ecdsaP256, .ecdsaP384, .ecdsaP521:
                return (normalized, .openSSHECDSA)

            default:
                throw HostStoreError.invalidPrivateKey("Unsupported OpenSSH key type '\(detectedType.rawValue)'.")
            }
        }

        if normalized.hasPrefix("-----BEGIN PRIVATE KEY-----") &&
            normalized.hasSuffix("-----END PRIVATE KEY-----") {
            if (try? P256.Signing.PrivateKey(pemRepresentation: normalized)) != nil ||
                (try? P384.Signing.PrivateKey(pemRepresentation: normalized)) != nil ||
                (try? P521.Signing.PrivateKey(pemRepresentation: normalized)) != nil {
                return (normalized, .pemECDSA)
            }

            if (try? extractPKCS8Ed25519Key(fromPEM: normalized)) != nil {
                return (normalized, .pemPKCS8Ed25519)
            }

            throw HostStoreError.invalidPrivateKey("Unsupported or corrupted PKCS#8 PEM private key.")
        }

        if normalized.hasPrefix("-----BEGIN EC PRIVATE KEY-----") &&
            normalized.hasSuffix("-----END EC PRIVATE KEY-----") {
            if (try? P256.Signing.PrivateKey(pemRepresentation: normalized)) != nil ||
                (try? P384.Signing.PrivateKey(pemRepresentation: normalized)) != nil ||
                (try? P521.Signing.PrivateKey(pemRepresentation: normalized)) != nil {
                return (normalized, .pemECDSA)
            }
            throw HostStoreError.invalidPrivateKey("Failed to parse EC PEM private key.")
        }

        if normalized.hasPrefix("-----BEGIN RSA PRIVATE KEY-----") &&
            normalized.hasSuffix("-----END RSA PRIVATE KEY-----") {
            guard let der = extractPEMBody(
                normalized,
                header: "-----BEGIN RSA PRIVATE KEY-----",
                footer: "-----END RSA PRIVATE KEY-----"
            ), der.first == 0x30, der.count >= 32 else {
                throw HostStoreError.invalidPrivateKey("Malformed RSA PEM private key.")
            }
            return (normalized, .pemRSA)
        }

        throw HostStoreError.invalidPrivateKey("Unrecognized private key header. Expected OpenSSH or PEM format.")
    }

    /// Extracts an Ed25519 `Curve25519.Signing.PrivateKey` from a standard PKCS#8 PEM (`OID 1.3.101.112`).
    public static func extractPKCS8Ed25519Key(fromPEM pem: String) throws -> Curve25519.Signing.PrivateKey {
        guard let der = extractPEMBody(
            pem,
            header: "-----BEGIN PRIVATE KEY-----",
            footer: "-----END PRIVATE KEY-----"
        ) else {
            throw HostStoreError.invalidPrivateKey("Invalid PKCS#8 PEM base64 payload.")
        }

        // Standard RFC 8410 PKCS#8 Ed25519 DER prefix (16 bytes) followed by 32-byte raw seed.
        // 30 2e 02 01 00 30 05 06 03 2b 65 70 04 22 04 20 <32-byte seed>
        let ed25519OID: [UInt8] = [0x06, 0x03, 0x2B, 0x65, 0x70]
        let bytes = Array(der)
        guard bytes.count >= 48 else {
            throw HostStoreError.invalidPrivateKey("PKCS#8 Ed25519 DER payload too short.")
        }

        // Locate OID 1.3.101.112 and the inner OCTET STRING `04 20 <32 bytes>`
        var oidFound = false
        for idx in 0...(bytes.count - ed25519OID.count) {
            if Array(bytes[idx..<(idx + ed25519OID.count)]) == ed25519OID {
                oidFound = true
                break
            }
        }
        guard oidFound else {
            throw HostStoreError.invalidPrivateKey("PKCS#8 key does not contain Ed25519 OID.")
        }

        // Inner private key OCTET STRING of length 32 (`0x04, 0x20`) at the tail
        let seedStart = bytes.count - 32
        guard seedStart >= 2, bytes[seedStart - 2] == 0x04, bytes[seedStart - 1] == 0x20 else {
            throw HostStoreError.invalidPrivateKey("PKCS#8 Ed25519 key missing 32-byte seed.")
        }

        let seed = Data(bytes[seedStart..<bytes.count])
        return try Curve25519.Signing.PrivateKey(rawRepresentation: seed)
    }

    private static func extractPEMBody(_ pem: String, header: String, footer: String) -> Data? {
        guard pem.hasPrefix(header), pem.hasSuffix(footer) else {
            return nil
        }
        let body = pem
            .dropFirst(header.count)
            .dropLast(footer.count)
            .replacingOccurrences(of: "\n", with: "")
            .replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "\t", with: "")
        guard !body.isEmpty else { return nil }
        return Data(base64Encoded: body)
    }
}

/// Keychain-backed store for `HostProfile` records, generated/imported SSH keys, and passwords.
public final class KeychainHostStore: HostStoreProtocol {
    public enum ServiceNamespace {
        public static let hosts = "com.pocketshell.hosts"
        public static let privateKeys = "com.pocketshell.keys.private"
        public static let publicKeys = "com.pocketshell.keys.public"
        public static let keyPassphrases = "com.pocketshell.keys.passphrase"
        public static let passwords = "com.pocketshell.passwords"
    }

    private static let hostsAccount = "profiles.v1"

    private let backend: any KeychainBackendProtocol
    private let mutationLock = OSAllocatedUnfairLock()

    public init(backend: any KeychainBackendProtocol = SecurityKeychainBackend()) {
        self.backend = backend
    }

    // MARK: - Host Profiles CRUD

    public func loadHosts() throws -> [HostProfile] {
        try mutationLock.withLock {
            try loadHostsUnlocked()
        }
    }

    public func saveHost(_ host: HostProfile) throws {
        try mutationLock.withLock {
            var hosts = try loadHostsUnlocked()
            if let existingIndex = hosts.firstIndex(where: { $0.id == host.id }) {
                hosts[existingIndex] = host
            } else {
                hosts.append(host)
            }
            try persistHostsUnlocked(hosts)
        }
    }

    public func deleteHost(id: UUID) throws {
        try mutationLock.withLock {
            var hosts = try loadHostsUnlocked()
            let originalCount = hosts.count
            hosts.removeAll { $0.id == id }
            guard hosts.count != originalCount else {
                throw HostStoreError.hostNotFound(id)
            }
            try persistHostsUnlocked(hosts)
        }
    }

    @discardableResult
    public func seedDefaultPresetsIfEmpty() throws -> [HostProfile] {
        try mutationLock.withLock {
            let existing = try loadHostsUnlocked()
            if !existing.isEmpty {
                return existing
            }
            let presets = HostProfile.defaultPresets()
            try persistHostsUnlocked(presets)
            return presets
        }
    }

    private func loadHostsUnlocked() throws -> [HostProfile] {
        guard let data = try backend.load(service: ServiceNamespace.hosts, account: Self.hostsAccount) else {
            return []
        }
        do {
            return try JSONDecoder().decode([HostProfile].self, from: data)
        } catch {
            throw HostStoreError.decodingFailed
        }
    }

    private func persistHostsUnlocked(_ hosts: [HostProfile]) throws {
        let data: Data
        do {
            data = try JSONEncoder().encode(hosts)
        } catch {
            throw HostStoreError.encodingFailed
        }
        try backend.save(data, service: ServiceNamespace.hosts, account: Self.hostsAccount)
    }

    // MARK: - SSH Keys

    public func generateEd25519KeyPair(
        keyID: String,
        comment: String = "pocketshell"
    ) throws -> GeneratedSSHKeyPair {
        let privateKey = Curve25519.Signing.PrivateKey()
        let publicKeyRaw = privateKey.publicKey.rawRepresentation
        let wireBlob = OpenSSHPublicKeyFormatter.ed25519WireBlob(publicKeyRawRepresentation: publicKeyRaw)
        let openSSHPublicKey = OpenSSHPublicKeyFormatter.formatEd25519(
            publicKeyRawRepresentation: publicKeyRaw,
            comment: comment
        )
        let fingerprint = OpenSSHPublicKeyFormatter.sha256Fingerprint(of: wireBlob)

        try backend.save(
            privateKey.rawRepresentation,
            service: ServiceNamespace.privateKeys,
            account: keyID
        )
        try backend.save(
            Data(openSSHPublicKey.utf8),
            service: ServiceNamespace.publicKeys,
            account: keyID
        )
        try backend.delete(
            service: ServiceNamespace.keyPassphrases,
            account: keyID
        )

        return GeneratedSSHKeyPair(
            keyID: keyID,
            openSSHPublicKey: openSSHPublicKey,
            fingerprintSHA256: fingerprint
        )
    }

    public func loadOpenSSHPublicKey(keyID: String) throws -> String? {
        guard let data = try backend.load(service: ServiceNamespace.publicKeys, account: keyID) else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }

    public func loadPrivateKeyMaterial(keyID: String) throws -> Data? {
        try backend.load(service: ServiceNamespace.privateKeys, account: keyID)
    }

    public func loadPrivateKeyPassphrase(keyID: String) throws -> String? {
        guard let data = try backend.load(service: ServiceNamespace.keyPassphrases, account: keyID) else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }

    public func importPrivateKey(
        _ pemOrOpenSSH: String,
        keyID: String,
        passphrase: String? = nil
    ) throws -> ImportedSSHKey {
        let validated = try PrivateKeyParser.validate(pemOrOpenSSH, passphrase: passphrase)

        try backend.save(
            Data(validated.normalized.utf8),
            service: ServiceNamespace.privateKeys,
            account: keyID
        )

        if let passphrase, !passphrase.isEmpty {
            try backend.save(
                Data(passphrase.utf8),
                service: ServiceNamespace.keyPassphrases,
                account: keyID
            )
        } else {
            try backend.delete(
                service: ServiceNamespace.keyPassphrases,
                account: keyID
            )
        }

        // Derive OpenSSH public key if the imported key is an Ed25519 key
        let decryptionData = passphrase.flatMap { $0.isEmpty ? nil : Data($0.utf8) }
        if validated.format == .openSSHEd25519,
           let edKey = try? Curve25519.Signing.PrivateKey(
               sshEd25519: validated.normalized,
               decryptionKey: decryptionData
           ) {
            let pub = OpenSSHPublicKeyFormatter.formatEd25519(
                publicKeyRawRepresentation: edKey.publicKey.rawRepresentation
            )
            try backend.save(Data(pub.utf8), service: ServiceNamespace.publicKeys, account: keyID)
        } else if validated.format == .pemPKCS8Ed25519,
                  let edKey = try? PrivateKeyParser.extractPKCS8Ed25519Key(fromPEM: validated.normalized) {
            let pub = OpenSSHPublicKeyFormatter.formatEd25519(
                publicKeyRawRepresentation: edKey.publicKey.rawRepresentation
            )
            try backend.save(Data(pub.utf8), service: ServiceNamespace.publicKeys, account: keyID)
        }

        return ImportedSSHKey(keyID: keyID, format: validated.format)
    }

    public func deleteKey(keyID: String) throws {
        try backend.delete(service: ServiceNamespace.privateKeys, account: keyID)
        try backend.delete(service: ServiceNamespace.publicKeys, account: keyID)
        try backend.delete(service: ServiceNamespace.keyPassphrases, account: keyID)
    }

    // MARK: - Passwords

    public func savePassword(_ password: String, secretID: String) throws {
        try backend.save(
            Data(password.utf8),
            service: ServiceNamespace.passwords,
            account: secretID
        )
    }

    public func loadPassword(secretID: String) throws -> String? {
        guard let data = try backend.load(service: ServiceNamespace.passwords, account: secretID) else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }

    public func deletePassword(secretID: String) throws {
        try backend.delete(service: ServiceNamespace.passwords, account: secretID)
    }
}
