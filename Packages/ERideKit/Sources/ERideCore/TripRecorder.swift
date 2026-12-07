import Foundation
import ERideDomain

/// Unified snapshot-based trip recorder with `.armed` pre-buffer stitching/clearing,
/// `.powerOffGrace` GPS freeze, Bayesian `Wh/km` smoothing, and `14_400`-sample thinning.
public final class TripRecorder: @unchecked Sendable {
    public static let historyCapacity = 60
    public static let maxStoredSamplesPerRide = 14_400

    private struct ArmedSample {
        let date: Date
        let uptime: TimeInterval
        let speedKmh: Double
        let powerWatts: Double?
        let speedOrigin: TelemetryOrigin?
        let powerOrigin: TelemetryOrigin?
        let voltageV: Double?
        let batteryPercent: Double?
        let latitude: Double?
        let longitude: Double?
        let altitudeM: Double?
        let gpsAccuracyM: Double?
        let hasGPSFix: Bool
        var stepMeters: Double
    }

    private let lock = NSLock()

    // Armed pre-buffer
    private var armedPreBuffer: [ArmedSample] = []
    private var armedLastUptime: TimeInterval?
    private var _armedDistanceMeters: Double = 0

    // Active ride state
    private var tripStartedAt: Date?
    private var startProfileID: UUID?
    private var startVehicleNameSnapshot: String = "历史车辆"
    private var lastIntegrateUptime: TimeInterval?
    private var tripDistanceKm: Double = 0
    private var tripMovingSeconds: TimeInterval = 0
    private var tripActiveSeconds: TimeInterval = 0
    private var tripTotalSeconds: TimeInterval = 0
    private var tripNetEnergyWh: Double = 0
    private var authoritativeEnergyDistanceKm: Double = 0
    private var authoritativeDistanceKm: Double = 0
    private var phoneDistanceKm: Double = 0
    private var authoritativeActiveSeconds: TimeInterval = 0
    private var phoneActiveSeconds: TimeInterval = 0
    private var authoritativePowerSamples: Int = 0
    private var lastAuthoritativeOrigin: TelemetryOrigin?
    private var lastPrimaryOrigin: TelemetryOrigin?

    private var smoothedDynamicWhPerKm: Double?
    private var maxSpeedKmh: Double = 0
    private var peakPowerWatts: Double = 0
    private var peakRegenWatts: Double = 0
    private var speedHistory: [Double] = []
    private var lastHistoryAppendUptime: TimeInterval = -1000

    private var tripSamples: [RideSamplePoint] = []
    private var lastSampleRecordUptime: TimeInterval = -1000
    private var tripStartBatteryPct: Double?
    private var tripEndBatteryPct: Double?
    private var tripMinVoltageV: Double?
    private var tripMaxVoltageV: Double?

    private var lastSpeedForG: Double = 0
    private var lastSpeedGUptime: TimeInterval = 0

    public init() {}

    public var armedDistanceMeters: Double {
        lock.withLock { _armedDistanceMeters }
    }

    public var armedSampleCount: Int {
        lock.withLock { armedPreBuffer.count }
    }

    public var currentTripDistanceKm: Double {
        lock.withLock { tripDistanceKm }
    }

    public var currentTripActiveSeconds: TimeInterval {
        lock.withLock { tripActiveSeconds }
    }

    public var hasActiveTripData: Bool {
        lock.withLock {
            tripStartedAt != nil || tripDistanceKm > 0.001 || tripTotalSeconds >= 1.0
        }
    }

    public var currentSampleCount: Int {
        lock.withLock { tripSamples.count }
    }

    public func beginArmedPreBuffer(profile: VehicleProfile? = nil) {
        lock.withLock {
            resetTripLocked()
            if let profile {
                startProfileID = profile.id
                startVehicleNameSnapshot = profile.name
            }
        }
    }

    public func discardArmedPreBuffer() {
        lock.withLock {
            armedPreBuffer.removeAll()
            armedLastUptime = nil
            _armedDistanceMeters = 0
        }
    }

    public func commitArmedPreBuffer(profile: VehicleProfile?) {
        lock.withLock {
            if let profile {
                startProfileID = startProfileID ?? profile.id
                if startVehicleNameSnapshot == "历史车辆" {
                    startVehicleNameSnapshot = profile.name
                }
            }
            let buffered = armedPreBuffer
            armedPreBuffer.removeAll()
            armedLastUptime = nil
            _armedDistanceMeters = 0

            guard !buffered.isEmpty else { return }
            let configuredWhPerKm = max(8.0, profile?.batteryPack.baseWhPerKm ?? 28.0)

            for sample in buffered {
                integrateRidingStepLocked(
                    speedKmh: sample.speedKmh,
                    powerWatts: sample.powerWatts,
                    speedOrigin: sample.speedOrigin,
                    powerOrigin: sample.powerOrigin,
                    voltageV: sample.voltageV,
                    batteryPercent: sample.batteryPercent,
                    latitude: sample.latitude,
                    longitude: sample.longitude,
                    altitudeM: sample.altitudeM,
                    gpsAccuracyM: sample.gpsAccuracyM,
                    hasGPSFix: sample.hasGPSFix,
                    configuredWhPerKm: configuredWhPerKm,
                    allowTripIntegration: true,
                    allowGPSRecording: true,
                    nowUptime: sample.uptime,
                    nowDate: sample.date
                )
            }
        }
    }

    public func beginManualTrip(profile: VehicleProfile?, at date: Date = Date(), uptime: TimeInterval) {
        lock.withLock {
            resetTripLocked()
            tripStartedAt = date
            startProfileID = profile?.id
            startVehicleNameSnapshot = profile?.name ?? "历史车辆"
            lastIntegrateUptime = uptime.isFinite ? uptime : nil
        }
    }

    public func resetTrip() {
        lock.withLock {
            resetTripLocked()
        }
    }

    /// Records one telemetry step for either `.armed` (pre-buffer only) or active riding/grace phases.
    @discardableResult
    public func recordStep(
        snapshot: UnifiedRideSnapshot,
        profile: VehicleProfile?,
        phase: AutoRideSessionController.Phase,
        allowTripIntegration: Bool,
        allowGPSRecording: Bool,
        nowUptime: TimeInterval,
        nowDate: Date = Date()
    ) -> TripMetricsInput {
        lock.withLock {
            let configuredWhPerKm = max(8.0, profile?.batteryPack.baseWhPerKm ?? 28.0)
            let safeSnapshotC = snapshot.circumferenceMeters.isFinite
                ? snapshot.circumferenceMeters
                : CalibrationSpec.defaultCircumferenceMeters
            let circumference = profile?.calibration.circumferenceMeters ?? safeSnapshotC

            guard nowUptime.isFinite else {
                let fallbackUptime = (phase == .armed ? armedLastUptime : lastIntegrateUptime) ?? 0
                return currentMetricsLocked(
                    configuredWhPerKm: configuredWhPerKm,
                    circumference: circumference,
                    speedKmh: 0,
                    nowUptime: fallbackUptime
                )
            }

            if startProfileID == nil, let profile {
                startProfileID = profile.id
                startVehicleNameSnapshot = profile.name
            }

            let speedKmh = snapshot.speedKmh.flatMap { $0.isFinite ? max(0, $0) : nil } ?? 0
            let speedOrigin = snapshot.ownership[.speed]
            let powerOrigin = snapshot.ownership[.power]
            let validPower: Double? = snapshot.powerWatts.flatMap { $0.isFinite ? $0 : nil }
            let validVoltage: Double? = (snapshot.batteryVoltageVolts ?? snapshot.busVoltageVolts)
                .flatMap { ($0.isFinite && $0 > 1.0) ? $0 : nil }
            let validPercent: Double? = snapshot.batteryPercent.flatMap { $0.isFinite ? max(0, min(100, $0)) : nil }

            if phase == .armed {
                if let prev = armedLastUptime, nowUptime <= prev {
                    return currentMetricsLocked(
                        configuredWhPerKm: configuredWhPerKm,
                        circumference: circumference,
                        speedKmh: speedKmh,
                        nowUptime: prev
                    )
                }
                var stepMeters = 0.0
                if let prev = armedLastUptime {
                    let dt = nowUptime - prev
                    if dt > 0 && dt < 3.0 && speedKmh >= 1.0 {
                        stepMeters = (speedKmh / 3.6) * dt
                        _armedDistanceMeters += stepMeters
                    }
                }
                armedLastUptime = nowUptime
                armedPreBuffer.append(ArmedSample(
                    date: nowDate,
                    uptime: nowUptime,
                    speedKmh: speedKmh,
                    powerWatts: validPower,
                    speedOrigin: speedOrigin,
                    powerOrigin: powerOrigin,
                    voltageV: validVoltage,
                    batteryPercent: validPercent,
                    latitude: allowGPSRecording ? snapshot.latitudeWGS84 : nil,
                    longitude: allowGPSRecording ? snapshot.longitudeWGS84 : nil,
                    altitudeM: allowGPSRecording ? snapshot.altitudeMeters : nil,
                    gpsAccuracyM: allowGPSRecording ? snapshot.gpsAccuracyMeters : nil,
                    hasGPSFix: allowGPSRecording ? snapshot.hasGPSFix : false,
                    stepMeters: stepMeters
                ))
                while armedPreBuffer.count > 240 {
                    armedPreBuffer.removeFirst()
                    if !armedPreBuffer.isEmpty {
                        _armedDistanceMeters = max(0, _armedDistanceMeters - armedPreBuffer[0].stepMeters)
                        armedPreBuffer[0].stepMeters = 0
                    } else {
                        _armedDistanceMeters = 0
                    }
                }
                return currentMetricsLocked(
                    configuredWhPerKm: configuredWhPerKm,
                    circumference: circumference,
                    speedKmh: speedKmh,
                    nowUptime: nowUptime
                )
            }

            integrateRidingStepLocked(
                speedKmh: speedKmh,
                powerWatts: validPower,
                speedOrigin: speedOrigin,
                powerOrigin: powerOrigin,
                voltageV: validVoltage,
                batteryPercent: validPercent,
                latitude: snapshot.latitudeWGS84,
                longitude: snapshot.longitudeWGS84,
                altitudeM: snapshot.altitudeMeters,
                gpsAccuracyM: snapshot.gpsAccuracyMeters,
                hasGPSFix: snapshot.hasGPSFix,
                configuredWhPerKm: configuredWhPerKm,
                allowTripIntegration: allowTripIntegration,
                allowGPSRecording: allowGPSRecording,
                nowUptime: nowUptime,
                nowDate: nowDate
            )

            return currentMetricsLocked(
                configuredWhPerKm: configuredWhPerKm,
                circumference: circumference,
                speedKmh: speedKmh,
                nowUptime: nowUptime
            )
        }
    }

    public func buildCurrentTripSnapshotDetail(
        circumferenceMeters: Double,
        profile: VehicleProfile?,
        now: Date = Date()
    ) -> (record: RideSessionRecord, detail: RideDetailLog)? {
        lock.withLock {
            guard !tripSamples.isEmpty || tripDistanceKm >= 0.01 || tripTotalSeconds >= 5.0 else {
                return nil
            }
            return makeSnapshotLocked(circumferenceMeters: circumferenceMeters, profile: profile, now: now)
        }
    }

    public func makeArchiveRecord(
        circumferenceMeters: Double,
        profile: VehicleProfile?,
        now: Date = Date()
    ) -> (record: RideSessionRecord, detail: RideDetailLog) {
        lock.withLock {
            makeSnapshotLocked(circumferenceMeters: circumferenceMeters, profile: profile, now: now)
        }
    }

    /// Updates the in-flight ride's cached vehicle name snapshot if it belongs to `profileID`.
    public func updateVehicleName(forProfileID profileID: UUID, newName: String) {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        lock.withLock {
            if startProfileID == profileID {
                startVehicleNameSnapshot = trimmed
            }
        }
    }

    // MARK: - Private Locked Helpers

    private func resetTripLocked() {
        armedPreBuffer.removeAll()
        armedLastUptime = nil
        _armedDistanceMeters = 0

        tripStartedAt = nil
        startProfileID = nil
        startVehicleNameSnapshot = "历史车辆"
        lastIntegrateUptime = nil
        tripDistanceKm = 0
        tripMovingSeconds = 0
        tripActiveSeconds = 0
        tripTotalSeconds = 0
        tripNetEnergyWh = 0
        authoritativeEnergyDistanceKm = 0
        authoritativeDistanceKm = 0
        phoneDistanceKm = 0
        authoritativeActiveSeconds = 0
        phoneActiveSeconds = 0
        authoritativePowerSamples = 0
        lastAuthoritativeOrigin = nil
        lastPrimaryOrigin = nil
        smoothedDynamicWhPerKm = nil
        maxSpeedKmh = 0
        peakPowerWatts = 0
        peakRegenWatts = 0
        speedHistory.removeAll()
        lastHistoryAppendUptime = -1000
        tripSamples.removeAll()
        lastSampleRecordUptime = -1000
        tripStartBatteryPct = nil
        tripEndBatteryPct = nil
        tripMinVoltageV = nil
        tripMaxVoltageV = nil
        lastSpeedForG = 0
        lastSpeedGUptime = 0
    }

    private func integrateRidingStepLocked(
        speedKmh: Double,
        powerWatts: Double?,
        speedOrigin: TelemetryOrigin?,
        powerOrigin: TelemetryOrigin?,
        voltageV: Double?,
        batteryPercent: Double?,
        latitude: Double?,
        longitude: Double?,
        altitudeM: Double?,
        gpsAccuracyM: Double?,
        hasGPSFix: Bool,
        configuredWhPerKm: Double,
        allowTripIntegration: Bool,
        allowGPSRecording: Bool,
        nowUptime: TimeInterval,
        nowDate: Date
    ) {
        if let prev = lastIntegrateUptime, nowUptime <= prev {
            return
        }
        let speedDomain = speedOrigin?.domain
        let isPhoneSpeed = speedDomain == .phoneSensor
        let effectiveSpeedKmh = (!allowGPSRecording && isPhoneSpeed) ? 0.0 : speedKmh
        let hasAuthPower = Self.isAuthoritativePowerDomain(powerOrigin?.domain) && powerWatts != nil

        if let speedOrigin {
            if allowGPSRecording || !isPhoneSpeed {
                lastPrimaryOrigin = speedOrigin
            }
        }
        if hasAuthPower, let powerOrigin {
            lastAuthoritativeOrigin = powerOrigin
            authoritativePowerSamples += 1
        }

        if let prev = lastIntegrateUptime {
            let dt = nowUptime - prev
            if allowTripIntegration && dt > 0 && dt < 3.0 {
                if effectiveSpeedKmh >= 0.8 || tripStartedAt != nil {
                    if tripStartedAt == nil { tripStartedAt = nowDate }
                    tripTotalSeconds += dt

                    if effectiveSpeedKmh >= 1.0 || abs(powerWatts ?? 0) >= 100.0 {
                        tripActiveSeconds += dt
                    }

                    if let speedDomain {
                        if Self.isAuthoritativePowerDomain(speedDomain) {
                            authoritativeActiveSeconds += dt
                        } else if speedDomain == .phoneSensor && allowGPSRecording {
                            phoneActiveSeconds += dt
                        }
                    }

                    if effectiveSpeedKmh >= 1.0 {
                        tripMovingSeconds += dt
                        let dKm = (effectiveSpeedKmh / 3600.0) * dt
                        tripDistanceKm += dKm
                        if let speedDomain {
                            if Self.isAuthoritativePowerDomain(speedDomain) {
                                authoritativeDistanceKm += dKm
                                if hasAuthPower, let p = powerWatts {
                                    tripNetEnergyWh += (p / 3600.0) * dt
                                    authoritativeEnergyDistanceKm += dKm
                                }
                            } else if speedDomain == .phoneSensor && allowGPSRecording {
                                phoneDistanceKm += dKm
                            }
                        }
                    }
                }
            }
        }
        lastIntegrateUptime = nowUptime

        if allowTripIntegration {
            if effectiveSpeedKmh > maxSpeedKmh { maxSpeedKmh = effectiveSpeedKmh }
            if let p = powerWatts {
                if p > peakPowerWatts { peakPowerWatts = p }
                if p < -20, abs(p) > peakRegenWatts { peakRegenWatts = abs(p) }
            }
        }

        if nowUptime - lastHistoryAppendUptime >= 1.0 {
            lastHistoryAppendUptime = nowUptime
            speedHistory.append(effectiveSpeedKmh)
            if speedHistory.count > Self.historyCapacity {
                speedHistory.removeFirst(speedHistory.count - Self.historyCapacity)
            }
        }

        let effectiveWhPerKm = computeEffectiveWhPerKmLocked(configuredWhPerKm: configuredWhPerKm)

        if allowTripIntegration && tripStartedAt != nil {
            if let pct = batteryPercent, pct > 0.1 {
                if tripStartBatteryPct == nil { tripStartBatteryPct = pct }
                tripEndBatteryPct = pct
            }
            if let v = voltageV, v > 1.0 {
                tripMinVoltageV = tripMinVoltageV.map { min($0, v) } ?? v
                tripMaxVoltageV = tripMaxVoltageV.map { max($0, v) } ?? v
            }

            let isActiveMotion = effectiveSpeedKmh >= 0.8 || abs(powerWatts ?? 0) >= 30.0
            let sampleInterval: TimeInterval = isActiveMotion ? 1.0 : 5.0
            if tripSamples.isEmpty || (nowUptime - lastSampleRecordUptime >= sampleInterval) {
                lastSampleRecordUptime = nowUptime
                var sampleLat: Double?
                var sampleLon: Double?
                var sampleAlt: Double?
                if allowGPSRecording,
                   hasGPSFix,
                   let lat = latitude, let lon = longitude,
                   lat.isFinite, lon.isFinite,
                   let acc = gpsAccuracyM, acc.isFinite, acc >= 0 && acc <= 45.0 {
                    sampleLat = lat
                    sampleLon = lon
                    sampleAlt = altitudeM.flatMap { $0.isFinite ? $0 : nil }
                }

                let point = RideSamplePoint(
                    elapsedSec: tripTotalSeconds,
                    speedKmh: effectiveSpeedKmh,
                    powerWatts: powerWatts ?? 0,
                    voltageV: voltageV ?? 0,
                    batteryPercent: batteryPercent ?? 0,
                    whPerKm: effectiveWhPerKm,
                    cumulativeEnergyWh: max(0, tripNetEnergyWh),
                    latitude: sampleLat,
                    longitude: sampleLon,
                    altitudeM: sampleAlt
                )
                tripSamples.append(point)
                if tripSamples.count > Self.maxStoredSamplesPerRide {
                    var thinned: [RideSamplePoint] = []
                    thinned.reserveCapacity(tripSamples.count / 2 + 2)
                    for (idx, item) in tripSamples.enumerated()
                        where idx == 0 || idx == tripSamples.count - 1 || idx % 2 == 0 {
                        thinned.append(item)
                    }
                    tripSamples = thinned
                }
            }
        }
    }

    private func computeEffectiveWhPerKmLocked(configuredWhPerKm: Double) -> Double {
        guard authoritativeEnergyDistanceKm >= 0.2 else {
            smoothedDynamicWhPerKm = configuredWhPerKm
            return configuredWhPerKm
        }
        let rawMeasured = max(
            10.0,
            min(120.0, max(0.0, tripNetEnergyWh) / max(0.001, authoritativeEnergyDistanceKm))
        )
        let weight = min(0.85, authoritativeEnergyDistanceKm / (authoritativeEnergyDistanceKm + 1.5))
        let target = configuredWhPerKm * (1.0 - weight) + rawMeasured * weight
        if let prev = smoothedDynamicWhPerKm {
            let next = prev + (target - prev) * 0.12
            smoothedDynamicWhPerKm = next
            return next
        }
        smoothedDynamicWhPerKm = target
        return target
    }

    private func currentMetricsLocked(
        configuredWhPerKm: Double,
        circumference: Double,
        speedKmh: Double,
        nowUptime: TimeInterval
    ) -> TripMetricsInput {
        let avgSpeed = tripMovingSeconds > 2.0 ? (tripDistanceKm / (tripMovingSeconds / 3600.0)) : 0
        let effectiveWh = computeEffectiveWhPerKmLocked(configuredWhPerKm: configuredWhPerKm)

        var computedG: Double?
        let dtG = nowUptime - lastSpeedGUptime
        if lastSpeedGUptime <= 0 || dtG >= 3.0 || dtG < 0 {
            lastSpeedForG = speedKmh
            lastSpeedGUptime = nowUptime
            computedG = nil
        } else if dtG >= 0.15 {
            let dvMs = (speedKmh - lastSpeedForG) / 3.6
            let accelG = (dvMs / dtG) / 9.80665
            computedG = max(-1.2, min(1.2, accelG))
            lastSpeedForG = speedKmh
            lastSpeedGUptime = nowUptime
        }

        return TripMetricsInput(
            tripDistanceKm: tripDistanceKm,
            tripDurationSec: tripTotalSeconds,
            maxSpeedKmh: maxSpeedKmh,
            avgSpeedKmh: avgSpeed,
            peakPowerWatts: peakPowerWatts,
            peakRegenWatts: peakRegenWatts,
            tripEnergyWh: max(0, tripNetEnergyWh),
            effectiveWhPerKm: effectiveWh,
            circumferenceMeters: circumference,
            speedHistory: speedHistory,
            fallbackLongitudinalG: computedG
        )
    }

    private func makeSnapshotLocked(
        circumferenceMeters: Double,
        profile: VehicleProfile?,
        now: Date
    ) -> (record: RideSessionRecord, detail: RideDetailLog) {
        let start = tripStartedAt ?? now.addingTimeInterval(-tripTotalSeconds)
        let avg = tripMovingSeconds > 1.0 ? (tripDistanceKm / (tripMovingSeconds / 3600.0)) : 0
        let netWh = max(0, tripNetEnergyWh)
        let avgWhPerKm: Double? = authoritativeEnergyDistanceKm >= 0.05
            ? (netWh / authoritativeEnergyDistanceKm)
            : smoothedDynamicWhPerKm
        let hasGPS = tripSamples.contains { $0.coordinateWGS84 != nil }

        let resolvedDomain: TelemetryDomain?
        let resolvedSourceRaw: String?
        if authoritativeDistanceKm > 0 || phoneDistanceKm > 0 {
            if authoritativeDistanceKm >= phoneDistanceKm {
                resolvedDomain = lastAuthoritativeOrigin?.domain ?? lastPrimaryOrigin?.domain ?? .controller
                resolvedSourceRaw = lastAuthoritativeOrigin?.pluginID ?? lastPrimaryOrigin?.pluginID ?? "controller"
            } else {
                resolvedDomain = .phoneSensor
                resolvedSourceRaw = "gps_imu"
            }
        } else if authoritativeActiveSeconds > 0 || phoneActiveSeconds > 0 {
            if authoritativeActiveSeconds >= phoneActiveSeconds {
                resolvedDomain = lastAuthoritativeOrigin?.domain ?? lastPrimaryOrigin?.domain ?? .controller
                resolvedSourceRaw = lastAuthoritativeOrigin?.pluginID ?? lastPrimaryOrigin?.pluginID ?? "controller"
            } else {
                resolvedDomain = .phoneSensor
                resolvedSourceRaw = "gps_imu"
            }
        } else {
            resolvedDomain = lastPrimaryOrigin?.domain
            resolvedSourceRaw = lastPrimaryOrigin?.pluginID ?? (resolvedDomain == .phoneSensor ? "gps_imu" : nil)
        }

        let hasAuthoritativePower = authoritativePowerSamples > 0
            && (resolvedDomain == .controller || resolvedDomain == .vehicleHead || resolvedDomain == .batteryBMS)

        let resolvedProfileID = profile?.id ?? startProfileID
        let resolvedVehicleName = profile?.name ?? startVehicleNameSnapshot

        let record = RideSessionRecord(
            vehicleProfileID: resolvedProfileID,
            vehicleNameSnapshot: resolvedVehicleName,
            startedAt: start,
            endedAt: now,
            distanceKm: tripDistanceKm,
            durationSec: tripTotalSeconds,
            maxSpeedKmh: maxSpeedKmh,
            avgSpeedKmh: avg,
            peakPowerWatts: peakPowerWatts,
            peakRegenWatts: peakRegenWatts,
            circumferenceMeters: circumferenceMeters,
            primarySourceRaw: resolvedSourceRaw,
            primaryDomain: resolvedDomain,
            hasAuthoritativePowerSource: hasAuthoritativePower,
            netEnergyWh: netWh > 0 ? netWh : nil,
            avgWhPerKm: avgWhPerKm,
            startBatteryPercent: tripStartBatteryPct,
            endBatteryPercent: tripEndBatteryPct,
            minVoltageV: tripMinVoltageV,
            maxVoltageV: tripMaxVoltageV,
            sampleCount: tripSamples.count,
            hasGPSRoute: hasGPS
        )
        let detail = RideDetailLog(rideId: record.id, samples: tripSamples)
        return (record, detail)
    }

    private static func isAuthoritativePowerDomain(_ domain: TelemetryDomain?) -> Bool {
        guard let domain else { return false }
        return domain == .controller || domain == .vehicleHead || domain == .batteryBMS
    }
}
