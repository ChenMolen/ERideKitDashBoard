// SPDX-License-Identifier: GPL-3.0-or-later
// Clean-room FarDriver Slot 3 MotorControllerDriver + AutoParamSyncCapability implementation.

import ERideDomain
import Foundation

/// Slot 3 (`MotorControllerDriver` + `AutoParamSyncCapability`) implementation for FarDriver controllers (`0xAA` + CRC16).
public final class FarDriverControllerDriver: MotorControllerDriver, AutoParamSyncCapability, @unchecked Sendable {
    public static let pluginID = "controller.fardriver"

    public static let settingsDescriptor = PluginSettingsDescriptor(
        pluginID: pluginID,
        slotKind: .motorController,
        displayName: "FarDriver / 远驱控制器",
        summary: "FFE0/FFE1 0xAA + CRC16 只读遥测与参数自动同步",
        supportsBLEScanning: true,
        supportsDedicatedSettingsSheet: false
    )

    public static let excludedNameKeywords: [String] = [
        "JK-", "JIKONG", "ANT-", "ANT", "DALY", "DL-", "JBD",
        "NINEBOT", "SEGWAY", "LINGBO", "LBMC"
    ]

    public static let defaultWhitelistedNameKeywords: [String] = [
        "FARD", "FD", "YQ", "YUANQU", "YUNQU", "CONTROLDM"
    ]

    public let pluginID: String = FarDriverControllerDriver.pluginID
    public let displayName: String = "FarDriver / 远驱控制器"

    private struct SessionState {
        var hasLiveTelemetry: Bool = false
        var rawMeasureSpeed: Int?
        var motorRPM: Int?
        var speedKmh: Double?
        var busVoltageVolts: Double?
        var lineCurrentAmps: Double?
        var phaseCurrentAmps: Double?
        var powerWatts: Double?
        var controllerTempC: Double?
        var motorTempC: Double?
        var batteryPercent: Double?
        var controllerFaultFlags: UInt32?
        var controllerGear: Int?
        var brake: Bool?
        var forward: Bool?
        var reverse: Bool?
        var motion: Bool?
        var throttleDepthRaw: Int?

        var discoveredPolePairs: Int?
        var modelPrefix: String?
        var modelPrefixHasNul: Bool = false
        var modelSuffix: String?
        var discoveredGeometry: FarDriverD0Geometry?
        var lastEmittedAutoParams: AutoSyncedVehicleParams?

        mutating func reset() {
            self = SessionState()
        }

        var resolvedModelName: String? {
            if let prefix = modelPrefix, !prefix.isEmpty {
                if !modelPrefixHasNul, let suffix = modelSuffix, !suffix.isEmpty {
                    return prefix + suffix
                }
                return prefix
            }
            if let suffix = modelSuffix, !suffix.isEmpty {
                return suffix
            }
            return nil
        }

        func effectivePolePairs(config: FarDriverVehicleConfig) -> Int {
            config.polePairsOverride ?? discoveredPolePairs ?? FarDriverProtocol.defaultPolePairs
        }

        func effectiveGearRatio(config: FarDriverVehicleConfig) -> Double {
            if let override = config.gearRatioOverride {
                return override
            }
            let polePairs = effectivePolePairs(config: config)
            if let geom = discoveredGeometry, let computed = geom.gearRatio(polePairs: polePairs) {
                return computed
            }
            return FarDriverProtocol.defaultGearRatio
        }

        func effectiveCircumferenceMeters(config: FarDriverVehicleConfig, baseCircumferenceMeters: Double) -> Double {
            if let inches = config.wheelDiameterInchesOverride {
                let meters = inches * 0.0254 * Double.pi
                if meters.isFinite, meters >= 0.20, meters <= 3.50 {
                    return meters
                }
            }
            return baseCircumferenceMeters
        }

        mutating func recomputeSpeedAndRPM(config: FarDriverVehicleConfig, baseCircumferenceMeters: Double) {
            guard let rawSpeed = rawMeasureSpeed else {
                motorRPM = nil
                speedKmh = nil
                return
            }
            let polePairs = effectivePolePairs(config: config)
            let gearRatio = effectiveGearRatio(config: config)
            let circ = effectiveCircumferenceMeters(config: config, baseCircumferenceMeters: baseCircumferenceMeters)
            motorRPM = FarDriverProtocol.computeMotorRPM(measureSpeedRaw: rawSpeed, polePairs: polePairs)
            speedKmh = FarDriverProtocol.computeSpeedKmh(
                measureSpeedRaw: rawSpeed,
                polePairs: polePairs,
                gearRatio: gearRatio,
                circumferenceMeters: circ
            )
        }

        mutating func nextAutoParamsIfChanged(pluginID: String, config: FarDriverVehicleConfig) -> AutoSyncedVehicleParams? {
            let polePairsForGear = config.polePairsOverride ?? discoveredPolePairs ?? FarDriverProtocol.defaultPolePairs
            let computedGearRatio = discoveredGeometry?.gearRatio(polePairs: polePairsForGear)
            let candidate = AutoSyncedVehicleParams(
                pluginID: pluginID,
                polePairs: discoveredPolePairs,
                wheelDiameterInches: discoveredGeometry?.wheelDiameterInches,
                gearRatio: computedGearRatio,
                suggestedCircumferenceMeters: discoveredGeometry?.suggestedCircumferenceMeters,
                controllerModelName: resolvedModelName
            )
            let hasAnyField = candidate.polePairs != nil
                || candidate.wheelDiameterInches != nil
                || candidate.gearRatio != nil
                || candidate.suggestedCircumferenceMeters != nil
                || candidate.controllerModelName != nil
            guard hasAnyField, candidate != lastEmittedAutoParams else {
                return nil
            }
            lastEmittedAutoParams = candidate
            return candidate
        }
    }

    private let lock = NSLock()
    private var config: FarDriverVehicleConfig
    private var circumferenceMeters: Double
    private var accumulator = FarDriverFrameAccumulator()
    private var sessionState = SessionState()
    private var _onAutoParamsDiscovered: (@Sendable (AutoSyncedVehicleParams) -> Void)?

    public init(
        config: FarDriverVehicleConfig = FarDriverVehicleConfig(),
        circumferenceMeters: Double = CalibrationSpec.defaultCircumferenceMeters
    ) {
        self.config = config
        self.circumferenceMeters = Self.clampCircumference(circumferenceMeters)
    }

    public var onAutoParamsDiscovered: (@Sendable (AutoSyncedVehicleParams) -> Void)? {
        get { lock.withLock { _onAutoParamsDiscovered } }
        set { lock.withLock { _onAutoParamsDiscovered = newValue } }
    }

    public var currentConfig: FarDriverVehicleConfig {
        lock.withLock { config }
    }

    public var frameStats: (validFrames: Int, checksumErrors: Int) {
        lock.withLock { (accumulator.validFrames, accumulator.checksumErrors) }
    }

    public var commandGuard: any CommandGuardPolicy {
        let allowKeepalive = lock.withLock { config.sendStatusKeepalive }
        return FarDriverCommandGuardPolicy(allowKeepalive: allowKeepalive)
    }

    public var defaultPollIntervalMs: Int {
        lock.withLock { config.pollIntervalMs }
    }

    public var autoConnectEnabled: Bool {
        lock.withLock { config.autoConnect }
    }

    public var linkProfile: BLELinkProfile {
        let cfg = lock.withLock { config }
        return BLELinkProfile(
            slotID: .controller,
            pluginID: pluginID,
            serviceUUIDs: [FarDriverProtocol.serviceUUIDString],
            excludedServiceUUIDs: [
                FarDriverProtocol.excludedNordicNUSServiceUUID,
                FarDriverProtocol.excludedNinebotNUSServiceUUID
            ],
            excludedNameKeywords: Self.excludedNameKeywords,
            notifyCharacteristicUUIDs: [
                FarDriverProtocol.notifyCharacteristicUUIDString,
                FarDriverProtocol.ffecCharacteristicUUIDString
            ],
            writeCharacteristicUUIDs: cfg.sendStatusKeepalive ? [FarDriverProtocol.writeCharacteristicUUIDString] : [],
            readCharacteristicUUIDs: [],
            preSubscribeAuthWrite: nil,
            isAlwaysPowered: cfg.isAlwaysPowered,
            gattSettleDelaySeconds: 0.1,
            requiresUnfilteredForegroundScan: false,
            silentWriteFlipTimeoutSeconds: 2.5
        )
    }

    public func matchConfidence(for peripheral: BLEDiscoveredPeripheral, boundPeripheralID: UUID?) -> Int {
        let normalizedServices = Set(peripheral.advertisedServiceUUIDs.map(Self.normalizeServiceUUID))
        if normalizedServices.contains(where: { $0.uppercased().hasPrefix("6E400001") }) {
            return 0
        }

        let candidateNames = [peripheral.name, peripheral.localName ?? ""]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() }
            .filter { !$0.isEmpty }

        for upper in candidateNames {
            if Self.excludedNameKeywords.contains(where: { upper.contains($0) }) {
                return 0
            }
        }

        if let boundPeripheralID, boundPeripheralID == peripheral.id {
            return 100
        }

        let customKeywords = lock.withLock { config.whitelistedNameKeywords }
        let whitelist = Self.defaultWhitelistedNameKeywords + customKeywords
        let matchesWhitelist = candidateNames.contains { upper in
            whitelist.contains { !($0.isEmpty) && upper.contains($0) }
        }
        guard matchesWhitelist else {
            return 0
        }

        let hasFFE0 = normalizedServices.contains(FarDriverProtocol.serviceUUIDString)
            || normalizedServices.contains("FFE0")
        return hasFFE0 ? 90 : 80
    }

    public func configure(profile: VehicleProfile) {
        let decoded = FarDriverVehicleConfig.decode(from: profile, pluginID: pluginID)
        let clampedCirc = Self.clampCircumference(profile.calibration.circumferenceMeters)
        lock.withLock {
            self.config = decoded
            self.circumferenceMeters = clampedCirc
            self.sessionState.recomputeSpeedAndRPM(config: decoded, baseCircumferenceMeters: clampedCirc)
        }
    }

    public func initialHandshakeCommands() -> [Data] {
        let sendKeepalive = lock.withLock { config.sendStatusKeepalive }
        return sendKeepalive ? [FarDriverProtocol.statusKeepaliveFrame] : []
    }

    public func pollCommand(
        speedKmh: Double?,
        powerWatts: Double?,
        nowUptime: TimeInterval
    ) -> (command: Data, suggestedIntervalMs: Int)? {
        let (sendKeepalive, intervalMs) = lock.withLock { (config.sendStatusKeepalive, config.pollIntervalMs) }
        guard sendKeepalive else { return nil }
        return (FarDriverProtocol.statusKeepaliveFrame, intervalMs)
    }

    public func ingestNotification(
        data: Data,
        characteristicUUID: String,
        timestamp: Date,
        uptime: TimeInterval
    ) -> [TelemetryObservation] {
        let normalizedChar = Self.normalizeServiceUUID(characteristicUUID)
        if !normalizedChar.isEmpty,
           normalizedChar != FarDriverProtocol.notifyCharacteristicUUIDString,
           normalizedChar != FarDriverProtocol.ffecCharacteristicUUIDString {
            return []
        }

        let frames: [Data]
        let snapshotCfg: FarDriverVehicleConfig
        let snapshotCirc: Double
        let autoParamCallback: (@Sendable (AutoSyncedVehicleParams) -> Void)?

        lock.lock()
        frames = accumulator.feed(data)
        snapshotCfg = config
        snapshotCirc = circumferenceMeters
        autoParamCallback = _onAutoParamsDiscovered
        lock.unlock()

        guard !frames.isEmpty else { return [] }

        let origin = TelemetryOrigin(domain: .controller, pluginID: pluginID, displayLabel: displayName)
        var observations: [TelemetryObservation] = []
        var pendingAutoParams: [AutoSyncedVehicleParams] = []

        for frameData in frames {
            guard let parsed = FarDriverProtocol.parseFrame(frameData) else { continue }
            let address = parsed.frame.address

            let observationOrNil: TelemetryObservation? = lock.withLock {
                var emittedTelemetryBucket = false

                switch parsed.packet {
                case .e2(let reading):
                    sessionState.hasLiveTelemetry = true
                    sessionState.rawMeasureSpeed = reading.measureSpeedRaw
                    sessionState.recomputeSpeedAndRPM(config: snapshotCfg, baseCircumferenceMeters: snapshotCirc)
                    sessionState.controllerGear = reading.gear
                    sessionState.controllerFaultFlags = reading.faultFlags
                    sessionState.brake = reading.brake
                    sessionState.forward = reading.forward
                    sessionState.reverse = reading.reverse
                    sessionState.motion = reading.motion
                    emittedTelemetryBucket = true

                case .e8(let reading):
                    sessionState.hasLiveTelemetry = true
                    sessionState.busVoltageVolts = reading.busVoltageVolts
                    sessionState.lineCurrentAmps = reading.lineCurrentAmps
                    sessionState.throttleDepthRaw = reading.throttleDepthRaw
                    if let v = sessionState.busVoltageVolts, let i = sessionState.lineCurrentAmps {
                        let p = v * i
                        sessionState.powerWatts = p.isFinite ? p : nil
                    } else {
                        sessionState.powerWatts = nil
                    }
                    emittedTelemetryBucket = true

                case .ee(let reading):
                    sessionState.hasLiveTelemetry = true
                    sessionState.phaseCurrentAmps = reading.peakPhaseCurrentAmps
                    emittedTelemetryBucket = true

                case .d6(let reading):
                    sessionState.hasLiveTelemetry = true
                    sessionState.controllerTempC = reading.controllerTempC
                    emittedTelemetryBucket = true

                case .f4(let reading):
                    sessionState.hasLiveTelemetry = true
                    sessionState.motorTempC = reading.motorTempC
                    sessionState.batteryPercent = reading.batteryPercent
                    emittedTelemetryBucket = true

                case .polePairs(let polePairs):
                    sessionState.discoveredPolePairs = polePairs
                    sessionState.recomputeSpeedAndRPM(config: snapshotCfg, baseCircumferenceMeters: snapshotCirc)
                    if let autoParams = sessionState.nextAutoParamsIfChanged(pluginID: pluginID, config: snapshotCfg) {
                        pendingAutoParams.append(autoParams)
                    }

                case .modelPrefix(let text, let hasNul):
                    sessionState.modelPrefix = text.isEmpty ? nil : text
                    sessionState.modelPrefixHasNul = hasNul
                    if hasNul {
                        sessionState.modelSuffix = nil
                    }
                    if let autoParams = sessionState.nextAutoParamsIfChanged(pluginID: pluginID, config: snapshotCfg) {
                        pendingAutoParams.append(autoParams)
                    }

                case .modelSuffix(let text):
                    sessionState.modelSuffix = text.isEmpty ? nil : text
                    if let autoParams = sessionState.nextAutoParamsIfChanged(pluginID: pluginID, config: snapshotCfg) {
                        pendingAutoParams.append(autoParams)
                    }

                case .wheelGeometry(let geometry):
                    sessionState.discoveredGeometry = geometry
                    sessionState.recomputeSpeedAndRPM(config: snapshotCfg, baseCircumferenceMeters: snapshotCirc)
                    if let autoParams = sessionState.nextAutoParamsIfChanged(pluginID: pluginID, config: snapshotCfg) {
                        pendingAutoParams.append(autoParams)
                    }

                case .other:
                    break
                }

                guard emittedTelemetryBucket, sessionState.hasLiveTelemetry else {
                    return nil
                }

                let powerEvidence: PowerEvidence
                if snapshotCfg.isAlwaysPowered {
                    let rpmActive = (sessionState.motorRPM ?? 0) != 0
                    let powerActive = sessionState.powerWatts.map { $0.isFinite && abs($0) >= 30.0 } ?? false
                    let speedActive = sessionState.speedKmh.map { $0.isFinite && $0 >= 2.0 } ?? false
                    let isActive = rpmActive || powerActive || speedActive
                    powerEvidence = PowerEvidence(
                        origin: origin,
                        state: isActive ? .on : .off,
                        tier: .motionDerived,
                        observedUptime: uptime,
                        reason: isActive ? "always_powered_motion" : "always_powered_idle"
                    )
                } else {
                    powerEvidence = PowerEvidence(
                        origin: origin,
                        state: .on,
                        tier: .ignitionSwitched,
                        observedUptime: uptime,
                        reason: "fardriver_telemetry_frame"
                    )
                }

                var diag: [String: String] = [
                    "fardriver.bucket": String(format: "0x%02X", address),
                    "fardriver.rawHex": parsed.frame.rawHex
                ]
                if let brake = sessionState.brake {
                    diag["fardriver.brake"] = brake ? "1" : "0"
                }
                if let throttle = sessionState.throttleDepthRaw {
                    diag["fardriver.throttleDepth"] = "\(throttle)"
                }
                if let modelName = sessionState.resolvedModelName {
                    diag["fardriver.modelName"] = modelName
                }

                return TelemetryObservation(
                    origin: origin,
                    observedUptime: uptime,
                    timestamp: timestamp,
                    speedKmh: sessionState.speedKmh,
                    motorRPM: sessionState.motorRPM,
                    busVoltageVolts: sessionState.busVoltageVolts,
                    lineCurrentAmps: sessionState.lineCurrentAmps,
                    phaseCurrentAmps: sessionState.phaseCurrentAmps,
                    powerWatts: sessionState.powerWatts,
                    controllerTempC: sessionState.controllerTempC,
                    motorTempC: sessionState.motorTempC,
                    controllerFaultFlags: sessionState.controllerFaultFlags,
                    controllerGear: sessionState.controllerGear,
                    batteryPercent: sessionState.batteryPercent,
                    batteryVoltageVolts: sessionState.busVoltageVolts,
                    powerEvidence: powerEvidence,
                    diagnostics: diag
                )
            }

            if let obs = observationOrNil {
                observations.append(obs)
            }
        }

        if let autoParamCallback, !pendingAutoParams.isEmpty {
            for params in pendingAutoParams {
                autoParamCallback(params)
            }
        }

        return observations
    }

    public func resetSession() {
        lock.withLock {
            accumulator.reset()
            sessionState.reset()
        }
    }

    private static func clampCircumference(_ value: Double) -> Double {
        guard value.isFinite, value >= 0.20, value <= 3.50 else {
            return CalibrationSpec.defaultCircumferenceMeters
        }
        return value
    }

    private static func normalizeServiceUUID(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        if trimmed.count == 4 {
            return "0000\(trimmed)-0000-1000-8000-00805F9B34FB"
        }
        return trimmed
    }
}
