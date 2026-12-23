import CryptoKit
import Foundation
import os

/// Persisted SSH host public key record for Trust-On-First-Use (TOFU) verification.
public struct KnownHostKeyRecord: Codable, Equatable, Hashable, Sendable {
    public let hostKeyIdentifier: String
    public let algorithm: String
    public let publicKeyWireData: Data
    public let fingerprintSHA256: String
    public let trustedAt: Date

    public init(
        hostKeyIdentifier: String,
        algorithm: String,
        publicKeyWireData: Data,
        fingerprintSHA256: String,
        trustedAt: Date = Date()
    ) {
        self.hostKeyIdentifier = hostKeyIdentifier
        self.algorithm = algorithm
        self.publicKeyWireData = publicKeyWireData
        self.fingerprintSHA256 = fingerprintSHA256
        self.trustedAt = trustedAt
    }
}

/// Interactive challenge emitted when an SSH server presents an unknown or changed host key.
public struct HostKeyChallenge: Identifiable, Equatable, Hashable, Sendable {
    public enum Kind: Equatable, Hashable, Sendable {
        case unknownHost
        case hostKeyMismatch(previousFingerprintSHA256: String, previousAlgorithm: String)
    }

    public let id: UUID
    public let hostname: String
    public let port: Int
    public let algorithm: String
    public let fingerprintSHA256: String
    public let publicKeyWireData: Data
    public let kind: Kind

    public var isMismatch: Bool {
        if case .hostKeyMismatch = kind {
            return true
        }
        return false
    }

    public init(
        id: UUID = UUID(),
        hostname: String,
        port: Int,
        algorithm: String,
        fingerprintSHA256: String,
        publicKeyWireData: Data,
        kind: Kind
    ) {
        self.id = id
        self.hostname = hostname
        self.port = port
        self.algorithm = algorithm
        self.fingerprintSHA256 = fingerprintSHA256
        self.publicKeyWireData = publicKeyWireData
        self.kind = kind
    }
}

/// User decision in response to an SSH host-key trust challenge.
public enum HostKeyTrustDecision: Equatable, Hashable, Sendable {
    case reject
    case trustAndSave
}

public typealias HostKeyChallengeHandler = @Sendable (HostKeyChallenge) async -> HostKeyTrustDecision

/// Errors raised when SSH host key verification fails closed.
public enum HostKeyVerificationError: Error, Equatable, LocalizedError, Sendable {
    case untrustedUnknownHost(hostname: String, port: Int, fingerprintSHA256: String)
    case hostKeyMismatch(
        hostname: String,
        port: Int,
        expectedFingerprintSHA256: String,
        presentedFingerprintSHA256: String
    )
    case storageFailed(String)

    public var errorDescription: String? {
        switch self {
        case .untrustedUnknownHost(let hostname, let port, let fingerprint):
            return "Host key for \(hostname):\(port) (\(fingerprint)) was not trusted."
        case .hostKeyMismatch(let hostname, let port, let expected, let presented):
            return "Host key changed for \(hostname):\(port). Expected \(expected), received \(presented)."
        case .storageFailed(let detail):
            return "Failed to access known_hosts storage: \(detail)"
        }
    }
}

/// Persistence contract for TOFU pinned SSH host keys.
public protocol KnownHostsStoreProtocol: Sendable {
    func loadHostKey(hostname: String, port: Int) throws -> KnownHostKeyRecord?
    func saveHostKey(_ record: KnownHostKeyRecord, hostname: String, port: Int) throws
    func deleteHostKey(hostname: String, port: Int) throws
}

/// Keychain-backed `known_hosts` store using standard `kSecClassGenericPassword`.
public final class KeychainKnownHostsStore: KnownHostsStoreProtocol {
    public static let serviceNamespace = "com.pocketshell.known_hosts"

    private let backend: any KeychainBackendProtocol
    private let mutationLock = OSAllocatedUnfairLock()

    public init(backend: any KeychainBackendProtocol = SecurityKeychainBackend()) {
        self.backend = backend
    }

    public static func accountKey(hostname: String, port: Int) -> String {
        let normalized = hostname.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let formattedHost: String
        if normalized.contains(":"), !(normalized.hasPrefix("[") && normalized.hasSuffix("]")) {
            formattedHost = "[\(normalized)]"
        } else {
            formattedHost = normalized
        }
        return "\(formattedHost):\(port)"
    }

    public func loadHostKey(hostname: String, port: Int) throws -> KnownHostKeyRecord? {
        let account = Self.accountKey(hostname: hostname, port: port)
        return try mutationLock.withLock {
            guard let data = try backend.load(service: Self.serviceNamespace, account: account) else {
                return nil
            }
            return try JSONDecoder().decode(KnownHostKeyRecord.self, from: data)
        }
    }

    public func saveHostKey(_ record: KnownHostKeyRecord, hostname: String, port: Int) throws {
        let account = Self.accountKey(hostname: hostname, port: port)
        let data = try JSONEncoder().encode(record)
        try mutationLock.withLock {
            try backend.save(data, service: Self.serviceNamespace, account: account)
        }
    }

    public func deleteHostKey(hostname: String, port: Int) throws {
        let account = Self.accountKey(hostname: hostname, port: port)
        try mutationLock.withLock {
            try backend.delete(service: Self.serviceNamespace, account: account)
        }
    }
}

/// Trust-On-First-Use SSH host key verifier backed by `KnownHostsStoreProtocol`.
public struct TOFUHostKeyVerifier: Sendable {
    private let store: any KnownHostsStoreProtocol
    private let challengeHandler: HostKeyChallengeHandler?

    public init(
        store: any KnownHostsStoreProtocol,
        challengeHandler: HostKeyChallengeHandler? = nil
    ) {
        self.store = store
        self.challengeHandler = challengeHandler
    }

    public func verify(
        hostname: String,
        port: Int,
        algorithm: String,
        publicKeyWireData: Data
    ) async throws {
        let presentedFingerprint = OpenSSHPublicKeyFormatter.sha256Fingerprint(of: publicKeyWireData)
        let hostIdentifier = KeychainKnownHostsStore.accountKey(hostname: hostname, port: port)

        let existing: KnownHostKeyRecord?
        do {
            existing = try store.loadHostKey(hostname: hostname, port: port)
        } catch {
            throw HostKeyVerificationError.storageFailed(error.localizedDescription)
        }

        if let existing {
            if existing.publicKeyWireData == publicKeyWireData && existing.algorithm == algorithm {
                return
            }

            guard let challengeHandler else {
                throw HostKeyVerificationError.hostKeyMismatch(
                    hostname: hostname,
                    port: port,
                    expectedFingerprintSHA256: existing.fingerprintSHA256,
                    presentedFingerprintSHA256: presentedFingerprint
                )
            }

            let challenge = HostKeyChallenge(
                hostname: hostname,
                port: port,
                algorithm: algorithm,
                fingerprintSHA256: presentedFingerprint,
                publicKeyWireData: publicKeyWireData,
                kind: .hostKeyMismatch(
                    previousFingerprintSHA256: existing.fingerprintSHA256,
                    previousAlgorithm: existing.algorithm
                )
            )

            try Task.checkCancellation()
            let decision = await challengeHandler(challenge)
            try Task.checkCancellation()
            guard decision == .trustAndSave else {
                throw HostKeyVerificationError.hostKeyMismatch(
                    hostname: hostname,
                    port: port,
                    expectedFingerprintSHA256: existing.fingerprintSHA256,
                    presentedFingerprintSHA256: presentedFingerprint
                )
            }

            let updated = KnownHostKeyRecord(
                hostKeyIdentifier: hostIdentifier,
                algorithm: algorithm,
                publicKeyWireData: publicKeyWireData,
                fingerprintSHA256: presentedFingerprint
            )
            do {
                try store.saveHostKey(updated, hostname: hostname, port: port)
            } catch {
                throw HostKeyVerificationError.storageFailed(error.localizedDescription)
            }
            return
        }

        guard let challengeHandler else {
            throw HostKeyVerificationError.untrustedUnknownHost(
                hostname: hostname,
                port: port,
                fingerprintSHA256: presentedFingerprint
            )
        }

        let challenge = HostKeyChallenge(
            hostname: hostname,
            port: port,
            algorithm: algorithm,
            fingerprintSHA256: presentedFingerprint,
            publicKeyWireData: publicKeyWireData,
            kind: .unknownHost
        )

        try Task.checkCancellation()
        let decision = await challengeHandler(challenge)
        try Task.checkCancellation()
        guard decision == .trustAndSave else {
            throw HostKeyVerificationError.untrustedUnknownHost(
                hostname: hostname,
                port: port,
                fingerprintSHA256: presentedFingerprint
            )
        }

        let record = KnownHostKeyRecord(
            hostKeyIdentifier: hostIdentifier,
            algorithm: algorithm,
            publicKeyWireData: publicKeyWireData,
            fingerprintSHA256: presentedFingerprint
        )
        do {
            try store.saveHostKey(record, hostname: hostname, port: port)
        } catch {
            throw HostKeyVerificationError.storageFailed(error.localizedDescription)
        }
    }
}
