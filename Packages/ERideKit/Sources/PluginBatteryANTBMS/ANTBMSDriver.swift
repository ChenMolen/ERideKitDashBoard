// SPDX-License-Identifier: GPL-3.0-or-later
// Clean-room ANT Smart BMS Slot 4 SmartBMSDriver implementation.

import ERideDomain
import Foundation

/// Slot 4 (`SmartBMSDriver`) implementation for ANT Smart BMS (`FFE0`, `7E A1` & legacy `AA 55 AA FF`).
public final class ANTBMSDriver: SmartBMSDriver, @unchecked Sendable {
    public static let pluginID = "battery.ant_bms"

    public static let settingsDescriptor = PluginSettingsDescriptor(
        pluginID: pluginID,
        slotKind: .batteryAndRange,
        displayName: "ANT / 蚂蚁智能 BMS",
        summary: "FFE0 7E A1 / AA 55 只读电芯与 SOC 遥测（支持特征值预设）",
        supportsBLEScanning: true,
        supportsDedicatedSettingsSheet: false
    )

    public static let excludedNameKeywords: [String] = [
        "JK-", "JIKONG", "JK_",
        "FARD", "FD", "YQ", "YUANQU", "YUNQU", "CONTROLDM",
        "DALY", "DL-", "JBD",
        "LINGBO", "LBMC", "NINEBOT", "SEGWAY", "MISCOOTER", "M365"
    ]

    public static let defaultWhitelistedNameKeywords: [String] = [
        "ANT-BMS", "ANT-BLE", "ANT-", "ANT_", "ANTBMS"
    ]

    public let pluginID: String = ANTBMSDriver.pluginID
    public let displayName: String = "ANT / 蚂蚁智能 BMS"
    public let commandGuard: any CommandGuardPolicy = ANTBMSCommandGuardPolicy()

    private struct SessionState {
        var detectedVariant: ANTBMSProtocolVariant?
        var autoPollLegacyNext: Bool = false
        var latestStatus: ANTBMSStatusReading?
        var latestDeviceInfo: ANTBMSDeviceInfoReading?
        var latestSettings: ANTBMSSettingsReading?

        mutating func reset() {
            self = SessionState()
        }
    }

    private let lock = NSLock()
    private var config: ANTBMSConfig
    private var accumulator = ANTBMSFrameAccumulator()
    private var sessionState = SessionState()

    public init(config: ANTBMSConfig = ANTBMSConfig()) {
        self.config = config
    }

    public var currentConfig: ANTBMSConfig {
        lock.withLock { config }
    }

    public var detectedProtocolVariant: ANTBMSProtocolVariant? {
        lock.withLock { sessionState.detectedVariant }
    }

    public var lastStatus: ANTBMSStatusReading? {
        lock.withLock { sessionState.latestStatus }
    }

    public var lastDeviceInfo: ANTBMSDeviceInfoReading? {
        lock.withLock { sessionState.latestDeviceInfo }
    }

    public var lastSettings: ANTBMSSettingsReading? {
        lock.withLock { sessionState.latestSettings }
    }

    public var frameStats: (validFrames: Int, checksumErrors: Int) {
        lock.withLock { (accumulator.validFrames, accumulator.checksumErrors) }
    }

    public var defaultPollIntervalMs: Int {
        lock.withLock { config.pollIntervalMs }
    }

    public var linkProfile: BLELinkProfile {
        let preset = lock.withLock { config.characteristicPreset }
        return BLELinkProfile(
            slotID: .batteryBMS,
            pluginID: pluginID,
            serviceUUIDs: [ANTBMSProtocol.serviceUUIDString],
            excludedServiceUUIDs: [
                ANTBMSProtocol.excludedNordicNUSServiceUUID,
                ANTBMSProtocol.excludedNinebotNUSServiceUUID
            ],
            excludedNameKeywords: Self.excludedNameKeywords,
            notifyCharacteristicUUIDs: [preset.notifyCharacteristicUUID],
            writeCharacteristicUUIDs: [preset.writeCharacteristicUUID],
            readCharacteristicUUIDs: [],
            preSubscribeAuthWrite: nil,
            isAlwaysPowered: false,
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
            whitelist.contains { !$0.isEmpty && upper.contains($0) }
        }
        guard matchesWhitelist else {
            return 0
        }

        let hasFFE0 = normalizedServices.contains(ANTBMSProtocol.serviceUUIDString)
            || normalizedServices.contains("FFE0")
        return hasFFE0 ? 90 : 80
    }

    public func configure(profile: VehicleProfile) {
        let decoded = ANTBMSConfig.decode(from: profile, pluginID: pluginID)
        lock.withLock {
            self.config = decoded
        }
    }

    public func initialHandshakeCommands() -> [Data] {
        let (variant, detected) = lock.withLock { (config.protocolVariant, sessionState.detectedVariant) }
        switch variant {
        case .new7EA1:
            return [ANTBMSProtocol.query7EA1DeviceInfo, ANTBMSProtocol.query7EA1Status]
        case .legacyAA55:
            return [ANTBMSProtocol.queryLegacyStatus]
        case .auto:
            switch detected {
            case .new7EA1:
                return [ANTBMSProtocol.query7EA1DeviceInfo, ANTBMSProtocol.query7EA1Status]
            case .legacyAA55:
                return [ANTBMSProtocol.queryLegacyStatus]
            case .auto, nil:
                return [
                    ANTBMSProtocol.query7EA1DeviceInfo,
                    ANTBMSProtocol.query7EA1Status,
                    ANTBMSProtocol.queryLegacyStatus
                ]
            }
        }
    }

    public func pollCommand(nowUptime: TimeInterval) -> Data? {
        _ = nowUptime
        return lock.withLock {
            let effective = config.protocolVariant == .auto
                ? sessionState.detectedVariant
                : config.protocolVariant
            switch effective {
            case .new7EA1:
                return ANTBMSProtocol.query7EA1Status
            case .legacyAA55:
                return ANTBMSProtocol.queryLegacyStatus
            case .auto, nil:
                let useLegacy = sessionState.autoPollLegacyNext
                sessionState.autoPollLegacyNext.toggle()
                return useLegacy ? ANTBMSProtocol.queryLegacyStatus : ANTBMSProtocol.query7EA1Status
            }
        }
    }

    public func ingestNotification(
        data: Data,
        characteristicUUID: String,
        timestamp: Date,
        uptime: TimeInterval
    ) -> [TelemetryObservation] {
        let (expectedNotifyUUID, snapshotCfg) = lock.withLock {
            (config.characteristicPreset.notifyCharacteristicUUID, config)
        }
        let normalizedChar = Self.normalizeServiceUUID(characteristicUUID)
        if !normalizedChar.isEmpty,
           normalizedChar != expectedNotifyUUID {
            return []
        }

        let frames = lock.withLock {
            accumulator.feed(data, variant: snapshotCfg.protocolVariant)
        }
        guard !frames.isEmpty else { return [] }

        let origin = TelemetryOrigin(domain: .batteryBMS, pluginID: pluginID, displayLabel: displayName)
        var observations: [TelemetryObservation] = []

        for frameData in frames {
            let observation: TelemetryObservation? = lock.withLock {
                guard let decoded = ANTBMSProtocol.parseFrame(
                    frameData,
                    variant: snapshotCfg.protocolVariant,
                    invertCurrentPolarity: snapshotCfg.invertCurrentPolarity
                ) else {
                    return nil
                }

                switch decoded {
                case .status(let reading):
                    sessionState.latestStatus = reading
                    if snapshotCfg.protocolVariant == .auto {
                        sessionState.detectedVariant = reading.protocolVariant
                    }
                    return makeStatusObservation(
                        reading: reading,
                        deviceInfo: sessionState.latestDeviceInfo,
                        preset: snapshotCfg.characteristicPreset,
                        invertPolarity: snapshotCfg.invertCurrentPolarity,
                        origin: origin,
                        timestamp: timestamp,
                        uptime: uptime
                    )

                case .deviceInfo(let info):
                    sessionState.latestDeviceInfo = info
                    if snapshotCfg.protocolVariant == .auto {
                        sessionState.detectedVariant = .new7EA1
                    }
                    return makeDeviceInfoObservation(
                        info: info,
                        latestStatus: sessionState.latestStatus,
                        preset: snapshotCfg.characteristicPreset,
                        origin: origin,
                        timestamp: timestamp,
                        uptime: uptime
                    )

                case .settings(let settings):
                    sessionState.latestSettings = settings
                    if snapshotCfg.protocolVariant == .auto {
                        sessionState.detectedVariant = .new7EA1
                    }
                    return makeSettingsObservation(
                        settings: settings,
                        latestStatus: sessionState.latestStatus,
                        preset: snapshotCfg.characteristicPreset,
                        origin: origin,
                        timestamp: timestamp,
                        uptime: uptime
                    )

                case .unknown:
                    return nil
                }
            }

            if let observation {
                observations.append(observation)
            }
        }

        return observations
    }

    public func ingestAdvertisement(
        _ peripheral: BLEDiscoveredPeripheral,
        uptime: TimeInterval
    ) -> TelemetryObservation? {
        _ = peripheral
        _ = uptime
        return nil
    }

    public func resetSession() {
        lock.withLock {
            accumulator.reset()
            sessionState.reset()
        }
    }

    private func makeStatusObservation(
        reading: ANTBMSStatusReading,
        deviceInfo: ANTBMSDeviceInfoReading?,
        preset: ANTBMSCharacteristicPreset,
        invertPolarity: Bool,
        origin: TelemetryOrigin,
        timestamp: Date,
        uptime: TimeInterval
    ) -> TelemetryObservation {
        var diag: [String: String] = [
            "ant.protocol": reading.protocolVariant.rawValue,
            "ant.frameType": reading.protocolVariant == .new7EA1 ? "0x11" : "legacy_aa55",
            "ant.activeCells": "\(reading.cellCount)",
            "ant.preset": preset.rawValue,
            "ant.polarityConvention": invertPolarity
                ? "lineCurrentAmps:+charge/-discharge(inverted);ant.rawCurrentAmps:+charge/-discharge"
                : "lineCurrentAmps:+discharge/-charge;ant.rawCurrentAmps:+charge/-discharge"
        ]
        if let rawCurrent = reading.rawCurrentAmps {
            diag["ant.rawCurrentAmps"] = String(format: "%.1f", rawCurrent)
        }
        if let minV = reading.minCellVoltageVolts {
            diag["ant.minCellV"] = String(format: "%.3f", minV)
        }
        if let maxV = reading.maxCellVoltageVolts {
            diag["ant.maxCellV"] = String(format: "%.3f", maxV)
        }
        if let deltaV = reading.deltaCellVoltageVolts {
            diag["ant.deltaCellMv"] = String(format: "%.0f", deltaV * 1000.0)
        }
        if let avgV = reading.averageCellVoltageVolts {
            diag["ant.avgCellV"] = String(format: "%.3f", avgV)
        }
        if let minIdx = reading.minCellIndex {
            diag["ant.minCellIndex"] = "\(minIdx)"
        }
        if let maxIdx = reading.maxCellIndex {
            diag["ant.maxCellIndex"] = "\(maxIdx)"
        }
        if let mos = reading.mosfetTempC {
            diag["ant.mosTempC"] = String(format: "%.0f", mos)
        }
        if let balTemp = reading.balancerTempC {
            diag["ant.balancerTempC"] = String(format: "%.0f", balTemp)
        }
        for (idx, tempOpt) in reading.temperatureSensorsC.enumerated() {
            if let temp = tempOpt {
                diag["ant.temp\(idx + 1)C"] = String(format: "%.0f", temp)
            }
        }
        if let rem = reading.remainingCapacityAh {
            diag["ant.remainingAh"] = String(format: "%.3f", rem)
        }
        if let nom = reading.totalCapacityAh {
            diag["ant.nominalAh"] = String(format: "%.3f", nom)
        }
        if let cyc = reading.cycleCapacityAh {
            diag["ant.cycleAh"] = String(format: "%.3f", cyc)
        }
        if let soh = reading.sohPercent {
            diag["ant.sohPercent"] = String(format: "%.0f", soh)
        }
        if let chg = reading.chargeMOSFETStatus {
            diag["ant.chargingMOSFET"] = "\(chg)"
        }
        if let dsg = reading.dischargeMOSFETStatus {
            diag["ant.dischargingMOSFET"] = "\(dsg)"
        }
        if let bal = reading.balanceStatus {
            diag["ant.balanceStatus"] = "\(bal)"
        }
        if let info = deviceInfo {
            if !info.deviceModel.isEmpty { diag["ant.deviceModel"] = info.deviceModel }
            if !info.softwareVersion.isEmpty { diag["ant.swVersion"] = info.softwareVersion }
        }

        return TelemetryObservation(
            origin: origin, observedUptime: uptime, timestamp: timestamp,
            lineCurrentAmps: reading.dischargeCurrentAmps, powerWatts: reading.dischargePowerWatts,
            controllerTempC: reading.mosfetTempC, batteryPercent: reading.socPercent,
            batteryVoltageVolts: reading.packVoltageVolts, powerEvidence: nil, diagnostics: diag
        )
    }

    private func makeDeviceInfoObservation(
        info: ANTBMSDeviceInfoReading, latestStatus: ANTBMSStatusReading?,
        preset: ANTBMSCharacteristicPreset, origin: TelemetryOrigin, timestamp: Date, uptime: TimeInterval
    ) -> TelemetryObservation {
        var diag: [String: String] = [
            "ant.protocol": ANTBMSProtocolVariant.new7EA1.rawValue,
            "ant.frameType": "0x12",
            "ant.address": String(format: "0x%04X", info.address),
            "ant.preset": preset.rawValue
        ]
        if !info.deviceModel.isEmpty { diag["ant.deviceModel"] = info.deviceModel }
        if !info.softwareVersion.isEmpty { diag["ant.swVersion"] = info.softwareVersion }

        return TelemetryObservation(
            origin: origin, observedUptime: uptime, timestamp: timestamp,
            lineCurrentAmps: latestStatus?.dischargeCurrentAmps, powerWatts: latestStatus?.dischargePowerWatts,
            controllerTempC: latestStatus?.mosfetTempC, batteryPercent: latestStatus?.socPercent,
            batteryVoltageVolts: latestStatus?.packVoltageVolts, powerEvidence: nil, diagnostics: diag
        )
    }

    private func makeSettingsObservation(
        settings: ANTBMSSettingsReading, latestStatus: ANTBMSStatusReading?,
        preset: ANTBMSCharacteristicPreset, origin: TelemetryOrigin, timestamp: Date, uptime: TimeInterval
    ) -> TelemetryObservation {
        let diag: [String: String] = [
            "ant.protocol": ANTBMSProtocolVariant.new7EA1.rawValue,
            "ant.frameType": "0x12",
            "ant.address": String(format: "0x%04X", settings.address),
            "ant.payloadBytes": "\(settings.payloadBytes.count)",
            "ant.preset": preset.rawValue
        ]

        return TelemetryObservation(
            origin: origin, observedUptime: uptime, timestamp: timestamp,
            lineCurrentAmps: latestStatus?.dischargeCurrentAmps, powerWatts: latestStatus?.dischargePowerWatts,
            controllerTempC: latestStatus?.mosfetTempC, batteryPercent: latestStatus?.socPercent,
            batteryVoltageVolts: latestStatus?.packVoltageVolts, powerEvidence: nil, diagnostics: diag
        )
    }

    private static func normalizeServiceUUID(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        if trimmed.count == 4 {
            return "0000\(trimmed)-0000-1000-8000-00805F9B34FB"
        }
        return trimmed
    }
}
