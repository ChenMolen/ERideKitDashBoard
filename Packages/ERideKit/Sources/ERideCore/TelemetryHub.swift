import Foundation
import ERideDomain

/// Trip-level integration metrics supplied to `TelemetryHub.produceSnapshot(...)`.
public struct TripMetricsInput: Equatable, Sendable {
    public static let zero = TripMetricsInput()

    public var tripDistanceKm: Double
    public var tripDurationSec: TimeInterval
    public var maxSpeedKmh: Double
    public var avgSpeedKmh: Double
    public var peakPowerWatts: Double
    public var peakRegenWatts: Double
    public var tripEnergyWh: Double
    public var effectiveWhPerKm: Double
    public var circumferenceMeters: Double
    public var speedHistory: [Double]
    public var fallbackLongitudinalG: Double?

    public init(
        tripDistanceKm: Double = 0,
        tripDurationSec: TimeInterval = 0,
        maxSpeedKmh: Double = 0,
        avgSpeedKmh: Double = 0,
        peakPowerWatts: Double = 0,
        peakRegenWatts: Double = 0,
        tripEnergyWh: Double = 0,
        effectiveWhPerKm: Double = 28.0,
        circumferenceMeters: Double = CalibrationSpec.defaultCircumferenceMeters,
        speedHistory: [Double] = [],
        fallbackLongitudinalG: Double? = nil
    ) {
        self.tripDistanceKm = tripDistanceKm
        self.tripDurationSec = tripDurationSec
        self.maxSpeedKmh = maxSpeedKmh
        self.avgSpeedKmh = avgSpeedKmh
        self.peakPowerWatts = peakPowerWatts
        self.peakRegenWatts = peakRegenWatts
        self.tripEnergyWh = tripEnergyWh
        self.effectiveWhPerKm = effectiveWhPerKm
        self.circumferenceMeters = circumferenceMeters
        self.speedHistory = speedHistory
        self.fallbackLongitudinalG = fallbackLongitudinalG
    }
}

/// Central telemetry cache and snapshot producer combining `FieldArbiter` and `BatteryResolver`.
public final class TelemetryHub: @unchecked Sendable {
    private struct ObservationKey: Hashable {
        let domain: TelemetryDomain
        let pluginID: String
    }

    private let lock = NSLock()
    private var observations: [ObservationKey: TelemetryObservation] = [:]
    private var lastOwnership: FieldOwnershipMap?
    private var batteryResolver = BatteryResolver()
    private var lastBatteryProfileID: UUID?
    private var lastBatteryPlatform: BatteryVoltagePlatform?
    private var lastBatteryChemistry: BatteryChemistry?
    private var lastBatteryVoltageOrigin: TelemetryOrigin?

    public init() {}

    /// Publishes an observation keyed by `(domain, pluginID)` with a monotonic `observedUptime` guard.
    public func publish(_ observation: TelemetryObservation) {
        guard observation.observedUptime.isFinite else { return }
        let key = ObservationKey(domain: observation.origin.domain, pluginID: observation.origin.pluginID)
        lock.withLock {
            if let existing = observations[key], observation.observedUptime < existing.observedUptime {
                return
            }
            observations[key] = observation
        }
    }

    public func removeObservations(domain: TelemetryDomain, pluginID: String? = nil) {
        lock.withLock {
            if let pluginID {
                observations.removeValue(forKey: ObservationKey(domain: domain, pluginID: pluginID))
            } else {
                observations = observations.filter { $0.key.domain != domain }
            }
        }
    }

    public func clearAll() {
        lock.withLock {
            observations.removeAll()
            lastOwnership = nil
            batteryResolver.reset()
            lastBatteryProfileID = nil
            lastBatteryPlatform = nil
            lastBatteryChemistry = nil
            lastBatteryVoltageOrigin = nil
        }
    }

    public func resetBatteryResolver() {
        lock.withLock {
            batteryResolver.reset()
            lastBatteryProfileID = nil
            lastBatteryPlatform = nil
            lastBatteryChemistry = nil
            lastBatteryVoltageOrigin = nil
        }
    }

    public func latestObservations(nowUptime: TimeInterval? = nil) -> [TelemetryObservation] {
        let all = lock.withLock { Array(observations.values) }
        guard let nowUptime else { return all }
        return all.filter { FieldArbiter.isFresh($0, nowUptime: nowUptime) }
    }

    public func buildWaterfall(profile: VehicleProfile?, nowUptime: TimeInterval) -> DataSourceWaterfall {
        let snapshotObs = lock.withLock { Array(observations.values) }
        return FieldArbiter.buildWaterfall(profile: profile, observations: snapshotObs, nowUptime: nowUptime)
    }

    public func produceSnapshot(
        profile: VehicleProfile?,
        tripMetrics: TripMetricsInput = .zero,
        displayStats: DisplayStats = DisplayStats(),
        navigation: NavigationHUDState? = nil,
        weather: WeatherReading? = nil,
        allowGPSFallback: Bool = true,
        capabilityRouter: CapabilityRouter? = nil,
        nowUptime: TimeInterval,
        nowDate: Date = Date()
    ) -> (snapshot: UnifiedRideSnapshot, ownership: FieldOwnershipMap, powerEvidences: [PowerEvidence]) {
        let packSpec = profile?.batteryPack ?? BatteryPackSpec()
        let fieldAuthority = profile?.fieldAuthority ?? FieldAuthorityPolicy()
        let rangePolicy = profile?.rangePolicy ?? RangePolicy()
        let rawMaxPowerWatts = profile?.scale.maxPowerWatts ?? 3000.0
        let maxPowerWatts = (rawMaxPowerWatts.isFinite && rawMaxPowerWatts >= 500.0) ? rawMaxPowerWatts : 3000.0
        let rawCircumference = profile?.calibration.circumferenceMeters ?? tripMetrics.circumferenceMeters
        let circumference = (rawCircumference.isFinite && rawCircumference >= 0.20 && rawCircumference <= 3.50)
            ? rawCircumference
            : CalibrationSpec.defaultCircumferenceMeters

        let snapshotObs = lock.withLock { Array(observations.values) }
        let arb = FieldArbiter.arbitrate(
            profile: profile,
            observations: snapshotObs,
            allowGPSFallback: allowGPSFallback,
            nowUptime: nowUptime
        )

        let fallbackWhPerKm = (packSpec.baseWhPerKm.isFinite && packSpec.baseWhPerKm > 1.0)
            ? max(8.0, packSpec.baseWhPerKm)
            : 28.0
        let effectiveWh = (tripMetrics.effectiveWhPerKm.isFinite && tripMetrics.effectiveWhPerKm > 1.0)
            ? tripMetrics.effectiveWhPerKm
            : fallbackWhPerKm
        let safeTripDistanceKm = Self.finiteNonNegative(tripMetrics.tripDistanceKm)
        let safeTripDurationSec = Self.finiteNonNegative(tripMetrics.tripDurationSec)
        let safeMaxSpeedKmh = Self.finiteNonNegative(tripMetrics.maxSpeedKmh)
        let safeAvgSpeedKmh = Self.finiteNonNegative(tripMetrics.avgSpeedKmh)
        let safePeakPowerWatts = Self.finiteNonNegative(tripMetrics.peakPowerWatts)
        let safePeakRegenWatts = Self.finiteNonNegative(tripMetrics.peakRegenWatts)
        let safeTripEnergyWh = Self.finiteNonNegative(tripMetrics.tripEnergyWh)
        let safeSpeedHistory = tripMetrics.speedHistory.filter { $0.isFinite && $0 >= 0 }
        let safeFallbackG = tripMetrics.fallbackLongitudinalG.flatMap { $0.isFinite ? $0 : nil }
        let safeNowUptime = nowUptime.isFinite ? nowUptime : 0

        let voltageOrigin = arb.ownership[.batteryVoltage]
        let batteryRes = lock.withLock {
            let contextChanged = lastBatteryProfileID != profile?.id
                || lastBatteryPlatform != packSpec.platform
                || lastBatteryChemistry != packSpec.chemistry
                || lastBatteryVoltageOrigin != voltageOrigin
            if contextChanged {
                batteryResolver.reset()
                lastBatteryProfileID = profile?.id
                lastBatteryPlatform = packSpec.platform
                lastBatteryChemistry = packSpec.chemistry
                lastBatteryVoltageOrigin = voltageOrigin
            }
            return batteryResolver.resolve(
                arbitratedPercent: arb.batteryPercent,
                arbitratedVoltage: arb.batteryVoltageVolts,
                currentAmps: arb.lineCurrentAmps,
                arbitratedRangeKm: arb.estimatedRangeKm,
                packSpec: packSpec,
                fieldAuthority: fieldAuthority,
                rangePolicy: rangePolicy,
                effectiveWhPerKm: effectiveWh
            )
        }

        var finalOwners = arb.ownership.owners
        var resolvedBatteryOrigin = arb.batteryOrigin
        if batteryRes.batteryIsEstimated {
            if batteryRes.percent != nil, let vOrigin = finalOwners[.batteryVoltage] {
                let estOrigin = TelemetryOrigin(
                    domain: vOrigin.domain,
                    pluginID: vOrigin.pluginID,
                    displayLabel: "电压估算 (\(vOrigin.displayLabel))"
                )
                finalOwners[.batteryPercent] = estOrigin
                resolvedBatteryOrigin = estOrigin
            } else {
                finalOwners.removeValue(forKey: .batteryPercent)
            }
        }
        let finalOwnership = FieldOwnershipMap(owners: finalOwners)

        let hasPowerData = arb.powerWatts != nil
        let powerW = arb.powerWatts ?? 0
        let powerFraction = hasPowerData
            ? max(0.0, min(1.0, powerW / max(500.0, maxPowerWatts)))
            : 0.0
        let powerLevel = PowerFXState.classifyPowerLevel(
            powerW: powerW,
            hasPowerData: hasPowerData,
            powerFraction: powerFraction,
            speedKmh: arb.speedKmh ?? 0
        )

        let snapshot = UnifiedRideSnapshot(
            timestamp: nowDate,
            uptime: safeNowUptime,
            isSimulated: false,
            tripDistanceKm: safeTripDistanceKm,
            tripDurationSec: safeTripDurationSec,
            maxSpeedKmh: safeMaxSpeedKmh,
            avgSpeedKmh: safeAvgSpeedKmh,
            peakPowerWatts: safePeakPowerWatts,
            peakRegenWatts: safePeakRegenWatts,
            tripEnergyWh: safeTripEnergyWh,
            effectiveWhPerKm: effectiveWh,
            circumferenceMeters: circumference,
            speedHistory: safeSpeedHistory,
            primaryOrigin: arb.primaryOrigin,
            ownership: finalOwnership,
            speedKmh: arb.speedKmh,
            powerWatts: arb.powerWatts,
            powerLevel: powerLevel,
            motorRPM: arb.motorRPM,
            busVoltageVolts: arb.busVoltageVolts,
            lineCurrentAmps: arb.lineCurrentAmps,
            phaseCurrentAmps: arb.phaseCurrentAmps,
            controllerTempC: arb.controllerTempC,
            motorTempC: arb.motorTempC,
            controllerFaultFlags: arb.controllerFaultFlags,
            controllerGear: arb.controllerGear,
            batteryPercent: batteryRes.percent,
            batteryVoltageVolts: batteryRes.voltageVolts,
            batteryNominalVoltage: batteryRes.nominalVoltage,
            batteryIsEstimated: batteryRes.batteryIsEstimated,
            batteryOrigin: resolvedBatteryOrigin,
            estimatedRangeKm: batteryRes.estimatedRangeKm,
            rangeMode: batteryRes.rangeMode,
            altitudeMeters: arb.altitudeMeters,
            headingDegrees: arb.headingDegrees,
            gpsAccuracyMeters: arb.gpsAccuracyMeters,
            hasGPSFix: arb.hasGPSFix,
            latitudeWGS84: arb.latitudeWGS84,
            longitudeWGS84: arb.longitudeWGS84,
            leanAngleDeg: arb.leanAngleDeg,
            longitudinalG: arb.longitudinalG ?? safeFallbackG,
            lateralG: arb.lateralG,
            vehicleHeadConnected: arb.vehicleHeadConnected,
            controllerConnected: arb.controllerConnected,
            controllerDeviceName: arb.controllerDeviceName,
            controllerFrameRateHz: arb.controllerFrameRateHz,
            batteryBMSConnected: arb.batteryBMSConnected,
            displayConnected: displayStats.dashboardConnected,
            displayProjectionActive: displayStats.isRunning,
            displayStatusText: displayStats.statusMessage,
            vehicleMainPowerOn: arb.vehicleMainPowerOn,
            vehicleStatusRaw: arb.vehicleStatusRaw,
            tirePressure: arb.tirePressure,
            navigation: navigation,
            weather: weather
        )

        let ownershipChanged: Bool = lock.withLock {
            if lastOwnership != finalOwnership {
                lastOwnership = finalOwnership
                return true
            }
            return false
        }
        if ownershipChanged {
            capabilityRouter?.notifyFieldOwnership(finalOwnership)
        }

        return (snapshot, finalOwnership, arb.powerEvidences)
    }

    private static func finiteNonNegative(_ value: Double, defaultValue: Double = 0) -> Double {
        (value.isFinite && value >= 0) ? value : defaultValue
    }
}
