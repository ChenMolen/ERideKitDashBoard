import Foundation
import Security
import ERideDomain

public enum ScopedKeychainError: Error, Equatable, Sendable {
    case osStatus(Int32)
    case invalidPayload
}

/// Scoped Keychain credential store separating per-(profileID, pluginID) and global secrets.
public final class ScopedKeychainStore: SecretStoreProtocol, @unchecked Sendable {
    public static func profileService(profileID: UUID, pluginID: String) -> String {
        "com.eridekit.dashboard.profile.\(profileID.uuidString).\(pluginID)"
    }

    public static func globalService(scope: String) -> String {
        "com.eridekit.dashboard.global.\(scope)"
    }

    public init() {}

    public func loadProfileSecret(profileID: UUID, pluginID: String, key: String) -> CredentialLoadResult<Data> {
        loadSecret(service: Self.profileService(profileID: profileID, pluginID: pluginID), account: key)
    }

    public func saveProfileSecret(_ data: Data, profileID: UUID, pluginID: String, key: String) throws {
        try saveSecret(data, service: Self.profileService(profileID: profileID, pluginID: pluginID), account: key)
    }

    public func deleteProfileSecret(profileID: UUID, pluginID: String, key: String) throws {
        try deleteSecret(service: Self.profileService(profileID: profileID, pluginID: pluginID), account: key)
    }

    public func loadGlobalSecret(scope: String, key: String) -> CredentialLoadResult<Data> {
        loadSecret(service: Self.globalService(scope: scope), account: key)
    }

    public func saveGlobalSecret(_ data: Data, scope: String, key: String) throws {
        try saveSecret(data, service: Self.globalService(scope: scope), account: key)
    }

    public func deleteGlobalSecret(scope: String, key: String) throws {
        try deleteSecret(service: Self.globalService(scope: scope), account: key)
    }

    private func loadSecret(service: String, account: String) -> CredentialLoadResult<Data> {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        switch status {
        case errSecItemNotFound:
            return .notConfigured
        case errSecSuccess:
            guard let data = result as? Data else {
                return .corrupted(reason: "Keychain payload is not Data")
            }
            return .loaded(data)
        default:
            return .corrupted(reason: "Keychain read failed (OSStatus \(status))")
        }
    }

    private func saveSecret(_ data: Data, service: String, account: String) throws {
        let baseQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        let deleteStatus = SecItemDelete(baseQuery as CFDictionary)
        if deleteStatus != errSecSuccess && deleteStatus != errSecItemNotFound {
            throw ScopedKeychainError.osStatus(deleteStatus)
        }
        var addQuery = baseQuery
        addQuery[kSecValueData as String] = data
        addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
        if addStatus != errSecSuccess {
            throw ScopedKeychainError.osStatus(addStatus)
        }
    }

    private func deleteSecret(service: String, account: String) throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        let status = SecItemDelete(query as CFDictionary)
        if status != errSecSuccess && status != errSecItemNotFound {
            throw ScopedKeychainError.osStatus(status)
        }
    }
}

/// Deterministic in-memory `SecretStoreProtocol` for macOS unit tests without OS Keychain prompts.
public final class InMemorySecretStore: SecretStoreProtocol, @unchecked Sendable {
    private struct SecretKey: Hashable {
        let service: String
        let account: String
    }

    private enum StoredValue {
        case data(Data)
        case corrupted(String)
    }

    private let lock = NSLock()
    private var storage: [SecretKey: StoredValue] = [:]

    public init() {}

    public func loadProfileSecret(profileID: UUID, pluginID: String, key: String) -> CredentialLoadResult<Data> {
        load(service: ScopedKeychainStore.profileService(profileID: profileID, pluginID: pluginID), account: key)
    }

    public func saveProfileSecret(_ data: Data, profileID: UUID, pluginID: String, key: String) throws {
        save(data, service: ScopedKeychainStore.profileService(profileID: profileID, pluginID: pluginID), account: key)
    }

    public func deleteProfileSecret(profileID: UUID, pluginID: String, key: String) throws {
        delete(service: ScopedKeychainStore.profileService(profileID: profileID, pluginID: pluginID), account: key)
    }

    public func loadGlobalSecret(scope: String, key: String) -> CredentialLoadResult<Data> {
        load(service: ScopedKeychainStore.globalService(scope: scope), account: key)
    }

    public func saveGlobalSecret(_ data: Data, scope: String, key: String) throws {
        save(data, service: ScopedKeychainStore.globalService(scope: scope), account: key)
    }

    public func deleteGlobalSecret(scope: String, key: String) throws {
        delete(service: ScopedKeychainStore.globalService(scope: scope), account: key)
    }

    public func injectCorruptedProfileSecret(profileID: UUID, pluginID: String, key: String, reason: String) {
        let service = ScopedKeychainStore.profileService(profileID: profileID, pluginID: pluginID)
        lock.withLock {
            storage[SecretKey(service: service, account: key)] = .corrupted(reason)
        }
    }

    public func injectCorruptedGlobalSecret(scope: String, key: String, reason: String) {
        let service = ScopedKeychainStore.globalService(scope: scope)
        lock.withLock {
            storage[SecretKey(service: service, account: key)] = .corrupted(reason)
        }
    }

    public func storedServices() -> Set<String> {
        lock.withLock { Set(storage.keys.map(\.service)) }
    }

    private func load(service: String, account: String) -> CredentialLoadResult<Data> {
        lock.withLock {
            switch storage[SecretKey(service: service, account: account)] {
            case .none:
                return .notConfigured
            case .data(let data):
                return .loaded(data)
            case .corrupted(let reason):
                return .corrupted(reason: reason)
            }
        }
    }

    private func save(_ data: Data, service: String, account: String) {
        lock.withLock {
            storage[SecretKey(service: service, account: account)] = .data(data)
        }
    }

    private func delete(service: String, account: String) {
        _ = lock.withLock {
            storage.removeValue(forKey: SecretKey(service: service, account: account))
        }
    }
}
