import Foundation
import os
import Security

/// Errors raised by Keychain storage backends.
public enum KeychainError: Error, Equatable, LocalizedError, Sendable {
    case itemNotFound
    case unexpectedData
    case duplicateItem
    case osStatus(Int32)

    public var errorDescription: String? {
        switch self {
        case .itemNotFound:
            return "Keychain item not found."
        case .unexpectedData:
            return "Keychain returned unexpected data."
        case .duplicateItem:
            return "Keychain item already exists."
        case .osStatus(let status):
            return "Keychain operation failed with OSStatus \(status)."
        }
    }
}

/// Abstract Keychain persistence layer for production Security.framework and deterministic tests.
public protocol KeychainBackendProtocol: Sendable {
    func save(_ data: Data, service: String, account: String) throws
    func load(service: String, account: String) throws -> Data?
    func delete(service: String, account: String) throws
    func allAccounts(service: String) throws -> [String]
}

/// Production iOS Keychain backend using standard `kSecClassGenericPassword`.
///
/// Deliberately omits `kSecAttrAccessGroup` so the single-target bundle runs cleanly
/// inside LiveContainer + SideStore without custom Keychain Access Group entitlements.
public struct SecurityKeychainBackend: KeychainBackendProtocol {
    public init() {}

    public func save(_ data: Data, service: String, account: String) throws {
        let baseQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]

        var addQuery = baseQuery
        addQuery[kSecValueData as String] = data
        addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly

        let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
        if addStatus == errSecSuccess {
            return
        }

        if addStatus == errSecDuplicateItem {
            let attributesToUpdate: [String: Any] = [
                kSecValueData as String: data
            ]
            let updateStatus = SecItemUpdate(baseQuery as CFDictionary, attributesToUpdate as CFDictionary)
            guard updateStatus == errSecSuccess else {
                throw KeychainError.osStatus(updateStatus)
            }
            return
        }

        throw KeychainError.osStatus(addStatus)
    }

    public func load(service: String, account: String) throws -> Data? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecMatchLimit as String: kSecMatchLimitOne,
            kSecReturnData as String: true
        ]

        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound {
            return nil
        }
        guard status == errSecSuccess else {
            throw KeychainError.osStatus(status)
        }
        guard let data = item as? Data else {
            throw KeychainError.unexpectedData
        }
        return data
    }

    public func delete(service: String, account: String) throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]

        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw KeychainError.osStatus(status)
        }
    }

    public func allAccounts(service: String) throws -> [String] {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecMatchLimit as String: kSecMatchLimitAll,
            kSecReturnAttributes as String: true
        ]

        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound {
            return []
        }
        guard status == errSecSuccess else {
            throw KeychainError.osStatus(status)
        }
        guard let items = result as? [[String: Any]] else {
            throw KeychainError.unexpectedData
        }
        return items.compactMap { $0[kSecAttrAccount as String] as? String }
    }
}

/// Thread-safe in-memory Keychain backend for unit tests.
public final class InMemoryKeychainBackend: KeychainBackendProtocol {
    private let storage = OSAllocatedUnfairLock(initialState: [String: [String: Data]]())

    public init() {}

    public func save(_ data: Data, service: String, account: String) throws {
        storage.withLock { map in
            var accounts = map[service, default: [:]]
            accounts[account] = data
            map[service] = accounts
        }
    }

    public func load(service: String, account: String) throws -> Data? {
        storage.withLock { map in
            map[service]?[account]
        }
    }

    public func delete(service: String, account: String) throws {
        storage.withLock { map in
            map[service]?.removeValue(forKey: account)
        }
    }

    public func allAccounts(service: String) throws -> [String] {
        storage.withLock { map in
            Array((map[service] ?? [:]).keys).sorted()
        }
    }
}
