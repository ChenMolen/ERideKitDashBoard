// SPDX-License-Identifier: GPL-3.0-or-later
// Clean-room JK / Jikong Smart BMS Slot 4 SmartBMSDriver implementation.

import ERideDomain
import Foundation

/// Slot 4 (`SmartBMSDriver`) implementation for JK / Jikong Smart BMS (`FFE0`/`FFE1`, `55 AA EB 90`).
public final class JKBMSDriver: SmartBMSDriver, @unchecked Sendable {
    public static let pluginID = "battery.jk_bms"

    public static let settingsDescriptor = PluginSettingsDescriptor(
        pluginID: pluginID,
        slotKind: .batteryAndRange,
        displayName: "JK / 极空智能 BMS",
        summary: "FFE0/FFE1 55 AA EB 90 只读电芯与 SOC 遥测",
        supportsBLEScanning: true,
        supportsDedicatedSettingsSheet: false
    )

    public static let excludedNameKeywords: [String] = [
        "FARD", "FD", "YQ", "YUANQU", "YUNQU", "CONTROLDM",
        "ANT-", "ANT", "DALY", "DL-", "JBD",
        "LINGBO", "LBMC", "NINEBOT", "SEGWAY", "MISCOOTER", "M365"
    ]

    public static let defaultWhitelistedNameKeywords: [String] = [
        "JK-", "JIKONG", "JK_"
    ]

    public let pluginID: String = JKBMSDriver.pluginID
    public let displayName: String = "JK / 极空智能 BMS"
    public let commandGuard: any CommandGuardPolicy = JKBMSCommandGuardPolicy()

    private struct SessionState {
        var hintedVariant: JKBMSProtocolVariant?
        var latestCellInfo: JKBMSCellInfoReading?
        var latestSettings: JKBMSSettingsReading?
        var latestDeviceInfo: JKBMSDeviceInfoReading?

        mutating func reset() {
            self = SessionState()
        }
    }

    private let lock = NSLock()
    private var config: JKBMSConfig
    private var accumulator = JKBMSFrameAccumulator()
    private var sessionState = SessionState()

    public init(config: JKBMSConfig = JKBMSConfig()) {
        self.config = config
    }

    public var currentConfig: JKBMSConfig {
        lock.withLock { config }
    }

    public var lastCellInfo: JKBMSCellInfoReading? {
        lock.withLock { sessionState.latestCellInfo }
    }

    public var lastSettings: JKBMSSettingsReading? {
        lock.withLock { sessionState.latestSettings }
    }

    public var lastDeviceInfo: JKBMSDeviceInfoReading? {
        lock.withLock { sessionState.latestDeviceInfo }
    }

    public var frameStats: (validFrames: Int, checksumErrors: Int) {
        lock.withLock { (accumulator.validFrames, accumulator.checksumErrors) }
    }

    public var defaultPollIntervalMs: Int {
        lock.withLock { config.pollIntervalMs }
    }

    public var linkProfile: BLELinkProfile {
        BLELinkProfile(
            slotID: .batteryBMS,
            pluginID: pluginID,
            serviceUUIDs: [JKBMSProtocol.serviceUUIDString],
            excludedServiceUUIDs: [
                JKBMSProtocol.excludedNordicNUSServiceUUID,
                JKBMSProtocol.excludedNinebotNUSServiceUUID
            ],
            excludedNameKeywords: Self.excludedNameKeywords,
            notifyCharacteristicUUIDs: [JKBMSProtocol.notifyCharacteristicUUIDString],
            writeCharacteristicUUIDs: [JKBMSProtocol.writeCharacteristicUUIDString],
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

        let hasFFE0 = normalizedServices.contains(JKBMSProtocol.serviceUUIDString)
            || normalizedServices.contains("FFE0")
        return hasFFE0 ? 90 : 80
    }

    public func configure(profile: VehicleProfile) {
        let decoded = JKBMSConfig.decode(from: profile, pluginID: pluginID)
        lock.withLock {
            self.config = decoded
        }
    }

    public func initialHandshakeCommands() -> [Data] {
        [
            JKBMSProtocol.queryDeviceInfo,
            JKBMSProtocol.queryCellInfo
        ]
    }

    public func pollCommand(nowUptime: TimeInterval) -> Data? {
        _ = nowUptime
        let shouldPoll = lock.withLock { config.pollCellInfoOnTimer }
        return shouldPoll ? JKBMSProtocol.queryCellInfo : nil
    }

    public func ingestNotification(
        data: Data,
        characteristicUUID: String,
        timestamp: Date,
        uptime: TimeInterval
    ) -> [TelemetryObservation] {
        let normalizedChar = Self.normalizeServiceUUID(characteristicUUID)
        if !normalizedChar.isEmpty,
           normalizedChar != JKBMSProtocol.notifyCharacteristicUUIDString {
            return []
        }

        let frames: [Data]
        let snapshotCfg: JKBMSConfig

        lock.lock()
        frames = accumulator.feed(data)
        snapshotCfg = config
        lock.unlock()

        guard !frames.isEmpty else { return [] }

        let origin = TelemetryOrigin(domain: .batteryBMS, pluginID: pluginID, displayLabel: displayName)
        var observations: [TelemetryObservation] = []

        for frameData in frames {
            let observation: TelemetryObservation? = lock.withLock {
                guard let decoded = JKBMSProtocol.parseFrame(
                    frameData,
                    variant: snapshotCfg.protocolVariant,
                    hintedVariant: sessionState.hintedVariant
                ) else {
                    return nil
                }

                switch decoded {
                case .cellInfo(let reading):
                    sessionState.latestCellInfo = reading
                    if snapshotCfg.protocolVariant == .auto {
                        sessionState.hintedVariant = reading.variant
                    }
                    return makeCellInfoObservation(
                        reading: reading,
                        origin: origin,
                        timestamp: timestamp,
                        uptime: uptime
                    )

                case .settings(let settings):
                    sessionState.latestSettings = settings
                    if let count = settings.cellCount, count > 24, snapshotCfg.protocolVariant == .auto {
                        sessionState.hintedVariant = .jk02_32s
                    }
                    return makeSettingsObservation(
                        settings: settings,
                        latestCellInfo: sessionState.latestCellInfo,
                        origin: origin,
                        timestamp: timestamp,
                        uptime: uptime
                    )

                case .deviceInfo(let info):
                    sessionState.latestDeviceInfo = info
                    if let inferred = info.inferredVariant, snapshotCfg.protocolVariant == .auto {
                        sessionState.hintedVariant = inferred
                    }
                    return makeDeviceInfoObservation(
                        info: info,
                        latestCellInfo: sessionState.latestCellInfo,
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

    private func makeCellInfoObservation(
        reading: JKBMSCellInfoReading,
        origin: TelemetryOrigin,
        timestamp: Date,
        uptime: TimeInterval
    ) -> TelemetryObservation {
        var diag: [String: String] = [
            "jk.frameType": "0x02",
            "jk.variant": reading.variant.rawValue,
            "jk.activeCells": "\(reading.activeCellCount)",
            "jk.errors": String(format: "0x%08X", reading.errorsBitmask),
            "jk.polarityConvention": "lineCurrentAmps:+discharge/-charge;jk.rawCurrentAmps:+charge/-discharge"
        ]
        if let rawCurrent = reading.rawCurrentAmps {
            diag["jk.rawCurrentAmps"] = String(format: "%.3f", rawCurrent)
        }
        if let minV = reading.minCellVoltageVolts {
            diag["jk.minCellV"] = String(format: "%.3f", minV)
        }
        if let maxV = reading.maxCellVoltageVolts {
            diag["jk.maxCellV"] = String(format: "%.3f", maxV)
        }
        if let deltaV = reading.deltaCellVoltageVolts {
            diag["jk.deltaCellMv"] = String(format: "%.0f", deltaV * 1000.0)
        }
        if let minIdx = reading.minCellIndex {
            diag["jk.minCellIndex"] = "\(minIdx)"
        }
        if let maxIdx = reading.maxCellIndex {
            diag["jk.maxCellIndex"] = "\(maxIdx)"
        }
        if let t1 = reading.temp1C {
            diag["jk.temp1C"] = String(format: "%.1f", t1)
        }
        if let t2 = reading.temp2C {
            diag["jk.temp2C"] = String(format: "%.1f", t2)
        }
        if let mos = reading.mosTempC {
            diag["jk.mosTempC"] = String(format: "%.1f", mos)
        }
        if let rem = reading.remainingCapacityAh {
            diag["jk.remainingAh"] = String(format: "%.3f", rem)
        }
        if let nom = reading.nominalCapacityAh {
            diag["jk.nominalAh"] = String(format: "%.3f", nom)
        }
        if let cycles = reading.cycleCount {
            diag["jk.cycles"] = "\(cycles)"
        }
        if let soh = reading.sohPercent {
            diag["jk.sohPercent"] = String(format: "%.0f", soh)
        }
        if let action = reading.balancingAction {
            diag["jk.balancingAction"] = action.label
        }
        if let balCurrent = reading.balancingCurrentAmps {
            diag["jk.balancingCurrentAmps"] = String(format: "%.3f", balCurrent)
        }
        if let chg = reading.chargingMOSFETEnabled {
            diag["jk.chargingMOSFET"] = chg ? "1" : "0"
        }
        if let dsg = reading.dischargingMOSFETEnabled {
            diag["jk.dischargingMOSFET"] = dsg ? "1" : "0"
        }
        if !reading.activeErrors.isEmpty {
            diag["jk.errorSummary"] = reading.activeErrors.joined(separator: ", ")
        }

        return TelemetryObservation(
            origin: origin,
            observedUptime: uptime,
            timestamp: timestamp,
            lineCurrentAmps: reading.dischargeCurrentAmps,
            powerWatts: reading.dischargePowerWatts,
            controllerTempC: reading.mosTempC,
            batteryPercent: reading.socPercent,
            batteryVoltageVolts: reading.packVoltageVolts,
            powerEvidence: nil,
            diagnostics: diag
        )
    }

    private func makeSettingsObservation(
        settings: JKBMSSettingsReading,
        latestCellInfo: JKBMSCellInfoReading?,
        origin: TelemetryOrigin,
        timestamp: Date,
        uptime: TimeInterval
    ) -> TelemetryObservation {
        var diag: [String: String] = [
            "jk.frameType": "0x01"
        ]
        if let count = settings.cellCount {
            diag["jk.cellCount"] = "\(count)"
        }
        if let chg = settings.chargeSwitchEnabled {
            diag["jk.chargeSwitch"] = chg ? "1" : "0"
        }
        if let dsg = settings.dischargeSwitchEnabled {
            diag["jk.dischargeSwitch"] = dsg ? "1" : "0"
        }
        if let bal = settings.balancerSwitchEnabled {
            diag["jk.balancerSwitch"] = bal ? "1" : "0"
        }

        return TelemetryObservation(
            origin: origin,
            observedUptime: uptime,
            timestamp: timestamp,
            lineCurrentAmps: latestCellInfo?.dischargeCurrentAmps,
            powerWatts: latestCellInfo?.dischargePowerWatts,
            controllerTempC: latestCellInfo?.mosTempC,
            batteryPercent: latestCellInfo?.socPercent,
            batteryVoltageVolts: latestCellInfo?.packVoltageVolts,
            powerEvidence: nil,
            diagnostics: diag
        )
    }

    private func makeDeviceInfoObservation(
        info: JKBMSDeviceInfoReading,
        latestCellInfo: JKBMSCellInfoReading?,
        origin: TelemetryOrigin,
        timestamp: Date,
        uptime: TimeInterval
    ) -> TelemetryObservation {
        var diag: [String: String] = [
            "jk.frameType": "0x03",
            "jk.uptimeSeconds": "\(info.uptimeSeconds)",
            "jk.powerOnCount": "\(info.powerOnCount)"
        ]
        if !info.vendorID.isEmpty { diag["jk.vendorID"] = info.vendorID }
        if !info.hardwareVersion.isEmpty { diag["jk.hwVersion"] = info.hardwareVersion }
        if !info.softwareVersion.isEmpty { diag["jk.swVersion"] = info.softwareVersion }
        if !info.deviceName.isEmpty { diag["jk.deviceName"] = info.deviceName }
        if !info.manufacturingDate.isEmpty { diag["jk.mfgDate"] = info.manufacturingDate }
        if !info.serialNumber.isEmpty { diag["jk.serialNumber"] = info.serialNumber }

        return TelemetryObservation(
            origin: origin,
            observedUptime: uptime,
            timestamp: timestamp,
            lineCurrentAmps: latestCellInfo?.dischargeCurrentAmps,
            powerWatts: latestCellInfo?.dischargePowerWatts,
            controllerTempC: latestCellInfo?.mosTempC,
            batteryPercent: latestCellInfo?.socPercent,
            batteryVoltageVolts: latestCellInfo?.packVoltageVolts,
            powerEvidence: nil,
            diagnostics: diag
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
