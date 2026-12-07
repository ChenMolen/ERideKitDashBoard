import ERideDomain
import Foundation

final class LockedBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var _value: Value

    init(_ value: Value) {
        self._value = value
    }

    var value: Value {
        get { lock.withLock { _value } }
        set { lock.withLock { _value = newValue } }
    }

    @discardableResult
    func modify<T>(_ body: (inout Value) -> T) -> T {
        lock.withLock { body(&_value) }
    }
}

final class LockedCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    func increment() -> Int {
        lock.withLock {
            count += 1
            return count
        }
    }

    var value: Int {
        lock.withLock { count }
    }
}

final class MockRideLogger: RideLoggerProtocol, @unchecked Sendable {
    private let lock = NSLock()
    private var secrets: [String] = []
    private var entries: [(category: String, message: String)] = []

    func registerSecret(_ secret: String) {
        let trimmed = secret.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        lock.withLock {
            if !secrets.contains(trimmed) {
                secrets.append(trimmed)
            }
        }
    }

    func log(_ message: String, category: String) {
        let safe = redact(message)
        lock.withLock {
            entries.append((category, safe))
        }
    }

    func redact(_ text: String) -> String {
        let currentSecrets = lock.withLock { secrets }
        var out = text
        for s in currentSecrets {
            out = out.replacingOccurrences(of: s, with: "[REDACTED]")
        }
        return out
    }

    func exportText() -> String {
        lock.withLock {
            entries.map { "[\($0.category)] \($0.message)" }.joined(separator: "\n")
        }
    }

    var registeredSecrets: [String] {
        lock.withLock { secrets }
    }

    var loggedMessages: [String] {
        lock.withLock { entries.map(\.message) }
    }
}

final class MockSecretStore: SecretStoreProtocol, @unchecked Sendable {
    private let lock = NSLock()
    private var profileSecrets: [String: Data] = [:]
    private var globalSecrets: [String: Data] = [:]
    private var forcedGlobalCorruption: [String: String] = [:]

    private func profileKey(_ profileID: UUID, _ pluginID: String, _ key: String) -> String {
        "\(profileID.uuidString)::\(pluginID)::\(key)"
    }

    private func globalKey(_ scope: String, _ key: String) -> String {
        "\(scope)::\(key)"
    }

    func injectGlobalCorruption(scope: String, key: String, reason: String) {
        lock.withLock {
            forcedGlobalCorruption[globalKey(scope, key)] = reason
        }
    }

    func loadProfileSecret(profileID: UUID, pluginID: String, key: String) -> CredentialLoadResult<Data> {
        let k = profileKey(profileID, pluginID, key)
        return lock.withLock {
            if let data = profileSecrets[k] { return .loaded(data) }
            return .notConfigured
        }
    }

    func saveProfileSecret(_ data: Data, profileID: UUID, pluginID: String, key: String) throws {
        let k = profileKey(profileID, pluginID, key)
        lock.withLock { profileSecrets[k] = data }
    }

    func deleteProfileSecret(profileID: UUID, pluginID: String, key: String) throws {
        let k = profileKey(profileID, pluginID, key)
        lock.withLock { _ = profileSecrets.removeValue(forKey: k) }
    }

    func loadGlobalSecret(scope: String, key: String) -> CredentialLoadResult<Data> {
        let k = globalKey(scope, key)
        return lock.withLock {
            if let reason = forcedGlobalCorruption[k] {
                return .corrupted(reason: reason)
            }
            if let data = globalSecrets[k] { return .loaded(data) }
            return .notConfigured
        }
    }

    func saveGlobalSecret(_ data: Data, scope: String, key: String) throws {
        let k = globalKey(scope, key)
        lock.withLock {
            forcedGlobalCorruption.removeValue(forKey: k)
            globalSecrets[k] = data
        }
    }

    func deleteGlobalSecret(scope: String, key: String) throws {
        let k = globalKey(scope, key)
        lock.withLock {
            forcedGlobalCorruption.removeValue(forKey: k)
            globalSecrets.removeValue(forKey: k)
        }
    }
}
