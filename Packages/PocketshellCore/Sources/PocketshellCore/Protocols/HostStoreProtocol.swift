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
    case pemECDSA
    case pemPKCS8Ed25519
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
                throw HostStoreError.invalidPrivateKey(
                    "OpenSSH ECDSA keys ('\(detectedType.rawValue)') are not supported. Use an OpenSSH Ed25519/RSA key or PEM ECDSA/Ed25519 key."
                )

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
            throw HostStoreError.invalidPrivateKey(
                "PKCS#1 RSA PEM keys are not supported. Convert to OpenSSH format or import an Ed25519 key."
            )
        }

        throw HostStoreError.invalidPrivateKey("Unrecognized private key header. Expected OpenSSH or PEM format.")
    }

    /// Extracts an Ed25519 `Curve25519.Signing.PrivateKey` from an RFC 5958 / RFC 8410 PKCS#8 PEM (`OID 1.3.101.112`), supporting both v1 and v2 encodings.
    public static func extractPKCS8Ed25519Key(fromPEM pem: String) throws -> Curve25519.Signing.PrivateKey {
        guard let der = extractPEMBody(
            pem,
            header: "-----BEGIN PRIVATE KEY-----",
            footer: "-----END PRIVATE KEY-----"
        ) else {
            throw HostStoreError.invalidPrivateKey("Invalid PKCS#8 PEM base64 payload.")
        }

        let bytes = Array(der)
        var outerOffset = 0
        guard let outer = readDERElement(from: bytes, at: &outerOffset),
              outer.tag == 0x30,
              outerOffset == bytes.count else {
            throw HostStoreError.invalidPrivateKey("Malformed PKCS#8 DER envelope.")
        }

        let sequenceBytes = Array(outer.content)
        var offset = 0

        guard let versionElement = readDERElement(from: sequenceBytes, at: &offset),
              versionElement.tag == 0x02,
              versionElement.content.count == 1,
              let version = versionElement.content.first,
              version == 0x00 || version == 0x01 else {
            throw HostStoreError.invalidPrivateKey("Unsupported PKCS#8 version.")
        }

        guard let algorithmElement = readDERElement(from: sequenceBytes, at: &offset),
              algorithmElement.tag == 0x30 else {
            throw HostStoreError.invalidPrivateKey("Missing PKCS#8 AlgorithmIdentifier.")
        }

        let algBytes = Array(algorithmElement.content)
        var algOffset = 0
        let ed25519OIDValue: [UInt8] = [0x2B, 0x65, 0x70]
        guard let oidElement = readDERElement(from: algBytes, at: &algOffset),
              oidElement.tag == 0x06,
              Array(oidElement.content) == ed25519OIDValue,
              algOffset == algBytes.count else {
            throw HostStoreError.invalidPrivateKey("PKCS#8 key does not contain Ed25519 OID.")
        }

        guard let privateKeyElement = readDERElement(from: sequenceBytes, at: &offset),
              privateKeyElement.tag == 0x04 else {
            throw HostStoreError.invalidPrivateKey("PKCS#8 Ed25519 key missing privateKey OCTET STRING.")
        }

        let innerBytes = Array(privateKeyElement.content)
        var innerOffset = 0
        guard let seedElement = readDERElement(from: innerBytes, at: &innerOffset),
              seedElement.tag == 0x04,
              seedElement.content.count == 32,
              innerOffset == innerBytes.count else {
            throw HostStoreError.invalidPrivateKey("PKCS#8 Ed25519 key missing 32-byte seed.")
        }

        if offset < sequenceBytes.count {
            guard version == 0x01 else {
                throw HostStoreError.invalidPrivateKey("Unexpected trailing bytes in PKCS#8 v1 Ed25519 key.")
            }
            while offset < sequenceBytes.count {
                guard let trailing = readDERElement(from: sequenceBytes, at: &offset),
                      trailing.tag == 0xA0 || trailing.tag == 0x81 || trailing.tag == 0xA1 else {
                    throw HostStoreError.invalidPrivateKey("Malformed optional field in PKCS#8 v2 Ed25519 key.")
                }
            }
        }

        return try Curve25519.Signing.PrivateKey(rawRepresentation: Data(seedElement.content))
    }

    private static func readDERElement(
        from bytes: [UInt8],
        at offset: inout Int
    ) -> (tag: UInt8, content: ArraySlice<UInt8>)? {
        guard offset < bytes.count else { return nil }
        let tag = bytes[offset]
        offset += 1
        guard offset < bytes.count else { return nil }
        let firstLengthByte = bytes[offset]
        offset += 1

        let length: Int
        if firstLengthByte & 0x80 == 0 {
            length = Int(firstLengthByte)
        } else {
            let countBytes = Int(firstLengthByte & 0x7F)
            guard countBytes > 0, countBytes <= 4, offset + countBytes <= bytes.count else {
                return nil
            }
            var decoded = 0
            for _ in 0..<countBytes {
                decoded = (decoded << 8) | Int(bytes[offset])
                offset += 1
            }
            length = decoded
        }

        guard length >= 0, offset + length <= bytes.count else { return nil }
        let content = bytes[offset..<(offset + length)]
        offset += length
        return (tag, content)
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

        try mutationLock.withLock {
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
        }

        return GeneratedSSHKeyPair(
            keyID: keyID,
            openSSHPublicKey: openSSHPublicKey,
            fingerprintSHA256: fingerprint
        )
    }

    public func loadOpenSSHPublicKey(keyID: String) throws -> String? {
        try mutationLock.withLock {
            guard let data = try backend.load(service: ServiceNamespace.publicKeys, account: keyID) else {
                return nil
            }
            return String(data: data, encoding: .utf8)
        }
    }

    public func loadPrivateKeyMaterial(keyID: String) throws -> Data? {
        try mutationLock.withLock {
            try backend.load(service: ServiceNamespace.privateKeys, account: keyID)
        }
    }

    public func loadPrivateKeyPassphrase(keyID: String) throws -> String? {
        try mutationLock.withLock {
            guard let data = try backend.load(service: ServiceNamespace.keyPassphrases, account: keyID) else {
                return nil
            }
            return String(data: data, encoding: .utf8)
        }
    }

    public func importPrivateKey(
        _ pemOrOpenSSH: String,
        keyID: String,
        passphrase: String? = nil
    ) throws -> ImportedSSHKey {
        let validated = try PrivateKeyParser.validate(pemOrOpenSSH, passphrase: passphrase)

        let decryptionData = passphrase.flatMap { $0.isEmpty ? nil : Data($0.utf8) }
        let derivedPublicKey: String?
        if validated.format == .openSSHEd25519,
           let edKey = try? Curve25519.Signing.PrivateKey(
               sshEd25519: validated.normalized,
               decryptionKey: decryptionData
           ) {
            derivedPublicKey = OpenSSHPublicKeyFormatter.formatEd25519(
                publicKeyRawRepresentation: edKey.publicKey.rawRepresentation
            )
        } else if validated.format == .pemPKCS8Ed25519,
                  let edKey = try? PrivateKeyParser.extractPKCS8Ed25519Key(fromPEM: validated.normalized) {
            derivedPublicKey = OpenSSHPublicKeyFormatter.formatEd25519(
                publicKeyRawRepresentation: edKey.publicKey.rawRepresentation
            )
        } else {
            derivedPublicKey = nil
        }

        try mutationLock.withLock {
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

            if let derivedPublicKey {
                try backend.save(
                    Data(derivedPublicKey.utf8),
                    service: ServiceNamespace.publicKeys,
                    account: keyID
                )
            } else {
                try backend.delete(
                    service: ServiceNamespace.publicKeys,
                    account: keyID
                )
            }
        }

        return ImportedSSHKey(keyID: keyID, format: validated.format)
    }

    public func deleteKey(keyID: String) throws {
        try mutationLock.withLock {
            try backend.delete(service: ServiceNamespace.privateKeys, account: keyID)
            try backend.delete(service: ServiceNamespace.publicKeys, account: keyID)
            try backend.delete(service: ServiceNamespace.keyPassphrases, account: keyID)
        }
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
