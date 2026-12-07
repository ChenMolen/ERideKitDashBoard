import Foundation
import ERideDomain

/// Multi-vehicle profile store with cold-start empty guarantee (`[]`, `activeProfileID = nil`)
/// and `.corrupt.<unix_ts>` atomic backup isolation.
public final class ProfileStore: @unchecked Sendable {
    private struct CatalogSnapshot: Codable {
        var schemaVersion: Int
        var activeProfileID: UUID?
        var profiles: [VehicleProfile]
    }

    public var profiles: [VehicleProfile] {
        lock.withLock { _profiles }
    }

    public var activeProfileID: UUID? {
        lock.withLock { _activeProfileID }
    }

    public var activeProfile: VehicleProfile? {
        lock.withLock {
            guard let id = _activeProfileID else { return nil }
            return _profiles.first { $0.id == id }
        }
    }

    public var lastLoadWarning: String? {
        lock.withLock { _lastLoadWarning }
    }

    public var onChange: (@Sendable ([VehicleProfile], UUID?) -> Void)? {
        get { lock.withLock { _onChange } }
        set { lock.withLock { _onChange = newValue } }
    }

    private let lock = NSLock()
    private let fileURL: URL
    private var _profiles: [VehicleProfile] = []
    private var _activeProfileID: UUID?
    private var _lastLoadWarning: String?
    private var _onChange: (@Sendable ([VehicleProfile], UUID?) -> Void)?

    public init(baseDirectory: URL? = nil) {
        let base = baseDirectory
            ?? FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        self.fileURL = base.appendingPathComponent("eridekit_profiles.json")
        load()
    }

    public func add(_ profile: VehicleProfile, activate: Bool = true) {
        let (profilesCopy, activeID, callback) = lock.withLock { () -> ([VehicleProfile], UUID?, (@Sendable ([VehicleProfile], UUID?) -> Void)?) in
            var copy = profile
            copy.updatedAt = Date()
            if let existingIndex = _profiles.firstIndex(where: { $0.id == copy.id }) {
                _profiles[existingIndex] = copy
            } else {
                _profiles.append(copy)
            }
            if activate || _activeProfileID == nil {
                _activeProfileID = copy.id
            }
            persistLocked()
            return (_profiles, _activeProfileID, _onChange)
        }
        callback?(profilesCopy, activeID)
    }

    public func update(_ profile: VehicleProfile) {
        let (profilesCopy, activeID, callback) = lock.withLock { () -> ([VehicleProfile], UUID?, (@Sendable ([VehicleProfile], UUID?) -> Void)?) in
            guard let idx = _profiles.firstIndex(where: { $0.id == profile.id }) else {
                return (_profiles, _activeProfileID, nil)
            }
            var updated = profile
            updated.updatedAt = Date()
            _profiles[idx] = updated
            persistLocked()
            return (_profiles, _activeProfileID, _onChange)
        }
        callback?(profilesCopy, activeID)
    }

    /// Deletes only the vehicle profile; leaves `RideHistoryStore` records and snapshots intact.
    public func delete(id: UUID) {
        let (profilesCopy, activeID, callback) = lock.withLock { () -> ([VehicleProfile], UUID?, (@Sendable ([VehicleProfile], UUID?) -> Void)?) in
            let originalCount = _profiles.count
            _profiles.removeAll { $0.id == id }
            guard _profiles.count != originalCount else {
                return (_profiles, _activeProfileID, nil)
            }
            if _activeProfileID == id {
                _activeProfileID = _profiles.first?.id
            }
            persistLocked()
            return (_profiles, _activeProfileID, _onChange)
        }
        callback?(profilesCopy, activeID)
    }

    public func setActiveProfile(id: UUID?) {
        let (profilesCopy, activeID, callback) = lock.withLock { () -> ([VehicleProfile], UUID?, (@Sendable ([VehicleProfile], UUID?) -> Void)?) in
            if let id, _profiles.contains(where: { $0.id == id }) {
                _activeProfileID = id
            } else if id == nil {
                _activeProfileID = nil
            }
            persistLocked()
            return (_profiles, _activeProfileID, _onChange)
        }
        callback?(profilesCopy, activeID)
    }

    public func profile(for id: UUID) -> VehicleProfile? {
        lock.withLock {
            _profiles.first { $0.id == id }
        }
    }

    public func pluginConfig<T: Decodable>(
        _ type: T.Type,
        forProfileID profileID: UUID,
        pluginID: String
    ) -> T? {
        let rawData: Data? = lock.withLock {
            _profiles.first { $0.id == profileID }?.pluginConfigs[pluginID]
        }
        guard let rawData else { return nil }
        return try? JSONDecoder().decode(type, from: rawData)
    }

    public func setPluginConfig<T: Encodable>(
        _ value: T,
        forProfileID profileID: UUID,
        pluginID: String
    ) throws {
        let encoded = try JSONEncoder().encode(value)
        let (profilesCopy, activeID, callback) = lock.withLock { () -> ([VehicleProfile], UUID?, (@Sendable ([VehicleProfile], UUID?) -> Void)?) in
            guard let idx = _profiles.firstIndex(where: { $0.id == profileID }) else {
                return (_profiles, _activeProfileID, nil)
            }
            _profiles[idx].pluginConfigs[pluginID] = encoded
            _profiles[idx].updatedAt = Date()
            persistLocked()
            return (_profiles, _activeProfileID, _onChange)
        }
        callback?(profilesCopy, activeID)
    }

    public func removePluginConfig(forProfileID profileID: UUID, pluginID: String) {
        let (profilesCopy, activeID, callback) = lock.withLock { () -> ([VehicleProfile], UUID?, (@Sendable ([VehicleProfile], UUID?) -> Void)?) in
            guard let idx = _profiles.firstIndex(where: { $0.id == profileID }) else {
                return (_profiles, _activeProfileID, nil)
            }
            _profiles[idx].pluginConfigs.removeValue(forKey: pluginID)
            _profiles[idx].updatedAt = Date()
            persistLocked()
            return (_profiles, _activeProfileID, _onChange)
        }
        callback?(profilesCopy, activeID)
    }

    private func load() {
        lock.withLock {
            guard FileManager.default.fileExists(atPath: fileURL.path) else {
                // Cold-start guarantee: zero vehicles by default.
                _profiles = []
                _activeProfileID = nil
                return
            }

            guard let data = try? Data(contentsOf: fileURL),
                  let jsonObject = try? JSONSerialization.jsonObject(with: data),
                  let dict = jsonObject as? [String: Any] else {
                quarantineCorruptFileLocked(reason: "Profile catalog JSON is corrupt or unreadable")
                return
            }

            let decoder = JSONDecoder()
            if let snapshot = try? decoder.decode(CatalogSnapshot.self, from: data) {
                _profiles = snapshot.profiles
                if let active = snapshot.activeProfileID,
                   _profiles.contains(where: { $0.id == active }) {
                    _activeProfileID = active
                } else {
                    _activeProfileID = _profiles.first?.id
                }
                return
            }

            // Fallback element-by-element tolerant decode if top-level metadata was damaged
            if let rawProfiles = dict["profiles"] as? [Any] {
                var recovered: [VehicleProfile] = []
                for item in rawProfiles {
                    if JSONSerialization.isValidJSONObject(item),
                       let elemData = try? JSONSerialization.data(withJSONObject: item),
                       let decoded = try? decoder.decode(VehicleProfile.self, from: elemData) {
                        recovered.append(decoded)
                    }
                }
                if !rawProfiles.isEmpty && recovered.isEmpty {
                    quarantineCorruptFileLocked(reason: "All profile entries failed decoding")
                    return
                }
                _profiles = recovered
                if let activeStr = dict["activeProfileID"] as? String,
                   let activeUUID = UUID(uuidString: activeStr),
                   _profiles.contains(where: { $0.id == activeUUID }) {
                    _activeProfileID = activeUUID
                } else {
                    _activeProfileID = _profiles.first?.id
                }
            } else {
                quarantineCorruptFileLocked(reason: "Profile catalog missing valid profiles array")
            }
        }
    }

    private func quarantineCorruptFileLocked(reason: String) {
        let backupURL = Self.nextCorruptBackupURL(for: fileURL)
        try? FileManager.default.moveItem(at: fileURL, to: backupURL)
        _profiles = []
        _activeProfileID = nil
        _lastLoadWarning = reason
    }

    private func persistLocked() {
        let dir = fileURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let snapshot = CatalogSnapshot(
            schemaVersion: 1,
            activeProfileID: _activeProfileID,
            profiles: _profiles
        )
        guard let data = try? JSONEncoder().encode(snapshot) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }

    static func nextCorruptBackupURL(for originalURL: URL, nowUnix: Int = Int(Date().timeIntervalSince1970)) -> URL {
        let dir = originalURL.deletingLastPathComponent()
        let baseName = originalURL.lastPathComponent
        var candidate = dir.appendingPathComponent("\(baseName).corrupt.\(nowUnix)")
        var suffix = 1
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = dir.appendingPathComponent("\(baseName).corrupt.\(nowUnix).\(suffix)")
            suffix += 1
        }
        return candidate
    }
}
