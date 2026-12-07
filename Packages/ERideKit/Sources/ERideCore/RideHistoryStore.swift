import Foundation
import ERideDomain

/// Hardened ride history persistence store with global timeline + per-profile filtering,
/// per-profile `Wh/km` learning, `.corrupt.<unix_ts>` atomic backup isolation, and legacy JSON import.
public final class RideHistoryStore: @unchecked Sendable {
    public struct LearnedConsumption: Equatable, Sendable {
        public let whPerKm: Double
        public let sampleCount: Int
        public let totalDistanceKm: Double

        public init(whPerKm: Double, sampleCount: Int, totalDistanceKm: Double) {
            self.whPerKm = whPerKm
            self.sampleCount = sampleCount
            self.totalDistanceKm = totalDistanceKm
        }
    }

    public enum ImportError: Error, Equatable, Sendable {
        case invalidJSONArray
    }

    public static let maxStoredRecords = 100

    public var records: [RideSessionRecord] {
        lock.withLock { _records }
    }

    public var lastLoadWarning: String? {
        lock.withLock { _lastLoadWarning }
    }

    public var onChange: (@Sendable ([RideSessionRecord]) -> Void)? {
        get { lock.withLock { _onChange } }
        set { lock.withLock { _onChange = newValue } }
    }

    private let lock = NSLock()
    private let fileURL: URL
    private let tracksDirURL: URL
    private var _records: [RideSessionRecord] = []
    private var _lastLoadWarning: String?
    private var _onChange: (@Sendable ([RideSessionRecord]) -> Void)?

    public init(baseDirectory: URL? = nil) {
        let base = baseDirectory
            ?? FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        self.fileURL = base.appendingPathComponent("eridekit_ride_history.json")
        self.tracksDirURL = base.appendingPathComponent("ride_tracks", isDirectory: true)
        load()
    }

    /// Computes per-profile learned consumption (Wh/km) from rides with an authoritative power source
    /// (`distanceKm >= 1.0`, `ratio in 10...90 Wh/km`), using time-decay × distance weighting.
    public static func computeLearnedWhPerKm(
        from records: [RideSessionRecord],
        forProfileID profileID: UUID? = nil,
        fallbackPrior: Double = 28.0,
        maxRides: Int = 10,
        decay: Double = 0.85
    ) -> LearnedConsumption? {
        let eligible = records.filter { rec in
            if let profileID, rec.vehicleProfileID != profileID {
                return false
            }
            guard rec.hasAuthoritativePowerSource,
                  rec.distanceKm >= 1.0,
                  let wh = rec.netEnergyWh, wh.isFinite, wh > 0 else {
                return false
            }
            let ratio = wh / rec.distanceKm
            return ratio >= 10.0 && ratio <= 90.0
        }.prefix(max(1, maxRides))

        guard !eligible.isEmpty else { return nil }

        var weightedWh: Double = 0
        var weightedKm: Double = 0
        var totalKm: Double = 0
        for (idx, rec) in eligible.enumerated() {
            guard let wh = rec.netEnergyWh else { continue }
            let w = pow(decay, Double(idx))
            weightedWh += w * wh
            weightedKm += w * rec.distanceKm
            totalKm += rec.distanceKm
        }
        guard weightedKm > 0.1 else { return nil }

        let raw = weightedWh / weightedKm
        let count = eligible.count
        let blended: Double
        if count < 3 {
            let weight = Double(count) / 3.0
            blended = fallbackPrior * (1.0 - weight) + raw * weight
        } else {
            blended = raw
        }
        let clamped = max(12.0, min(60.0, blended))
        let rounded = (clamped * 10.0).rounded() / 10.0
        return LearnedConsumption(whPerKm: rounded, sampleCount: count, totalDistanceKm: totalKm)
    }

    public func records(forProfileID profileID: UUID?) -> [RideSessionRecord] {
        lock.withLock {
            guard let profileID else { return _records }
            return _records.filter { $0.vehicleProfileID == profileID }
        }
    }

    public func append(_ record: RideSessionRecord, detail: RideDetailLog? = nil) {
        let (copy, callback) = lock.withLock { () -> ([RideSessionRecord], (@Sendable ([RideSessionRecord]) -> Void)?) in
            _records.insert(record, at: 0)
            _records.sort { $0.startedAt > $1.startedAt }
            if let detail, !detail.samples.isEmpty {
                saveDetailLocked(detail)
            }
            if _records.count > Self.maxStoredRecords {
                let dropped = _records.dropFirst(Self.maxStoredRecords)
                for old in dropped {
                    removeDetailFileLocked(for: old.id)
                }
                _records = Array(_records.prefix(Self.maxStoredRecords))
            }
            saveLocked()
            return (_records, _onChange)
        }
        callback?(copy)
    }

    public func loadDetail(for rideId: UUID) -> RideDetailLog? {
        lock.withLock {
            let url = detailFileURL(for: rideId)
            guard let data = try? Data(contentsOf: url),
                  let decoded = try? JSONDecoder().decode(RideDetailLog.self, from: data) else {
                return nil
            }
            return decoded
        }
    }

    public func delete(id: UUID) {
        let (copy, callback) = lock.withLock { () -> ([RideSessionRecord], (@Sendable ([RideSessionRecord]) -> Void)?) in
            let indices = _records.indices.filter { _records[$0].id == id }
            guard !indices.isEmpty else { return (_records, nil) }
            for idx in indices.reversed() {
                removeDetailFileLocked(for: _records[idx].id)
                _records.remove(at: idx)
            }
            saveLocked()
            return (_records, _onChange)
        }
        callback?(copy)
    }

    /// Synchronizes `vehicleNameSnapshot` for all persisted rides matching `profileID`.
    /// No-ops without touching disk if all matching rides already carry `newName`.
    @discardableResult
    public func updateVehicleName(forProfileID profileID: UUID, newName: String) -> Int {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return 0 }
        let (updatedCount, copy, callback) = lock.withLock { () -> (Int, [RideSessionRecord], (@Sendable ([RideSessionRecord]) -> Void)?) in
            var changed = 0
            for idx in _records.indices {
                if _records[idx].vehicleProfileID == profileID && _records[idx].vehicleNameSnapshot != trimmed {
                    _records[idx].vehicleNameSnapshot = trimmed
                    changed += 1
                }
            }
            if changed > 0 {
                saveLocked()
            }
            return (changed, _records, changed > 0 ? _onChange : nil)
        }
        callback?(copy)
        return updatedCount
    }

    public func delete(at offsets: IndexSet) {
        let (copy, callback) = lock.withLock { () -> ([RideSessionRecord], (@Sendable ([RideSessionRecord]) -> Void)?) in
            for idx in offsets.sorted(by: >) where _records.indices.contains(idx) {
                removeDetailFileLocked(for: _records[idx].id)
                _records.remove(at: idx)
            }
            saveLocked()
            return (_records, _onChange)
        }
        callback?(copy)
    }

    public func clearAll() {
        let (copy, callback) = lock.withLock { () -> ([RideSessionRecord], (@Sendable ([RideSessionRecord]) -> Void)?) in
            for rec in _records {
                removeDetailFileLocked(for: rec.id)
            }
            _records.removeAll()
            saveLocked()
            return (_records, _onChange)
        }
        callback?(copy)
    }

    /// Imports an array of ride session records from legacy JSON, preserving `primaryDomain` / `hasAuthoritativePowerSource`.
    @discardableResult
    public func importLegacyJSON(
        data: Data,
        fallbackVehicleName: String = "历史车辆",
        assignProfileID: UUID? = nil
    ) throws -> Int {
        guard let rawObject = try? JSONSerialization.jsonObject(with: data),
              let rawArray = rawObject as? [Any] else {
            throw ImportError.invalidJSONArray
        }

        let decoder = JSONDecoder()
        var decodedItems: [RideSessionRecord] = []
        for item in rawArray {
            guard var record = Self.decodeValidatedRecord(from: item, decoder: decoder) else {
                continue
            }
            if record.vehicleNameSnapshot == "历史车辆" && fallbackVehicleName != "历史车辆" {
                record.vehicleNameSnapshot = fallbackVehicleName
            }
            if let assignProfileID, record.vehicleProfileID == nil {
                record.vehicleProfileID = assignProfileID
            }
            decodedItems.append(record)
        }

        let (importedCount, copy, callback) = lock.withLock { () -> (Int, [RideSessionRecord], (@Sendable ([RideSessionRecord]) -> Void)?) in
            var existingIDs = Set(_records.map(\.id))
            var added = 0
            for item in decodedItems where !existingIDs.contains(item.id) {
                existingIDs.insert(item.id)
                _records.append(item)
                added += 1
            }
            if added > 0 {
                _records.sort { $0.startedAt > $1.startedAt }
                if _records.count > Self.maxStoredRecords {
                    let dropped = _records.dropFirst(Self.maxStoredRecords)
                    for old in dropped {
                        removeDetailFileLocked(for: old.id)
                    }
                    _records = Array(_records.prefix(Self.maxStoredRecords))
                }
                saveLocked()
            }
            return (added, _records, added > 0 ? _onChange : nil)
        }
        callback?(copy)
        return importedCount
    }

    public func exportCSV(
        records subset: [RideSessionRecord]? = nil,
        vehicleNameResolver: ((UUID) -> String?)? = nil
    ) -> String {
        let list = subset ?? records
        let iso = ISO8601DateFormatter()
        var lines = [
            "started_at,ended_at,vehicle_name,distance_km,duration_sec,max_speed_kmh,avg_speed_kmh,peak_power_w,peak_regen_w,net_energy_wh,avg_wh_per_km,start_bat_pct,end_bat_pct,min_voltage_v,max_voltage_v,circumference_m,source"
        ]
        for r in list {
            let opt: (Double?, String) -> String = { val, fmt in
                guard let val, val.isFinite else { return "" }
                return String(format: fmt, val)
            }
            let liveName = r.vehicleProfileID
                .flatMap { vehicleNameResolver?($0) }?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let resolvedName = (liveName?.isEmpty == false ? liveName : nil) ?? r.vehicleNameSnapshot
            let safeName = resolvedName.replacingOccurrences(of: ",", with: " ")
            let source = r.primarySourceRaw ?? r.primaryDomain?.rawValue ?? "none"
            lines.append(String(
                format: "%@,%@,%@,%.3f,%.0f,%.1f,%.1f,%.0f,%.0f,%@,%@,%@,%@,%@,%@,%.4f,%@",
                iso.string(from: r.startedAt),
                iso.string(from: r.endedAt),
                safeName,
                r.distanceKm,
                r.durationSec,
                r.maxSpeedKmh,
                r.avgSpeedKmh,
                r.peakPowerWatts,
                r.peakRegenWatts,
                opt(r.netEnergyWh, "%.1f"),
                opt(r.avgWhPerKm, "%.1f"),
                opt(r.startBatteryPercent, "%.0f"),
                opt(r.endBatteryPercent, "%.0f"),
                opt(r.minVoltageV, "%.2f"),
                opt(r.maxVoltageV, "%.2f"),
                r.circumferenceMeters,
                source
            ))
        }
        return lines.joined(separator: "\n")
    }

    private func detailFileURL(for rideId: UUID) -> URL {
        tracksDirURL.appendingPathComponent("\(rideId.uuidString).json")
    }

    private func saveDetailLocked(_ detail: RideDetailLog) {
        try? FileManager.default.createDirectory(at: tracksDirURL, withIntermediateDirectories: true)
        guard let data = try? JSONEncoder().encode(detail) else { return }
        try? data.write(to: detailFileURL(for: detail.rideId), options: .atomic)
    }

    private func removeDetailFileLocked(for rideId: UUID) {
        try? FileManager.default.removeItem(at: detailFileURL(for: rideId))
    }

    private func load() {
        lock.withLock {
            guard FileManager.default.fileExists(atPath: fileURL.path) else {
                _records = []
                return
            }

            guard let data = try? Data(contentsOf: fileURL),
                  let rawObject = try? JSONSerialization.jsonObject(with: data),
                  let rawArray = rawObject as? [Any] else {
                quarantineCorruptFileLocked(reason: "Ride history JSON is corrupt or not an array")
                return
            }

            let decoder = JSONDecoder()
            var decoded: [RideSessionRecord] = []
            for element in rawArray {
                if let record = Self.decodeValidatedRecord(from: element, decoder: decoder) {
                    decoded.append(record)
                }
            }

            if !rawArray.isEmpty && decoded.isEmpty {
                quarantineCorruptFileLocked(reason: "All ride history entries failed decoding")
                return
            }

            decoded.sort { $0.startedAt > $1.startedAt }
            _records = decoded
        }
    }

    private func quarantineCorruptFileLocked(reason: String) {
        let backupURL = ProfileStore.nextCorruptBackupURL(for: fileURL)
        try? FileManager.default.moveItem(at: fileURL, to: backupURL)
        _records = []
        _lastLoadWarning = reason
    }

    private func saveLocked() {
        let dir = fileURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        guard let data = try? JSONEncoder().encode(_records) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }

    private static func decodeValidatedRecord(from element: Any, decoder: JSONDecoder) -> RideSessionRecord? {
        guard let dict = element as? [String: Any],
              isValidRideRecordDictionary(dict),
              JSONSerialization.isValidJSONObject(dict),
              let elemData = try? JSONSerialization.data(withJSONObject: dict),
              let record = try? decoder.decode(RideSessionRecord.self, from: elemData) else {
            return nil
        }
        return record
    }

    private static func isValidRideRecordDictionary(_ dict: [String: Any]) -> Bool {
        guard let rawStartedAt = dict["startedAt"], isValidDateValue(rawStartedAt) else {
            return false
        }
        if let rawEndedAt = dict["endedAt"], !isValidDateValue(rawEndedAt) {
            return false
        }
        let hasEndedAt = dict["endedAt"] != nil
        let hasValidUUID = (dict["id"] as? String).flatMap(UUID.init(uuidString:)) != nil
        let hasValidDistance = isFiniteNonBoolNumber(dict["distanceKm"])
        let hasValidDuration = isFiniteNonBoolNumber(dict["durationSec"])
        return hasEndedAt || hasValidUUID || hasValidDistance || hasValidDuration
    }

    private static func isFiniteNonBoolNumber(_ raw: Any?) -> Bool {
        guard let num = raw as? NSNumber,
              CFGetTypeID(num) != CFBooleanGetTypeID() else {
            return false
        }
        return num.doubleValue.isFinite
    }

    private static func isValidDateValue(_ raw: Any) -> Bool {
        if isFiniteNonBoolNumber(raw) {
            return true
        }
        if let str = raw as? String {
            let iso = ISO8601DateFormatter()
            if iso.date(from: str) != nil { return true }
            let isoFractional = ISO8601DateFormatter()
            isoFractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            return isoFractional.date(from: str) != nil
        }
        return false
    }
}
