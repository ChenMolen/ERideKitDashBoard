import Foundation
import ERideDomain

/// Thread-safe in-memory `SecretStoreProtocol` with deterministic fault injection for opaque-box E2E tests.
/// Named `E2EFaultSecretStore` to avoid colliding with `ERideCore.InMemorySecretStore`.
public final class E2EFaultSecretStore: SecretStoreProtocol, @unchecked Sendable {
    private struct ProfileKey: Hashable {
        let profileID: UUID
        let pluginID: String
        let key: String
    }

    private struct GlobalKey: Hashable {
        let scope: String
        let key: String
    }

    private enum StoredEntry {
        case data(Data)
        case corrupted(reason: String)
    }

    private let lock = NSLock()
    private var profileEntries: [ProfileKey: StoredEntry] = [:]
    private var globalEntries: [GlobalKey: StoredEntry] = [:]

    public init() {}

    // MARK: - SecretStoreProtocol (Profile Scope)

    public func loadProfileSecret(profileID: UUID, pluginID: String, key: String) -> CredentialLoadResult<Data> {
        lock.lock()
        defer { lock.unlock() }
        let lookup = ProfileKey(profileID: profileID, pluginID: pluginID, key: key)
        guard let entry = profileEntries[lookup] else {
            return .notConfigured
        }
        switch entry {
        case .data(let payload):
            return .loaded(payload)
        case .corrupted(let reason):
            return .corrupted(reason: reason)
        }
    }

    public func saveProfileSecret(_ data: Data, profileID: UUID, pluginID: String, key: String) throws {
        lock.lock()
        defer { lock.unlock() }
        let lookup = ProfileKey(profileID: profileID, pluginID: pluginID, key: key)
        profileEntries[lookup] = .data(data)
    }

    public func deleteProfileSecret(profileID: UUID, pluginID: String, key: String) throws {
        lock.lock()
        defer { lock.unlock() }
        let lookup = ProfileKey(profileID: profileID, pluginID: pluginID, key: key)
        profileEntries.removeValue(forKey: lookup)
    }

    // MARK: - SecretStoreProtocol (Global Scope)

    public func loadGlobalSecret(scope: String, key: String) -> CredentialLoadResult<Data> {
        lock.lock()
        defer { lock.unlock() }
        let lookup = GlobalKey(scope: scope, key: key)
        guard let entry = globalEntries[lookup] else {
            return .notConfigured
        }
        switch entry {
        case .data(let payload):
            return .loaded(payload)
        case .corrupted(let reason):
            return .corrupted(reason: reason)
        }
    }

    public func saveGlobalSecret(_ data: Data, scope: String, key: String) throws {
        lock.lock()
        defer { lock.unlock() }
        let lookup = GlobalKey(scope: scope, key: key)
        globalEntries[lookup] = .data(data)
    }

    public func deleteGlobalSecret(scope: String, key: String) throws {
        lock.lock()
        defer { lock.unlock() }
        let lookup = GlobalKey(scope: scope, key: key)
        globalEntries.removeValue(forKey: lookup)
    }

    // MARK: - Deterministic Fault Injection & Test Helpers

    public func injectCorruptProfilePayload(
        profileID: UUID,
        pluginID: String,
        key: String,
        reason: String = "Injected corrupt profile secret payload"
    ) {
        lock.lock()
        defer { lock.unlock() }
        let lookup = ProfileKey(profileID: profileID, pluginID: pluginID, key: key)
        profileEntries[lookup] = .corrupted(reason: reason)
    }

    public func injectCorruptGlobalPayload(
        scope: String,
        key: String,
        reason: String = "Injected corrupt global secret payload"
    ) {
        lock.lock()
        defer { lock.unlock() }
        let lookup = GlobalKey(scope: scope, key: key)
        globalEntries[lookup] = .corrupted(reason: reason)
    }

    public func clearAll() {
        lock.lock()
        defer { lock.unlock() }
        profileEntries.removeAll()
        globalEntries.removeAll()
    }

    public var profileSecretCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return profileEntries.count
    }

    public var globalSecretCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return globalEntries.count
    }
}
