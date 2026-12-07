import ERideDomain
import Foundation

/// Per-vehicle configuration persisted under `VehicleProfile.pluginConfigs[LingboControllerDriver.pluginID]`.
public struct LingboVehicleConfig: Codable, Equatable, Sendable {
    public var autoConnect: Bool
    public var adaptivePollingEnabled: Bool
    public var manualPollIntervalMs: Int
    public var isAlwaysPowered: Bool
    public var ffc0Password: String?
    public var boundPeripheralName: String?

    public enum CodingKeys: String, CodingKey {
        case autoConnect
        case adaptivePollingEnabled
        case manualPollIntervalMs
        case isAlwaysPowered
        case ffc0Password
        case boundPeripheralName
    }

    public init(
        autoConnect: Bool = true,
        adaptivePollingEnabled: Bool = true,
        manualPollIntervalMs: Int = 200,
        isAlwaysPowered: Bool = false,
        ffc0Password: String? = nil,
        boundPeripheralName: String? = nil
    ) {
        self.autoConnect = autoConnect
        self.adaptivePollingEnabled = adaptivePollingEnabled
        self.manualPollIntervalMs = Self.clampPollInterval(manualPollIntervalMs)
        self.isAlwaysPowered = isAlwaysPowered
        self.ffc0Password = Self.sanitizePassword(ffc0Password)
        self.boundPeripheralName = boundPeripheralName
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.autoConnect = (try? container.decodeIfPresent(Bool.self, forKey: .autoConnect)) ?? true
        self.adaptivePollingEnabled = (try? container.decodeIfPresent(Bool.self, forKey: .adaptivePollingEnabled)) ?? true
        let rawPoll = (try? container.decodeIfPresent(Int.self, forKey: .manualPollIntervalMs)) ?? 200
        self.manualPollIntervalMs = Self.clampPollInterval(rawPoll)
        self.isAlwaysPowered = (try? container.decodeIfPresent(Bool.self, forKey: .isAlwaysPowered)) ?? false
        let rawPwd = try? container.decodeIfPresent(String.self, forKey: .ffc0Password)
        self.ffc0Password = Self.sanitizePassword(rawPwd)
        self.boundPeripheralName = try? container.decodeIfPresent(String.self, forKey: .boundPeripheralName)
    }

    public static func decode(from profile: VehicleProfile, pluginID: String = LingboControllerDriver.pluginID) -> LingboVehicleConfig {
        guard let data = profile.pluginConfigs[pluginID],
              let decoded = try? JSONDecoder().decode(LingboVehicleConfig.self, from: data) else {
            return LingboVehicleConfig()
        }
        return decoded
    }

    public func encodedData() -> Data? {
        try? JSONEncoder().encode(self)
    }

    private static func clampPollInterval(_ value: Int) -> Int {
        max(100, min(1000, value))
    }

    private static func sanitizePassword(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return nil
        }
        return String(trimmed.prefix(16))
    }
}

/// Slot 3 (`MotorControllerDriver`) implementation for Lingbo FOC controllers (`AA 55` read-only protocol).
public final class LingboControllerDriver: MotorControllerDriver, @unchecked Sendable {
    public static let pluginID = "controller.lingbo"

    public static let settingsDescriptor = PluginSettingsDescriptor(
        pluginID: pluginID,
        slotKind: .motorController,
        displayName: "凌博控制器",
        summary: "AA 55 只读 FOC 实时遥测（支持 FFC0 认证与常电模式）",
        supportsBLEScanning: true,
        supportsDedicatedSettingsSheet: true
    )

    public static let excludedNameKeywords: [String] = [
        "NINEBOT", "SEGWAY", "ANT", "JK-", "JBD", "DALY", "DLBMS", "DL-", "DL_", "FARD",
        "APT", "SUNIU", "SPD", "ZEEHO", "NIU", "YADEA", "XIAOHA", "LANBAO"
    ]

    public static let whitelistedNameKeywords: [String] = [
        "LB", "LINGBO", "LBMC", "X260", "凌博"
    ]

    public let pluginID: String = LingboControllerDriver.pluginID
    public let displayName: String = "凌博控制器"
    public let commandGuard: any CommandGuardPolicy = LingboCommandGuardPolicy()

    private let lock = NSLock()
    private var config: LingboVehicleConfig
    private var circumferenceMeters: Double
    private var accumulator = LingboFrameAccumulator()
    private var motorIBase: Int = LingboProtocol.defaultMotorIBase
    private var cadence = LingboAdaptivePollCadence()
    private var latestBasicInfo: LingboBasicInfo?
    private var latestMotorCoeff: LingboMotorCoeff?
    private var latestTelemetry: LingboTelemetry?

    public init(
        config: LingboVehicleConfig = LingboVehicleConfig(),
        circumferenceMeters: Double = CalibrationSpec.defaultCircumferenceMeters
    ) {
        self.config = config
        self.circumferenceMeters = Self.clampCircumference(circumferenceMeters)
    }

    public var currentConfig: LingboVehicleConfig {
        lock.withLock { config }
    }

    public var lastBasicInfo: LingboBasicInfo? {
        lock.withLock { latestBasicInfo }
    }

    public var lastMotorCoeff: LingboMotorCoeff? {
        lock.withLock { latestMotorCoeff }
    }

    public var lastTelemetry: LingboTelemetry? {
        lock.withLock { latestTelemetry }
    }

    public var frameStats: (validFrames: Int, checksumErrors: Int) {
        lock.withLock { (accumulator.validFrames, accumulator.checksumErrors) }
    }

    public var defaultPollIntervalMs: Int {
        lock.withLock {
            config.adaptivePollingEnabled ? LingboAdaptivePollCadence.activeIntervalMs : config.manualPollIntervalMs
        }
    }

    public var autoConnectEnabled: Bool {
        lock.withLock { config.autoConnect }
    }

    public var linkProfile: BLELinkProfile {
        let cfg = lock.withLock { config }
        let preAuth: BLEPreSubscribeWrite? = cfg.ffc0Password.map { password in
            BLEPreSubscribeWrite(
                serviceUUID: LingboProtocol.serviceUUIDString,
                characteristicUUID: LingboProtocol.authCharacteristicUUIDString,
                payload: Data("AT+BOND=\(password)".utf8),
                writeWithResponse: true
            )
        }
        return BLELinkProfile(
            slotID: .controller,
            pluginID: pluginID,
            serviceUUIDs: [LingboProtocol.serviceUUIDString],
            excludedServiceUUIDs: [
                LingboProtocol.excludedNordicNUSServiceUUID,
                LingboProtocol.excludedNinebotNUSServiceUUID
            ],
            excludedNameKeywords: Self.excludedNameKeywords,
            notifyCharacteristicUUIDs: [LingboProtocol.notifyUUIDString],
            writeCharacteristicUUIDs: [LingboProtocol.writeUUIDString],
            readCharacteristicUUIDs: [],
            preSubscribeAuthWrite: preAuth,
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

        let hasControllerService = normalizedServices.contains(LingboProtocol.serviceUUIDString)
            || normalizedServices.contains(LingboProtocol.ffe0ServiceUUIDString)
            || normalizedServices.contains("FFF0")
            || normalizedServices.contains("FFE0")

        let matchesName = candidateNames.contains { upper in
            Self.whitelistedNameKeywords.contains { upper.contains($0) }
        }

        if matchesName {
            return hasControllerService ? 90 : 80
        }

        // Unbound generic FFF0 / FFE0 peripherals without a Lingbo whitelist name are strictly rejected.
        return 0
    }

    public func configure(profile: VehicleProfile) {
        let decoded = LingboVehicleConfig.decode(from: profile, pluginID: pluginID)
        let clampedCircumference = Self.clampCircumference(profile.calibration.circumferenceMeters)
        lock.withLock {
            self.config = decoded
            self.circumferenceMeters = clampedCircumference
        }
    }

    public func initialHandshakeCommands() -> [Data] {
        [
            LingboProtocol.queryControllerBasic,
            LingboProtocol.queryMotorCoeff
        ]
    }

    public func pollCommand(
        speedKmh: Double?,
        powerWatts: Double?,
        nowUptime: TimeInterval
    ) -> (command: Data, suggestedIntervalMs: Int)? {
        let intervalMs = lock.withLock { () -> Int in
            let result = cadence.update(
                speedKmh: speedKmh ?? 0,
                powerWatts: powerWatts ?? 0,
                nowUptime: nowUptime,
                adaptiveEnabled: config.adaptivePollingEnabled,
                manualIntervalMs: config.manualPollIntervalMs
            )
            return result.intervalMs
        }
        return (LingboProtocol.queryFOCMonitor, intervalMs)
    }

    public func ingestNotification(
        data: Data,
        characteristicUUID: String,
        timestamp: Date,
        uptime: TimeInterval
    ) -> [TelemetryObservation] {
        let normalizedChar = Self.normalizeServiceUUID(characteristicUUID)
        if !normalizedChar.isEmpty,
           normalizedChar != LingboProtocol.notifyUUIDString,
           normalizedChar != "FFF1" {
            return []
        }

        let frames: [Data]
        let snapshotCfg: LingboVehicleConfig
        let snapshotCirc: Double
        var currentIBase: Int

        lock.lock()
        frames = accumulator.feed(data)
        snapshotCfg = config
        snapshotCirc = circumferenceMeters
        currentIBase = motorIBase
        lock.unlock()

        guard !frames.isEmpty else { return [] }

        let origin = TelemetryOrigin(domain: .controller, pluginID: pluginID, displayLabel: displayName)
        var observations: [TelemetryObservation] = []

        for frame in frames {
            if let coeff = LingboProtocol.parseMotorCoeff(frame) {
                currentIBase = coeff.iBase
                lock.withLock {
                    self.motorIBase = coeff.iBase
                    self.latestMotorCoeff = coeff
                }
                var diag: [String: String] = [
                    "lingbo.iBase": "\(coeff.iBase)",
                    "lingbo.coeffHex": coeff.rawHex
                ]
                if let vBase = coeff.vBaseVolts {
                    diag["lingbo.vBaseVolts"] = String(format: "%.2f", vBase)
                }
                observations.append(TelemetryObservation(
                    origin: origin,
                    observedUptime: uptime,
                    timestamp: timestamp,
                    diagnostics: diag
                ))
            } else if let basic = LingboProtocol.parseControllerBasic(frame) {
                lock.withLock {
                    self.latestBasicInfo = basic
                }
                observations.append(TelemetryObservation(
                    origin: origin,
                    observedUptime: uptime,
                    timestamp: timestamp,
                    diagnostics: [
                        "lingbo.controllerBasic": basic.rawText,
                        "lingbo.basicHex": basic.rawHex
                    ]
                ))
            } else if let telemetry = LingboProtocol.parseFOCMonitor(
                frame,
                circumferenceMeters: snapshotCirc,
                motorIBase: currentIBase,
                timestamp: timestamp.timeIntervalSince1970,
                uptime: uptime
            ) {
                lock.withLock {
                    self.latestTelemetry = telemetry
                    _ = self.cadence.update(
                        speedKmh: telemetry.speedKmh ?? 0,
                        powerWatts: telemetry.powerW ?? 0,
                        nowUptime: uptime,
                        adaptiveEnabled: self.config.adaptivePollingEnabled,
                        manualIntervalMs: self.config.manualPollIntervalMs
                    )
                }

                let powerEvidence: PowerEvidence
                if snapshotCfg.isAlwaysPowered {
                    let rpmActive = abs(Int(telemetry.rpm ?? 0)) > 0
                    let powerActive = abs(telemetry.powerW ?? 0) >= 30.0
                    let isMovingOrPowered = rpmActive || powerActive
                    powerEvidence = PowerEvidence(
                        origin: origin,
                        state: isMovingOrPowered ? .on : .off,
                        tier: .motionDerived,
                        observedUptime: uptime,
                        reason: isMovingOrPowered ? "常电凌博控制器检测到转速或功率输出" : "常电凌博控制器静止且无负载"
                    )
                } else {
                    powerEvidence = PowerEvidence(
                        origin: origin,
                        state: .on,
                        tier: .ignitionSwitched,
                        observedUptime: uptime,
                        reason: "凌博控制器 FOC 遥测帧活跃"
                    )
                }

                var diag: [String: String] = [
                    "lingbo.iBase": "\(telemetry.motorIBase)",
                    "lingbo.rawFrameHex": telemetry.rawFrameHex
                ]
                if let b26 = telemetry.rawByte26 {
                    diag["lingbo.rawByte26"] = String(format: "0x%02X", b26)
                }
                if let b27 = telemetry.rawByte27 {
                    diag["lingbo.rawByte27"] = String(format: "0x%02X", b27)
                }

                observations.append(TelemetryObservation(
                    origin: origin,
                    observedUptime: uptime,
                    timestamp: timestamp,
                    speedKmh: telemetry.speedKmh,
                    motorRPM: telemetry.rpm.map { Int($0) },
                    busVoltageVolts: telemetry.vdc,
                    lineCurrentAmps: telemetry.idc,
                    phaseCurrentAmps: telemetry.phaseCurrentA,
                    powerWatts: telemetry.powerW,
                    controllerTempC: telemetry.ecuTemp.map { Double($0) },
                    motorTempC: telemetry.motorTemp.map { Double($0) },
                    controllerFaultFlags: telemetry.faultFlags,
                    controllerGear: telemetry.gear,
                    batteryVoltageVolts: telemetry.vdc,
                    powerEvidence: powerEvidence,
                    diagnostics: diag
                ))
            }
        }

        return observations
    }

    public func resetSession() {
        lock.withLock {
            accumulator.reset()
            motorIBase = LingboProtocol.defaultMotorIBase
            cadence.reset()
            latestBasicInfo = nil
            latestMotorCoeff = nil
            latestTelemetry = nil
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
