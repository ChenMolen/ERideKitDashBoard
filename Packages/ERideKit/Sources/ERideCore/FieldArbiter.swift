import Foundation
import ERideDomain

/// Pure per-field telemetry arbitration and live/preview `DataSourceWaterfall` builder.
public enum FieldArbiter {
    public struct ArbitrationResult: Equatable, Sendable {
        public var ownership: FieldOwnershipMap
        public var primaryOrigin: TelemetryOrigin?
        public var batteryOrigin: TelemetryOrigin?

        public var speedKmh: Double?
        public var motorRPM: Int?
        public var controllerGear: Int?
        public var controllerFaultFlags: UInt32?
        public var controllerFrameRateHz: Double?
        public var controllerDeviceName: String?

        public var powerWatts: Double?
        public var busVoltageVolts: Double?
        public var lineCurrentAmps: Double?
        public var phaseCurrentAmps: Double?

        public var batteryPercent: Double?
        public var batteryVoltageVolts: Double?
        public var estimatedRangeKm: Double?

        public var controllerTempC: Double?
        public var motorTempC: Double?
        public var tirePressure: TirePressureReading?

        public var altitudeMeters: Double?
        public var headingDegrees: Double?
        public var gpsAccuracyMeters: Double?
        public var hasGPSFix: Bool
        public var latitudeWGS84: Double?
        public var longitudeWGS84: Double?
        public var leanAngleDeg: Double?
        public var longitudinalG: Double?
        public var lateralG: Double?

        public var vehicleMainPowerOn: Bool?
        public var vehicleStatusRaw: UInt16?

        public var vehicleHeadConnected: Bool
        public var controllerConnected: Bool
        public var batteryBMSConnected: Bool

        public var powerEvidences: [PowerEvidence]

        public init(
            ownership: FieldOwnershipMap = FieldOwnershipMap(),
            primaryOrigin: TelemetryOrigin? = nil,
            batteryOrigin: TelemetryOrigin? = nil,
            speedKmh: Double? = nil,
            motorRPM: Int? = nil,
            controllerGear: Int? = nil,
            controllerFaultFlags: UInt32? = nil,
            controllerFrameRateHz: Double? = nil,
            controllerDeviceName: String? = nil,
            powerWatts: Double? = nil,
            busVoltageVolts: Double? = nil,
            lineCurrentAmps: Double? = nil,
            phaseCurrentAmps: Double? = nil,
            batteryPercent: Double? = nil,
            batteryVoltageVolts: Double? = nil,
            estimatedRangeKm: Double? = nil,
            controllerTempC: Double? = nil,
            motorTempC: Double? = nil,
            tirePressure: TirePressureReading? = nil,
            altitudeMeters: Double? = nil,
            headingDegrees: Double? = nil,
            gpsAccuracyMeters: Double? = nil,
            hasGPSFix: Bool = false,
            latitudeWGS84: Double? = nil,
            longitudeWGS84: Double? = nil,
            leanAngleDeg: Double? = nil,
            longitudinalG: Double? = nil,
            lateralG: Double? = nil,
            vehicleMainPowerOn: Bool? = nil,
            vehicleStatusRaw: UInt16? = nil,
            vehicleHeadConnected: Bool = false,
            controllerConnected: Bool = false,
            batteryBMSConnected: Bool = false,
            powerEvidences: [PowerEvidence] = []
        ) {
            self.ownership = ownership
            self.primaryOrigin = primaryOrigin
            self.batteryOrigin = batteryOrigin
            self.speedKmh = speedKmh
            self.motorRPM = motorRPM
            self.controllerGear = controllerGear
            self.controllerFaultFlags = controllerFaultFlags
            self.controllerFrameRateHz = controllerFrameRateHz
            self.controllerDeviceName = controllerDeviceName
            self.powerWatts = powerWatts
            self.busVoltageVolts = busVoltageVolts
            self.lineCurrentAmps = lineCurrentAmps
            self.phaseCurrentAmps = phaseCurrentAmps
            self.batteryPercent = batteryPercent
            self.batteryVoltageVolts = batteryVoltageVolts
            self.estimatedRangeKm = estimatedRangeKm
            self.controllerTempC = controllerTempC
            self.motorTempC = motorTempC
            self.tirePressure = tirePressure
            self.altitudeMeters = altitudeMeters
            self.headingDegrees = headingDegrees
            self.gpsAccuracyMeters = gpsAccuracyMeters
            self.hasGPSFix = hasGPSFix
            self.latitudeWGS84 = latitudeWGS84
            self.longitudeWGS84 = longitudeWGS84
            self.leanAngleDeg = leanAngleDeg
            self.longitudinalG = longitudinalG
            self.lateralG = lateralG
            self.vehicleMainPowerOn = vehicleMainPowerOn
            self.vehicleStatusRaw = vehicleStatusRaw
            self.vehicleHeadConnected = vehicleHeadConnected
            self.controllerConnected = controllerConnected
            self.batteryBMSConnected = batteryBMSConnected
            self.powerEvidences = powerEvidences
        }
    }

    public static func maxAge(for domain: TelemetryDomain) -> TimeInterval {
        switch domain {
        case .controller: return 2.5
        case .vehicleHead: return 12.0
        case .batteryBMS: return 8.0
        case .phoneSensor: return 5.0
        case .simulator: return 2.5
        case .unknown: return 2.5
        }
    }

    public static func isFresh(_ obs: TelemetryObservation, nowUptime: TimeInterval) -> Bool {
        guard obs.observedUptime.isFinite, nowUptime.isFinite, nowUptime >= obs.observedUptime else {
            return false
        }
        return (nowUptime - obs.observedUptime) <= maxAge(for: obs.origin.domain)
    }

    private struct Candidate<T> {
        let value: T
        let origin: TelemetryOrigin
        let observation: TelemetryObservation
    }

    private static func pickFirstFresh<T>(
        for domains: [TelemetryDomain],
        from freshObservations: [TelemetryObservation],
        extractor: (TelemetryObservation) -> T?
    ) -> Candidate<T>? {
        for domain in domains {
            let matching = freshObservations
                .filter { $0.origin.domain == domain }
                .sorted { $0.observedUptime > $1.observedUptime }
            for obs in matching {
                if let value = extractor(obs) {
                    return Candidate(value: value, origin: obs.origin, observation: obs)
                }
            }
        }
        return nil
    }

    private static func finiteDouble(_ value: Double?) -> Double? {
        guard let value, value.isFinite else { return nil }
        return value
    }

    private static func validBatteryVoltage(_ value: Double?) -> Double? {
        guard let value,
              value.isFinite,
              value > VoltageBatteryEstimator.minValidVoltage,
              value < VoltageBatteryEstimator.maxValidVoltage else {
            return nil
        }
        return value
    }

    public static func arbitrate(
        profile: VehicleProfile?,
        observations: [TelemetryObservation],
        allowGPSFallback: Bool = true,
        nowUptime: TimeInterval
    ) -> ArbitrationResult {
        let policy = profile?.fieldAuthority ?? FieldAuthorityPolicy()
        let autoPolicy = profile?.autoRide ?? AutoRidePolicy()
        let fresh = observations.filter { isFresh($0, nowUptime: nowUptime) }

        var owners: [TelemetryField: TelemetryOrigin] = [:]

        // Speed priority (gating .phoneSensor when GPS fallback is disabled)
        let effectiveSpeedDomains = allowGPSFallback
            ? policy.speedPriority
            : policy.speedPriority.filter { $0 != .phoneSensor }
        let speedPick = pickFirstFresh(for: effectiveSpeedDomains, from: fresh) { obs in
            finiteDouble(obs.speedKmh).map { max(0.0, $0) }
        }
        if let speedPick {
            owners[.speed] = speedPick.origin
        }

        // Power priority
        let effectivePowerDomains = allowGPSFallback
            ? policy.powerPriority
            : policy.powerPriority.filter { $0 != .phoneSensor }
        let powerPick = pickFirstFresh(for: effectivePowerDomains, from: fresh) { obs in
            finiteDouble(obs.powerWatts)
        }
        if let powerPick {
            owners[.power] = powerPick.origin
        }

        // Decoupled Battery %
        let batteryPercentPick = pickFirstFresh(for: policy.batteryPercentPriority, from: fresh) { obs -> Double? in
            guard let pct = finiteDouble(obs.batteryPercent) else { return nil }
            return max(0.0, min(100.0, pct))
        }
        if let batteryPercentPick {
            owners[.batteryPercent] = batteryPercentPick.origin
        }

        // Decoupled Battery Voltage V (prefers explicit batteryVoltageVolts, falls back to busVoltageVolts on the same obs)
        let batteryVoltagePick = pickFirstFresh(for: policy.batteryVoltagePriority, from: fresh) { obs in
            validBatteryVoltage(obs.batteryVoltageVolts) ?? validBatteryVoltage(obs.busVoltageVolts)
        }
        if let batteryVoltagePick {
            owners[.batteryVoltage] = batteryVoltagePick.origin
        }

        // Range
        let rangePick = pickFirstFresh(for: policy.rangePriority, from: fresh) { obs -> Double? in
            guard let r = finiteDouble(obs.estimatedRangeKm), r > 0, r < 500 else { return nil }
            return r
        }
        if let rangePick {
            owners[.range] = rangePick.origin
        }

        // Temps
        let controllerTempPick = pickFirstFresh(for: policy.tempPriority, from: fresh) { obs in
            finiteDouble(obs.controllerTempC)
        }
        if let controllerTempPick {
            owners[.controllerTemp] = controllerTempPick.origin
        }

        let motorTempPick = pickFirstFresh(for: policy.tempPriority, from: fresh) { obs in
            finiteDouble(obs.motorTempC)
        }
        if let motorTempPick {
            owners[.motorTemp] = motorTempPick.origin
        }

        // Tire Pressure
        let tirePressurePick = pickFirstFresh(for: policy.tirePressurePriority, from: fresh) { obs -> TirePressureReading? in
            guard let tp = obs.tirePressure, tp.hasSamples else { return nil }
            return tp
        }
        if let tirePressurePick {
            owners[.tirePressure] = tirePressurePick.origin
        }

        // Power Evidence collection
        let freshEvidences = fresh.compactMap(\.powerEvidence)
        if let primaryEvidence = selectPrimaryPowerEvidence(from: freshEvidences, policy: autoPolicy) {
            owners[.powerEvidence] = primaryEvidence.origin
        }

        // Controller supplemental metadata (from fresh controller observation)
        let latestController = fresh
            .filter { $0.origin.domain == .controller }
            .sorted { $0.observedUptime > $1.observedUptime }
            .first
        let latestVehicleHead = fresh
            .filter { $0.origin.domain == .vehicleHead }
            .sorted { $0.observedUptime > $1.observedUptime }
            .first
        let latestPhone = fresh
            .filter { $0.origin.domain == .phoneSensor }
            .sorted { $0.observedUptime > $1.observedUptime }
            .first
        let latestBMS = fresh
            .filter { $0.origin.domain == .batteryBMS }
            .sorted { $0.observedUptime > $1.observedUptime }
            .first

        let resolvedBusVoltage = finiteDouble(powerPick?.observation.busVoltageVolts)
            ?? finiteDouble(latestController?.busVoltageVolts)
            ?? batteryVoltagePick?.value
        let resolvedLineCurrent = finiteDouble(powerPick?.observation.lineCurrentAmps)
            ?? finiteDouble(latestController?.lineCurrentAmps)
            ?? finiteDouble(latestBMS?.lineCurrentAmps)
        let resolvedPhaseCurrent = finiteDouble(powerPick?.observation.phaseCurrentAmps)
            ?? finiteDouble(latestController?.phaseCurrentAmps)

        let gpsFix = (latestPhone?.hasGPSFix ?? false)
            && finiteDouble(latestPhone?.latitudeWGS84) != nil
            && finiteDouble(latestPhone?.longitudeWGS84) != nil

        return ArbitrationResult(
            ownership: FieldOwnershipMap(owners: owners),
            primaryOrigin: speedPick?.origin ?? powerPick?.origin ?? latestController?.origin ?? latestVehicleHead?.origin,
            batteryOrigin: batteryPercentPick?.origin ?? batteryVoltagePick?.origin,
            speedKmh: speedPick?.value,
            motorRPM: speedPick?.observation.motorRPM ?? latestController?.motorRPM,
            controllerGear: speedPick?.observation.controllerGear ?? latestController?.controllerGear,
            controllerFaultFlags: latestController?.controllerFaultFlags ?? speedPick?.observation.controllerFaultFlags,
            controllerFrameRateHz: finiteDouble(latestController?.frameRateHz) ?? finiteDouble(speedPick?.observation.frameRateHz),
            controllerDeviceName: latestController?.origin.displayLabel,
            powerWatts: powerPick?.value,
            busVoltageVolts: resolvedBusVoltage,
            lineCurrentAmps: resolvedLineCurrent,
            phaseCurrentAmps: resolvedPhaseCurrent,
            batteryPercent: batteryPercentPick?.value,
            batteryVoltageVolts: batteryVoltagePick?.value,
            estimatedRangeKm: rangePick?.value,
            controllerTempC: controllerTempPick?.value,
            motorTempC: motorTempPick?.value,
            tirePressure: tirePressurePick?.value,
            altitudeMeters: finiteDouble(latestPhone?.altitudeMeters),
            headingDegrees: finiteDouble(latestPhone?.headingDegrees),
            gpsAccuracyMeters: finiteDouble(latestPhone?.gpsAccuracyMeters),
            hasGPSFix: gpsFix,
            latitudeWGS84: finiteDouble(latestPhone?.latitudeWGS84),
            longitudeWGS84: finiteDouble(latestPhone?.longitudeWGS84),
            leanAngleDeg: finiteDouble(latestPhone?.leanAngleDeg),
            longitudinalG: finiteDouble(latestPhone?.longitudinalG),
            lateralG: finiteDouble(latestPhone?.lateralG),
            vehicleMainPowerOn: latestVehicleHead?.vehicleMainPowerOn,
            vehicleStatusRaw: latestVehicleHead?.vehicleStatusRaw,
            vehicleHeadConnected: latestVehicleHead != nil,
            controllerConnected: latestController != nil,
            batteryBMSConnected: latestBMS != nil,
            powerEvidences: freshEvidences
        )
    }

    /// Pure function driving both Builder offline preview and Garage live waterfall card.
    public static func buildWaterfall(
        profile: VehicleProfile?,
        observations: [TelemetryObservation],
        nowUptime: TimeInterval
    ) -> DataSourceWaterfall {
        let policy = profile?.fieldAuthority ?? FieldAuthorityPolicy()
        let packSpec = profile?.batteryPack ?? BatteryPackSpec()
        let rangePolicy = profile?.rangePolicy ?? RangePolicy()
        let fresh = observations.filter { isFresh($0, nowUptime: nowUptime) }

        let arb = arbitrate(
            profile: profile,
            observations: observations,
            allowGPSFallback: true,
            nowUptime: nowUptime
        )

        let canEstimateFromVoltage = validBatteryVoltage(arb.batteryVoltageVolts) != nil
        let resolvedPercentState: (isLive: Bool, owner: TelemetryOrigin?) = {
            switch packSpec.batteryPercentSourcePreference {
            case .voltageEstimatedOnly:
                if canEstimateFromVoltage, let vOwner = arb.ownership[.batteryVoltage] {
                    return (true, vOwner)
                }
                return (false, nil)
            case .automatic, .preferVehicleOrBMS:
                if let pctOwner = arb.ownership[.batteryPercent] {
                    return (true, pctOwner)
                }
                if policy.allowVoltageEstimatedSOCFallback,
                   canEstimateFromVoltage,
                   let vOwner = arb.ownership[.batteryVoltage] {
                    return (true, vOwner)
                }
                return (false, nil)
            }
        }()

        var rows: [FieldWaterfallRow] = []
        for field in TelemetryField.allCases {
            switch field {
            case .speed:
                rows.append(makeRow(
                    field: .speed,
                    winner: arb.ownership[.speed],
                    domains: policy.speedPriority
                ))
            case .power:
                rows.append(makeRow(
                    field: .power,
                    winner: arb.ownership[.power],
                    domains: policy.powerPriority
                ))
            case .batteryPercent:
                var chain = policy.batteryPercentPriority.map(\.displayName)
                if policy.allowVoltageEstimatedSOCFallback || packSpec.batteryPercentSourcePreference == .voltageEstimatedOnly {
                    chain.append("电压压降估算")
                }
                if packSpec.batteryPercentSourcePreference == .voltageEstimatedOnly {
                    if canEstimateFromVoltage, let vOwner = arb.ownership[.batteryVoltage] {
                        rows.append(FieldWaterfallRow(
                            field: .batteryPercent,
                            activeSourceLabel: "电压压降估算 (\(vOwner.displayLabel))",
                            activeDomain: vOwner.domain,
                            activePluginID: vOwner.pluginID,
                            isLive: true,
                            fallbackChain: ["电压压降估算"]
                        ))
                    } else {
                        rows.append(FieldWaterfallRow(
                            field: .batteryPercent,
                            activeSourceLabel: "电压压降估算 (待连接)",
                            activeDomain: policy.batteryVoltagePriority.first,
                            activePluginID: nil,
                            isLive: false,
                            fallbackChain: ["电压压降估算"]
                        ))
                    }
                } else if let winner = arb.ownership[.batteryPercent] {
                    rows.append(FieldWaterfallRow(
                        field: .batteryPercent,
                        activeSourceLabel: winner.displayLabel,
                        activeDomain: winner.domain,
                        activePluginID: winner.pluginID,
                        isLive: true,
                        fallbackChain: chain
                    ))
                } else if policy.allowVoltageEstimatedSOCFallback,
                          canEstimateFromVoltage,
                          let vOwner = arb.ownership[.batteryVoltage] {
                    rows.append(FieldWaterfallRow(
                        field: .batteryPercent,
                        activeSourceLabel: "电压压降估算 (\(vOwner.displayLabel))",
                        activeDomain: vOwner.domain,
                        activePluginID: vOwner.pluginID,
                        isLive: true,
                        fallbackChain: chain
                    ))
                } else {
                    rows.append(makeStandbyRow(field: .batteryPercent, domains: policy.batteryPercentPriority, chain: chain))
                }
            case .batteryVoltage:
                rows.append(makeRow(
                    field: .batteryVoltage,
                    winner: arb.ownership[.batteryVoltage],
                    domains: policy.batteryVoltagePriority
                ))
            case .range:
                var chain = policy.rangePriority.map(\.displayName)
                if rangePolicy.fallbackToCalculatedWhenVehicleUnavailable {
                    chain.append("动态/固定计算")
                }
                switch rangePolicy.mode {
                case .dynamicMeasuredWhPerKm, .fixedWhPerKm:
                    let hasPowerOrSoc = resolvedPercentState.isLive
                    let refOwner = resolvedPercentState.owner
                    rows.append(FieldWaterfallRow(
                        field: .range,
                        activeSourceLabel: hasPowerOrSoc
                            ? "\(rangePolicy.mode.shortName) (实时)"
                            : "\(rangePolicy.mode.shortName) (待连接)",
                        activeDomain: refOwner?.domain,
                        activePluginID: refOwner?.pluginID,
                        isLive: hasPowerOrSoc,
                        fallbackChain: chain
                    ))
                case .vehicleReported:
                    if let winner = arb.ownership[.range] {
                        rows.append(FieldWaterfallRow(
                            field: .range,
                            activeSourceLabel: winner.displayLabel,
                            activeDomain: winner.domain,
                            activePluginID: winner.pluginID,
                            isLive: true,
                            fallbackChain: chain
                        ))
                    } else if rangePolicy.fallbackToCalculatedWhenVehicleUnavailable,
                              resolvedPercentState.isLive {
                        let refOwner = resolvedPercentState.owner
                        rows.append(FieldWaterfallRow(
                            field: .range,
                            activeSourceLabel: "动态/固定计算 (兜底)",
                            activeDomain: refOwner?.domain,
                            activePluginID: refOwner?.pluginID,
                            isLive: true,
                            fallbackChain: chain
                        ))
                    } else {
                        rows.append(makeStandbyRow(field: .range, domains: policy.rangePriority, chain: chain))
                    }
                }
            case .controllerTemp:
                rows.append(makeRow(
                    field: .controllerTemp,
                    winner: arb.ownership[.controllerTemp],
                    domains: policy.tempPriority
                ))
            case .motorTemp:
                rows.append(makeRow(
                    field: .motorTemp,
                    winner: arb.ownership[.motorTemp],
                    domains: policy.tempPriority
                ))
            case .tirePressure:
                rows.append(makeRow(
                    field: .tirePressure,
                    winner: arb.ownership[.tirePressure],
                    domains: policy.tirePressurePriority
                ))
            case .powerEvidence:
                let autoPolicy = profile?.autoRide ?? AutoRidePolicy()
                var chain: [String] = []
                if autoPolicy.enabled {
                    chain.append("受电门控制/就绪信号")
                    if autoPolicy.allowMotionDerivedPowerEvidence {
                        chain.append("常电活跃运动信号")
                    }
                    if autoPolicy.allowDisplayLinkPowerEvidence {
                        chain.append("投屏链路心跳")
                    }
                } else {
                    chain.append("手动控制")
                }
                if let ev = selectPrimaryPowerEvidence(from: fresh.compactMap(\.powerEvidence), policy: autoPolicy) {
                    rows.append(FieldWaterfallRow(
                        field: .powerEvidence,
                        activeSourceLabel: "\(ev.origin.displayLabel) (\(ev.tier.rawValue))",
                        activeDomain: ev.origin.domain,
                        activePluginID: ev.origin.pluginID,
                        isLive: ev.state == .on,
                        fallbackChain: chain
                    ))
                } else {
                    rows.append(FieldWaterfallRow(
                        field: .powerEvidence,
                        activeSourceLabel: autoPolicy.enabled ? "自动触发 (待机)" : "手动控制",
                        activeDomain: nil,
                        activePluginID: nil,
                        isLive: false,
                        fallbackChain: chain
                    ))
                }
            }
        }

        return DataSourceWaterfall(rows: rows, generatedAtUptime: nowUptime)
    }

    private static func makeRow(
        field: TelemetryField,
        winner: TelemetryOrigin?,
        domains: [TelemetryDomain]
    ) -> FieldWaterfallRow {
        let chain = domains.map(\.displayName)
        if let winner {
            return FieldWaterfallRow(
                field: field,
                activeSourceLabel: winner.displayLabel,
                activeDomain: winner.domain,
                activePluginID: winner.pluginID,
                isLive: true,
                fallbackChain: chain
            )
        }
        return makeStandbyRow(field: field, domains: domains, chain: chain)
    }

    private static func makeStandbyRow(
        field: TelemetryField,
        domains: [TelemetryDomain],
        chain: [String]
    ) -> FieldWaterfallRow {
        let label = domains.first.map { "\($0.displayName) (待连接)" } ?? "未配置"
        return FieldWaterfallRow(
            field: field,
            activeSourceLabel: label,
            activeDomain: domains.first,
            activePluginID: nil,
            isLive: false,
            fallbackChain: chain
        )
    }

    private static func isTierAllowed(_ tier: PowerEvidence.EligibilityTier, policy: AutoRidePolicy) -> Bool {
        guard policy.enabled else { return false }
        switch tier {
        case .ignitionSwitched:
            return true
        case .motionDerived:
            return policy.allowMotionDerivedPowerEvidence
        case .displayLink:
            return policy.allowDisplayLinkPowerEvidence
        case .ineligible, .unknown:
            return false
        }
    }

    private static func selectPrimaryPowerEvidence(
        from evidences: [PowerEvidence],
        policy: AutoRidePolicy
    ) -> PowerEvidence? {
        func rank(_ tier: PowerEvidence.EligibilityTier) -> Int {
            switch tier {
            case .ignitionSwitched: return 4
            case .motionDerived: return 3
            case .displayLink: return 2
            case .ineligible: return 1
            case .unknown: return 0
            }
        }
        let allowed = evidences.filter { isTierAllowed($0.tier, policy: policy) }
        let hasIgnitionOn = allowed.contains { $0.tier == .ignitionSwitched && $0.state == .on }
        let hasIgnitionOff = allowed.contains { $0.tier == .ignitionSwitched && $0.state == .off }
        if hasIgnitionOff && !hasIgnitionOn {
            return allowed
                .filter { $0.tier == .ignitionSwitched && $0.state == .off }
                .sorted { $0.observedUptime > $1.observedUptime }
                .first
        }
        let eligibleOn = allowed
            .filter { $0.state == .on }
            .sorted {
                let r0 = rank($0.tier)
                let r1 = rank($1.tier)
                if r0 != r1 { return r0 > r1 }
                return $0.observedUptime > $1.observedUptime
            }
        if let first = eligibleOn.first {
            return first
        }
        return allowed
            .sorted { $0.observedUptime > $1.observedUptime }
            .first
    }
}
