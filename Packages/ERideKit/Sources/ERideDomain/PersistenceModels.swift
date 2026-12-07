import Foundation

/// Explicit result of loading a sensitive credential or configuration from secure storage.
public enum CredentialLoadResult<T: Sendable>: Sendable {
    case notConfigured
    case loaded(T)
    case corrupted(reason: String)

    public var value: T? {
        if case .loaded(let val) = self { return val }
        return nil
    }
}

extension CredentialLoadResult: Equatable where T: Equatable {}

/// Per-second ride sample point stored inside `RideDetailLog`.
public struct RideSamplePoint: Identifiable, Codable, Equatable, Sendable {
    public var elapsedSec: Double
    public var speedKmh: Double
    public var powerWatts: Double
    public var voltageV: Double
    public var batteryPercent: Double
    public var whPerKm: Double
    public var cumulativeEnergyWh: Double
    public var latitude: Double?
    public var longitude: Double?
    public var altitudeM: Double?

    public var id: Double { elapsedSec }

    public var coordinateWGS84: NavigationGeoPoint? {
        guard let lat = latitude, let lon = longitude,
              lat.isFinite, lon.isFinite,
              abs(lat) <= 90, abs(lon) <= 180,
              !(lat == 0 && lon == 0) else {
            return nil
        }
        return NavigationGeoPoint(latitude: lat, longitude: lon)
    }

    public enum CodingKeys: String, CodingKey {
        case elapsedSec = "t"
        case speedKmh = "v"
        case powerWatts = "p"
        case voltageV = "u"
        case batteryPercent = "b"
        case whPerKm = "e"
        case cumulativeEnergyWh = "wh"
        case latitude = "lat"
        case longitude = "lon"
        case altitudeM = "alt"
    }

    public init(
        elapsedSec: Double,
        speedKmh: Double,
        powerWatts: Double,
        voltageV: Double,
        batteryPercent: Double,
        whPerKm: Double,
        cumulativeEnergyWh: Double,
        latitude: Double? = nil,
        longitude: Double? = nil,
        altitudeM: Double? = nil
    ) {
        self.elapsedSec = elapsedSec
        self.speedKmh = speedKmh
        self.powerWatts = powerWatts
        self.voltageV = voltageV
        self.batteryPercent = batteryPercent
        self.whPerKm = whPerKm
        self.cumulativeEnergyWh = cumulativeEnergyWh
        self.latitude = latitude
        self.longitude = longitude
        self.altitudeM = altitudeM
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        // Preserve strict type check on `t` (`elapsedSec`) so corrupt sample entries are skipped by RideDetailLog.
        let t = try container.decodeIfPresent(Double.self, forKey: .elapsedSec) ?? 0
        self.elapsedSec = t.isFinite ? t : 0
        self.speedKmh = container.lossyDecodeFiniteDouble(forKey: .speedKmh) ?? 0
        self.powerWatts = container.lossyDecodeFiniteDouble(forKey: .powerWatts) ?? 0
        self.voltageV = container.lossyDecodeFiniteDouble(forKey: .voltageV) ?? 0
        self.batteryPercent = container.lossyDecodeFiniteDouble(forKey: .batteryPercent) ?? 0
        self.whPerKm = container.lossyDecodeFiniteDouble(forKey: .whPerKm) ?? 0
        self.cumulativeEnergyWh = container.lossyDecodeFiniteDouble(forKey: .cumulativeEnergyWh) ?? 0
        self.latitude = container.lossyDecodeFiniteDouble(forKey: .latitude)
        self.longitude = container.lossyDecodeFiniteDouble(forKey: .longitude)
        self.altitudeM = container.lossyDecodeFiniteDouble(forKey: .altitudeM)
    }
}

struct LossySkipElement: Decodable {
    init(from decoder: Decoder) throws {}
}

extension KeyedDecodingContainer {
    func lossyDecode<T: Decodable>(_ type: T.Type, forKey key: Key) -> T? {
        (try? decodeIfPresent(T.self, forKey: key)) ?? nil
    }

    func lossyDecodeFiniteDouble(forKey key: Key) -> Double? {
        guard let value = (try? decodeIfPresent(Double.self, forKey: key)) ?? nil,
              value.isFinite else {
            return nil
        }
        return value
    }

    func lossyDecodeDate(forKey key: Key) -> Date? {
        if let date = (try? decodeIfPresent(Date.self, forKey: key)) ?? nil,
           date.timeIntervalSinceReferenceDate.isFinite {
            return date
        }
        if let raw = (try? decodeIfPresent(String.self, forKey: key)) ?? nil {
            let iso = ISO8601DateFormatter()
            if let parsed = iso.date(from: raw) {
                return parsed
            }
            let isoFractional = ISO8601DateFormatter()
            isoFractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let parsed = isoFractional.date(from: raw) {
                return parsed
            }
        }
        if let refTime = (try? decodeIfPresent(Double.self, forKey: key)) ?? nil,
           refTime.isFinite {
            return Date(timeIntervalSinceReferenceDate: refTime)
        }
        return nil
    }

    func lossyDecodeArray<Element: Decodable>(_ type: Element.Type, forKey key: Key) -> [Element]? {
        guard contains(key) else { return nil }
        if (try? decodeNil(forKey: key)) == true { return nil }
        guard var arrayContainer = try? nestedUnkeyedContainer(forKey: key) else {
            return nil
        }
        var items: [Element] = []
        while !arrayContainer.isAtEnd {
            if let element = try? arrayContainer.decode(Element.self) {
                items.append(element)
            } else {
                _ = try? arrayContainer.decode(LossySkipElement.self)
            }
        }
        return items
    }
}

/// Detailed per-ride sample log stored separately per ride ID.
public struct RideDetailLog: Codable, Equatable, Sendable {
    public static let currentSchemaVersion = 2

    public var schemaVersion: Int
    public var rideId: UUID
    public var samples: [RideSamplePoint]

    public enum CodingKeys: String, CodingKey {
        case schemaVersion
        case rideId
        case samples
    }

    public init(
        schemaVersion: Int = RideDetailLog.currentSchemaVersion,
        rideId: UUID,
        samples: [RideSamplePoint]
    ) {
        self.schemaVersion = schemaVersion
        self.rideId = rideId
        self.samples = samples
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.schemaVersion = container.lossyDecode(Int.self, forKey: .schemaVersion) ?? 1
        self.rideId = container.lossyDecode(UUID.self, forKey: .rideId) ?? UUID()
        self.samples = container.lossyDecodeArray(RideSamplePoint.self, forKey: .samples) ?? []
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(schemaVersion, forKey: .schemaVersion)
        try container.encode(rideId, forKey: .rideId)
        try container.encode(samples, forKey: .samples)
    }

    public var gpsSamples: [RideSamplePoint] {
        samples.filter { $0.coordinateWGS84 != nil }
    }

    /// Bucketed downsampling that preserves first, last, and peak power/speed samples per bucket.
    public func downsampled(maxPoints: Int) -> [RideSamplePoint] {
        guard maxPoints > 0 else { return [] }
        guard samples.count > maxPoints else { return samples }

        if maxPoints == 1 {
            return samples.first.map { [$0] } ?? []
        }
        if maxPoints == 2 {
            return [samples[0], samples[samples.count - 1]]
        }
        if maxPoints == 3 {
            var best = samples[1]
            var bestScore = Self.sampleScore(best)
            for idx in 2..<(samples.count - 1) {
                let candidate = samples[idx]
                let score = Self.sampleScore(candidate)
                if score > bestScore {
                    best = candidate
                    bestScore = score
                }
            }
            return [samples[0], best, samples[samples.count - 1]]
        }

        var result: [RideSamplePoint] = []
        result.reserveCapacity(maxPoints)
        result.append(samples[0])

        let innerCount = samples.count - 2
        let buckets = max(1, maxPoints - 2)
        let bucketSize = Double(innerCount) / Double(buckets)

        for b in 0..<buckets {
            let start = 1 + Int(floor(Double(b) * bucketSize))
            let end = min(samples.count - 1, 1 + Int(floor(Double(b + 1) * bucketSize)))
            guard start < end else { continue }
            var best = samples[start]
            var bestScore = Self.sampleScore(best)
            for idx in (start + 1)..<end {
                let candidate = samples[idx]
                let score = Self.sampleScore(candidate)
                if score > bestScore {
                    best = candidate
                    bestScore = score
                }
            }
            result.append(best)
        }

        if let last = samples.last {
            result.append(last)
        }
        return result
    }

    private static func sampleScore(_ sample: RideSamplePoint) -> Double {
        let raw = abs(sample.powerWatts) + sample.speedKmh * 25.0
        return raw.isFinite ? raw : -1.0
    }

    public func exportDetailCSV(startedAt: Date) -> String {
        let iso = ISO8601DateFormatter()
        let validStart = startedAt.timeIntervalSinceReferenceDate.isFinite
        var lines = ["timestamp,elapsed_sec,speed_kmh,power_w,voltage_v,battery_pct,wh_per_km,energy_wh,lat_wgs84,lon_wgs84,alt_m"]
        lines.reserveCapacity(samples.count + 1)
        for s in samples {
            let ts = (validStart && s.elapsedSec.isFinite) ? iso.string(from: startedAt.addingTimeInterval(s.elapsedSec)) : ""
            let elapsedStr = Self.formatFinite(s.elapsedSec, format: "%.1f")
            let speedStr = Self.formatFinite(s.speedKmh, format: "%.2f")
            let powerStr = Self.formatFinite(s.powerWatts, format: "%.1f")
            let voltageStr = Self.formatFinite(s.voltageV, format: "%.2f")
            let batteryStr = Self.formatFinite(s.batteryPercent, format: "%.1f")
            let whPerKmStr = Self.formatFinite(s.whPerKm, format: "%.1f")
            let energyStr = Self.formatFinite(s.cumulativeEnergyWh, format: "%.2f")
            let latStr = s.latitude.flatMap { $0.isFinite ? String(format: "%.6f", $0) : nil } ?? ""
            let lonStr = s.longitude.flatMap { $0.isFinite ? String(format: "%.6f", $0) : nil } ?? ""
            let altStr = s.altitudeM.flatMap { $0.isFinite ? String(format: "%.1f", $0) : nil } ?? ""
            lines.append("\(ts),\(elapsedStr),\(speedStr),\(powerStr),\(voltageStr),\(batteryStr),\(whPerKmStr),\(energyStr),\(latStr),\(lonStr),\(altStr)")
        }
        return lines.joined(separator: "\n")
    }

    public func exportGPX(startedAt: Date, name: String, creator: String = "ERideDash") -> String {
        let iso = ISO8601DateFormatter()
        let validStart = startedAt.timeIntervalSinceReferenceDate.isFinite
        let safeName = Self.escapeXML(name)
        let safeCreator = Self.escapeXML(creator)
        var out = """
        <?xml version="1.0" encoding="UTF-8"?>
        <gpx version="1.1" creator="\(safeCreator)" xmlns="http://www.topografix.com/GPX/1/1">
          <trk>
            <name>\(safeName)</name>
            <trkseg>
        """
        for s in samples {
            guard let coord = s.coordinateWGS84 else { continue }
            let ele = s.altitudeM.flatMap { $0.isFinite ? String(format: "<ele>%.1f</ele>", $0) : nil } ?? ""
            let timeTag: String
            if validStart, s.elapsedSec.isFinite {
                let ts = iso.string(from: startedAt.addingTimeInterval(s.elapsedSec))
                timeTag = ts.isEmpty ? "" : "<time>\(ts)</time>"
            } else {
                timeTag = ""
            }
            out += String(
                format: "\n      <trkpt lat=\"%.6f\" lon=\"%.6f\">%@%@</trkpt>",
                coord.latitude, coord.longitude, ele, timeTag
            )
        }
        out += """

            </trkseg>
          </trk>
        </gpx>
        """
        return out
    }

    private static func formatFinite(_ value: Double, format: String) -> String {
        value.isFinite ? String(format: format, value) : ""
    }

    private static func escapeXML(_ raw: String) -> String {
        raw
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&apos;")
    }
}

/// Archived ride session summary with versioned lossy decoding for backward/forward compatibility.
public struct RideSessionRecord: Identifiable, Codable, Equatable, Sendable {
    public static let currentSchemaVersion = 2

    public var schemaVersion: Int
    public var id: UUID
    public var vehicleProfileID: UUID?
    public var vehicleNameSnapshot: String
    public var startedAt: Date
    public var endedAt: Date
    public var distanceKm: Double
    public var durationSec: TimeInterval
    public var maxSpeedKmh: Double
    public var avgSpeedKmh: Double
    public var peakPowerWatts: Double
    public var peakRegenWatts: Double
    public var circumferenceMeters: Double
    public var primarySourceRaw: String?
    public var primaryDomain: TelemetryDomain?
    public var hasAuthoritativePowerSource: Bool
    public var netEnergyWh: Double?
    public var avgWhPerKm: Double?
    public var startBatteryPercent: Double?
    public var endBatteryPercent: Double?
    public var minVoltageV: Double?
    public var maxVoltageV: Double?
    public var sampleCount: Int?
    public var hasGPSRoute: Bool?

    public enum CodingKeys: String, CodingKey {
        case schemaVersion
        case id
        case vehicleProfileID
        case vehicleNameSnapshot
        case startedAt
        case endedAt
        case distanceKm
        case durationSec
        case maxSpeedKmh
        case avgSpeedKmh
        case peakPowerWatts
        case peakRegenWatts
        case circumferenceMeters
        case primarySourceRaw
        case legacyPrimarySource = "primarySource"
        case primaryDomain
        case hasAuthoritativePowerSource
        case netEnergyWh
        case avgWhPerKm
        case startBatteryPercent
        case endBatteryPercent
        case minVoltageV
        case maxVoltageV
        case sampleCount
        case hasGPSRoute
    }

    public init(
        schemaVersion: Int = RideSessionRecord.currentSchemaVersion,
        id: UUID = UUID(),
        vehicleProfileID: UUID? = nil,
        vehicleNameSnapshot: String = "历史车辆",
        startedAt: Date,
        endedAt: Date,
        distanceKm: Double,
        durationSec: TimeInterval,
        maxSpeedKmh: Double,
        avgSpeedKmh: Double,
        peakPowerWatts: Double,
        peakRegenWatts: Double,
        circumferenceMeters: Double = CalibrationSpec.defaultCircumferenceMeters,
        primarySourceRaw: String? = nil,
        primaryDomain: TelemetryDomain? = nil,
        hasAuthoritativePowerSource: Bool = false,
        netEnergyWh: Double? = nil,
        avgWhPerKm: Double? = nil,
        startBatteryPercent: Double? = nil,
        endBatteryPercent: Double? = nil,
        minVoltageV: Double? = nil,
        maxVoltageV: Double? = nil,
        sampleCount: Int? = nil,
        hasGPSRoute: Bool? = nil
    ) {
        self.schemaVersion = schemaVersion
        self.id = id
        self.vehicleProfileID = vehicleProfileID
        self.vehicleNameSnapshot = vehicleNameSnapshot
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.distanceKm = distanceKm
        self.durationSec = durationSec
        self.maxSpeedKmh = maxSpeedKmh
        self.avgSpeedKmh = avgSpeedKmh
        self.peakPowerWatts = peakPowerWatts
        self.peakRegenWatts = peakRegenWatts
        self.circumferenceMeters = circumferenceMeters
        self.primarySourceRaw = primarySourceRaw
        self.primaryDomain = primaryDomain
        self.hasAuthoritativePowerSource = hasAuthoritativePowerSource
        self.netEnergyWh = netEnergyWh
        self.avgWhPerKm = avgWhPerKm
        self.startBatteryPercent = startBatteryPercent
        self.endBatteryPercent = endBatteryPercent
        self.minVoltageV = minVoltageV
        self.maxVoltageV = maxVoltageV
        self.sampleCount = sampleCount
        self.hasGPSRoute = hasGPSRoute
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.schemaVersion = container.lossyDecode(Int.self, forKey: .schemaVersion) ?? 1
        self.id = container.lossyDecode(UUID.self, forKey: .id) ?? UUID()
        self.vehicleProfileID = container.lossyDecode(UUID.self, forKey: .vehicleProfileID)
        self.vehicleNameSnapshot = container.lossyDecode(String.self, forKey: .vehicleNameSnapshot) ?? "历史车辆"

        let fallbackStart = Date(timeIntervalSinceReferenceDate: 0)
        let decodedStart = container.lossyDecodeDate(forKey: .startedAt) ?? fallbackStart
        self.startedAt = decodedStart
        self.endedAt = container.lossyDecodeDate(forKey: .endedAt) ?? decodedStart

        self.distanceKm = container.lossyDecodeFiniteDouble(forKey: .distanceKm) ?? 0
        self.durationSec = container.lossyDecodeFiniteDouble(forKey: .durationSec) ?? 0
        self.maxSpeedKmh = container.lossyDecodeFiniteDouble(forKey: .maxSpeedKmh) ?? 0
        self.avgSpeedKmh = container.lossyDecodeFiniteDouble(forKey: .avgSpeedKmh) ?? 0
        self.peakPowerWatts = container.lossyDecodeFiniteDouble(forKey: .peakPowerWatts) ?? 0
        self.peakRegenWatts = container.lossyDecodeFiniteDouble(forKey: .peakRegenWatts) ?? 0
        self.circumferenceMeters = container.lossyDecodeFiniteDouble(forKey: .circumferenceMeters)
            ?? CalibrationSpec.defaultCircumferenceMeters

        let resolvedSourceRaw = container.lossyDecode(String.self, forKey: .primarySourceRaw)
            ?? container.lossyDecode(String.self, forKey: .legacyPrimarySource)
        self.primarySourceRaw = resolvedSourceRaw

        if let decodedDomain = container.lossyDecode(TelemetryDomain.self, forKey: .primaryDomain) {
            self.primaryDomain = decodedDomain
        } else if let sourceRaw = resolvedSourceRaw {
            switch sourceRaw {
            case "gps_imu":
                self.primaryDomain = .phoneSensor
            case "simulated":
                self.primaryDomain = .simulator
            case "none":
                self.primaryDomain = nil
            default:
                self.primaryDomain = .controller
            }
        } else {
            self.primaryDomain = nil
        }

        if let explicitAuth = container.lossyDecode(Bool.self, forKey: .hasAuthoritativePowerSource) {
            self.hasAuthoritativePowerSource = explicitAuth
        } else {
            self.hasAuthoritativePowerSource = resolvedSourceRaw != nil
                && resolvedSourceRaw != "gps_imu"
                && resolvedSourceRaw != "simulated"
                && resolvedSourceRaw != "none"
        }

        self.netEnergyWh = container.lossyDecodeFiniteDouble(forKey: .netEnergyWh)
        self.avgWhPerKm = container.lossyDecodeFiniteDouble(forKey: .avgWhPerKm)
        self.startBatteryPercent = container.lossyDecodeFiniteDouble(forKey: .startBatteryPercent)
        self.endBatteryPercent = container.lossyDecodeFiniteDouble(forKey: .endBatteryPercent)
        self.minVoltageV = container.lossyDecodeFiniteDouble(forKey: .minVoltageV)
        self.maxVoltageV = container.lossyDecodeFiniteDouble(forKey: .maxVoltageV)
        self.sampleCount = container.lossyDecode(Int.self, forKey: .sampleCount)
        self.hasGPSRoute = container.lossyDecode(Bool.self, forKey: .hasGPSRoute)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(schemaVersion, forKey: .schemaVersion)
        try container.encode(id, forKey: .id)
        try container.encodeIfPresent(vehicleProfileID, forKey: .vehicleProfileID)
        try container.encode(vehicleNameSnapshot, forKey: .vehicleNameSnapshot)
        try container.encode(startedAt, forKey: .startedAt)
        try container.encode(endedAt, forKey: .endedAt)
        try container.encode(distanceKm, forKey: .distanceKm)
        try container.encode(durationSec, forKey: .durationSec)
        try container.encode(maxSpeedKmh, forKey: .maxSpeedKmh)
        try container.encode(avgSpeedKmh, forKey: .avgSpeedKmh)
        try container.encode(peakPowerWatts, forKey: .peakPowerWatts)
        try container.encode(peakRegenWatts, forKey: .peakRegenWatts)
        try container.encode(circumferenceMeters, forKey: .circumferenceMeters)
        try container.encodeIfPresent(primarySourceRaw, forKey: .primarySourceRaw)
        try container.encodeIfPresent(primaryDomain, forKey: .primaryDomain)
        try container.encode(hasAuthoritativePowerSource, forKey: .hasAuthoritativePowerSource)
        try container.encodeIfPresent(netEnergyWh, forKey: .netEnergyWh)
        try container.encodeIfPresent(avgWhPerKm, forKey: .avgWhPerKm)
        try container.encodeIfPresent(startBatteryPercent, forKey: .startBatteryPercent)
        try container.encodeIfPresent(endBatteryPercent, forKey: .endBatteryPercent)
        try container.encodeIfPresent(minVoltageV, forKey: .minVoltageV)
        try container.encodeIfPresent(maxVoltageV, forKey: .maxVoltageV)
        try container.encodeIfPresent(sampleCount, forKey: .sampleCount)
        try container.encodeIfPresent(hasGPSRoute, forKey: .hasGPSRoute)
    }
}
