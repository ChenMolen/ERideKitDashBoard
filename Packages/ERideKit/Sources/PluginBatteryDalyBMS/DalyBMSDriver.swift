// SPDX-License-Identifier: GPL-3.0-or-later
// Clean-room Daly Smart BMS Slot 4 SmartBMSDriver implementation.

import ERideDomain
import Foundation

/// Slot 4 (`SmartBMSDriver`) implementation for Daly Smart BMS (`FFF0`/`FFF1`/`FFF2`, `0xA5` & `0xD2 0x03`).
public final class DalyBMSDriver: SmartBMSDriver, @unchecked Sendable {
    public static let pluginID = "battery.daly_bms"

    public static let settingsDescriptor = PluginSettingsDescriptor(
        pluginID: pluginID,
        slotKind: .batteryAndRange,
        displayName: "Daly / 达锂智能 BMS",
        summary: "FFF0/FFF1/FFF2 0xA5 / 0xD2 只读电芯与 SOC 遥测",
        supportsBLEScanning: true,
        supportsDedicatedSettingsSheet: false
    )

    public static let excludedNameKeywords: [String] = [
        "LB-", "LB_", "LINGBO", "LBMC", "X260", "凌博",
        "JK-", "JIKONG", "JK_",
        "ANT-", "ANT_", "ANTBMS",
        "FARD", "FARDRIVER", "FD-", "FD_", "YQ", "YUANQU", "YUNQU", "CONTROLDM",
        "JBD", "XIAOXIANG",
        "NINEBOT", "NB-", "NB_", "SEGWAY", "MISCOOTER", "M365",
        "OPENCAN", "SLCAN", "GVRET"
    ]

    public static let defaultWhitelistedNameKeywords: [String] = [
        "DL-", "DL_", "DLBMS", "DALY", "DALYBMS"
    ]

    public let pluginID: String = DalyBMSDriver.pluginID
    public let displayName: String = "Daly / 达锂智能 BMS"
    public let commandGuard: any CommandGuardPolicy = DalyBMSCommandGuardPolicy()

    private struct SessionState {
        var detectedVariant: DalyBMSProtocolVariant?
        var autoPollModbusNext = false
        var pollStepIndex = 0
        var latestFrameTag = ""

        var latestPackStatus: DalyA5PackStatus?
        var latestCellExtreme: DalyA5CellExtreme?
        var latestTempExtreme: DalyA5TempExtreme?
        var latestMOSStatus: DalyA5MOSStatus?
        var latestSystemCounts: DalyA5SystemCounts?
        var latestBalancing: DalyA5Balancing?
        var latestFaults: DalyA5Faults?
        var latestModbus: DalyModbusReading?

        var packVoltageVolts: Double?
        var acquisitionVoltageVolts: Double?
        var rawCurrentAmps: Double?
        var dischargeCurrentAmps: Double?
        var dischargePowerWatts: Double?
        var socPercent: Double?

        var cellCount: Int?
        var cellVoltagesByIndex: [Int: Double] = [:]
        var temperaturesByIndex: [Int: Double] = [:]
        var maxCellVoltageVolts: Double?
        var maxCellIndex: Int?
        var minCellVoltageVolts: Double?
        var minCellIndex: Int?
        var deltaCellMv: Double?
        var avgCellVoltageVolts: Double?
        var maxTempC: Double?
        var maxTempIndex: Int?
        var minTempC: Double?
        var minTempIndex: Int?

        mutating func reset() { self = SessionState() }
    }

    private let lock = NSLock()
    private var config: DalyBMSConfig
    private var accumulator = DalyBMSFrameAccumulator()
    private var sessionState = SessionState()

    public init(config: DalyBMSConfig = DalyBMSConfig()) { self.config = config }

    public var currentConfig: DalyBMSConfig { lock.withLock { config } }
    public var detectedProtocolVariant: DalyBMSProtocolVariant? { lock.withLock { sessionState.detectedVariant } }
    public var lastPackStatus: DalyA5PackStatus? { lock.withLock { sessionState.latestPackStatus } }
    public var lastCellExtreme: DalyA5CellExtreme? { lock.withLock { sessionState.latestCellExtreme } }
    public var lastTempExtreme: DalyA5TempExtreme? { lock.withLock { sessionState.latestTempExtreme } }
    public var lastMOSStatus: DalyA5MOSStatus? { lock.withLock { sessionState.latestMOSStatus } }
    public var lastSystemCounts: DalyA5SystemCounts? { lock.withLock { sessionState.latestSystemCounts } }
    public var lastBalancing: DalyA5Balancing? { lock.withLock { sessionState.latestBalancing } }
    public var lastFaults: DalyA5Faults? { lock.withLock { sessionState.latestFaults } }
    public var lastModbusReading: DalyModbusReading? { lock.withLock { sessionState.latestModbus } }
    public var frameStats: (validFrames: Int, checksumErrors: Int) { lock.withLock { (accumulator.validFrames, accumulator.checksumErrors) } }
    public var defaultPollIntervalMs: Int { lock.withLock { config.pollIntervalMs } }

    public var cachedCellVoltagesVolts: [Double] {
        lock.withLock {
            let maxCount = sessionState.cellCount ?? 48
            return sessionState.cellVoltagesByIndex
                .filter { $0.key >= 1 && $0.key <= maxCount }
                .sorted { $0.key < $1.key }
                .map(\.value)
        }
    }

    public var linkProfile: BLELinkProfile {
        BLELinkProfile(
            slotID: .batteryBMS,
            pluginID: pluginID,
            serviceUUIDs: [DalyBMSProtocol.serviceUUIDString],
            excludedServiceUUIDs: [DalyBMSProtocol.excludedNordicNUSServiceUUID, DalyBMSProtocol.excludedNinebotNUSServiceUUID],
            excludedNameKeywords: Self.excludedNameKeywords,
            notifyCharacteristicUUIDs: [DalyBMSProtocol.notifyUUIDString],
            writeCharacteristicUUIDs: [DalyBMSProtocol.writeUUIDString],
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
        if normalizedServices.contains(where: { $0.hasPrefix("6E400001") }) { return 0 }

        let hasFFF0 = normalizedServices.contains(DalyBMSProtocol.serviceUUIDString) || normalizedServices.contains("FFF0")
        let hasFFE0 = normalizedServices.contains(DalyBMSProtocol.ffe0ServiceUUIDString) || normalizedServices.contains("FFE0")
        let hasFF00 = normalizedServices.contains(DalyBMSProtocol.ff00ServiceUUIDString) || normalizedServices.contains("FF00")
        if (hasFFE0 || hasFF00) && !hasFFF0 { return 0 }

        let candidateNames = [peripheral.name, peripheral.localName ?? ""]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() }
            .filter { !$0.isEmpty }

        for upper in candidateNames {
            if Self.excludedNameKeywords.contains(where: { upper.contains($0) }) { return 0 }
            let tokens = Set(upper.split { !$0.isLetter && !$0.isNumber }.map(String.init))
            if upper == "LB" || upper.hasPrefix("LB") || tokens.contains("LB") { return 0 }
            if upper == "FD" || upper.hasPrefix("FD") || tokens.contains("FD") { return 0 }
            if upper == "ANT" || tokens.contains("ANT") { return 0 }
        }

        if let boundPeripheralID, boundPeripheralID == peripheral.id { return 100 }

        let customKeywords = lock.withLock { config.whitelistedNameKeywords }
        let whitelist = Self.defaultWhitelistedNameKeywords + customKeywords
        guard candidateNames.contains(where: { upper in whitelist.contains { !$0.isEmpty && upper.contains($0) } }) else {
            return 0
        }
        return hasFFF0 ? 90 : 80
    }

    public func configure(profile: VehicleProfile) {
        let decoded = DalyBMSConfig.decode(from: profile, pluginID: pluginID)
        lock.withLock {
            self.config = decoded
            if let raw = sessionState.rawCurrentAmps {
                let mapped = DalyBMSProtocol.applyPolarity(raw, invertPolarity: decoded.invertCurrentPolarity)
                sessionState.dischargeCurrentAmps = mapped
                sessionState.dischargePowerWatts = DalyBMSProtocol.computeDischargePower(
                    packVoltageVolts: sessionState.packVoltageVolts,
                    dischargeCurrentAmps: mapped
                )
            }
        }
    }

    public func initialHandshakeCommands() -> [Data] {
        let (cfg, detected) = lock.withLock { (config, sessionState.detectedVariant) }
        let effective = cfg.protocolVariant == .auto ? detected : cfg.protocolVariant
        switch effective {
        case .classicA5:
            var cmds: [DalyReadOnlyCommand] = [.packStatus, .mosAndCapacity, .systemCounts, .tempExtreme, .cellExtreme]
            if cfg.pollExtendedFrames { cmds.append(.faultFlags) }
            return cmds.map { DalyBMSProtocol.buildA5ReadRequest(command: $0, hostAddress: cfg.hostAddress) }
        case .modbusD2:
            return [DalyBMSProtocol.queryModbusBulk]
        case .auto, nil:
            return [DalyBMSProtocol.buildA5ReadRequest(command: .packStatus, hostAddress: cfg.hostAddress), DalyBMSProtocol.queryModbusBulk]
        }
    }

    public func pollCommand(nowUptime: TimeInterval) -> Data? {
        _ = nowUptime
        return lock.withLock {
            let effective = config.protocolVariant == .auto ? sessionState.detectedVariant : config.protocolVariant
            switch effective {
            case .modbusD2:
                return DalyBMSProtocol.queryModbusBulk
            case .classicA5:
                let seq: [DalyReadOnlyCommand] = config.pollExtendedFrames
                    ? [.packStatus, .tempExtreme, .mosAndCapacity, .packStatus, .cellExtreme, .cellVoltages, .packStatus, .systemCounts, .temperatures, .packStatus, .cellBalancing, .faultFlags]
                    : [.packStatus, .tempExtreme, .mosAndCapacity, .cellExtreme, .systemCounts, .faultFlags]
                let cmd = seq[sessionState.pollStepIndex % seq.count]
                sessionState.pollStepIndex = (sessionState.pollStepIndex + 1) % seq.count
                return DalyBMSProtocol.buildA5ReadRequest(command: cmd, hostAddress: config.hostAddress)
            case .auto, nil:
                let useModbus = sessionState.autoPollModbusNext
                sessionState.autoPollModbusNext.toggle()
                return useModbus ? DalyBMSProtocol.queryModbusBulk : DalyBMSProtocol.buildA5ReadRequest(command: .packStatus, hostAddress: config.hostAddress)
            }
        }
    }

    public func ingestNotification(data: Data, characteristicUUID: String, timestamp: Date, uptime: TimeInterval) -> [TelemetryObservation] {
        let normalizedChar = Self.normalizeServiceUUID(characteristicUUID)
        if !normalizedChar.isEmpty, normalizedChar != DalyBMSProtocol.notifyUUIDString { return [] }

        let (frames, snapshotCfg) = lock.withLock { (accumulator.feed(data, variant: config.protocolVariant), config) }
        guard !frames.isEmpty else { return [] }

        let origin = TelemetryOrigin(domain: .batteryBMS, pluginID: pluginID, displayLabel: displayName)
        var observations: [TelemetryObservation] = []
        for frameData in frames {
            let obs: TelemetryObservation? = lock.withLock {
                guard let decoded = DalyBMSProtocol.parseFrame(frameData, variant: snapshotCfg.protocolVariant, invertCurrentPolarity: snapshotCfg.invertCurrentPolarity) else {
                    return nil
                }
                applyDecodedFrame(decoded, config: snapshotCfg)
                return makeMergedObservation(origin: origin, config: snapshotCfg, timestamp: timestamp, uptime: uptime)
            }
            if let obs { observations.append(obs) }
        }
        return observations
    }

    public func ingestAdvertisement(_ peripheral: BLEDiscoveredPeripheral, uptime: TimeInterval) -> TelemetryObservation? {
        _ = peripheral; _ = uptime; return nil
    }

    public func resetSession() {
        lock.withLock { accumulator.reset(); sessionState.reset() }
    }

    private func applyDecodedFrame(_ decoded: DalyBMSDecodedFrame, config: DalyBMSConfig) {
        let lockA5 = { if config.protocolVariant == .auto { self.sessionState.detectedVariant = .classicA5 } }
        switch decoded {
        case .a5PackStatus(let pack):
            sessionState.latestPackStatus = pack; sessionState.latestFrameTag = "0x90"; lockA5()
            if let v = pack.packVoltageVolts { sessionState.packVoltageVolts = v }
            if let acq = pack.acquisitionVoltageVolts { sessionState.acquisitionVoltageVolts = acq }
            if let rawI = pack.rawCurrentAmps { sessionState.rawCurrentAmps = rawI }
            if let dsgI = pack.dischargeCurrentAmps { sessionState.dischargeCurrentAmps = dsgI }
            if let p = pack.dischargePowerWatts { sessionState.dischargePowerWatts = p }
            if let soc = pack.socPercent { sessionState.socPercent = soc }
        case .a5CellExtreme(let extreme):
            sessionState.latestCellExtreme = extreme; sessionState.latestFrameTag = "0x91"; lockA5()
            if let v = extreme.maxCellVoltageVolts { sessionState.maxCellVoltageVolts = v }
            if let i = extreme.maxCellIndex { sessionState.maxCellIndex = i }
            if let v = extreme.minCellVoltageVolts { sessionState.minCellVoltageVolts = v }
            if let i = extreme.minCellIndex { sessionState.minCellIndex = i }
            if let d = extreme.deltaCellMv { sessionState.deltaCellMv = d }
        case .a5TempExtreme(let temps):
            sessionState.latestTempExtreme = temps; sessionState.latestFrameTag = "0x92"; lockA5()
            if let t = temps.maxTempC { sessionState.maxTempC = t }
            if let i = temps.maxTempIndex { sessionState.maxTempIndex = i }
            if let t = temps.minTempC { sessionState.minTempC = t }
            if let i = temps.minTempIndex { sessionState.minTempIndex = i }
        case .a5MOSStatus(let mos):
            sessionState.latestMOSStatus = mos; sessionState.latestFrameTag = "0x93"; lockA5()
        case .a5SystemCounts(let counts):
            sessionState.latestSystemCounts = counts; sessionState.latestFrameTag = "0x94"; lockA5()
            if let n = counts.cellCount { sessionState.cellCount = n; recomputeCellExtremesFromMap() }
        case .a5CellVoltages(let cellFrame):
            sessionState.latestFrameTag = "0x95"; lockA5()
            for entry in cellFrame.cells { sessionState.cellVoltagesByIndex[entry.index] = entry.value }
            if !cellFrame.cells.isEmpty { recomputeCellExtremesFromMap() }
        case .a5Temperatures(let tempFrame):
            sessionState.latestFrameTag = "0x96"; lockA5()
            for entry in tempFrame.temperatures { sessionState.temperaturesByIndex[entry.index] = entry.value }
            if sessionState.latestTempExtreme == nil, !tempFrame.temperatures.isEmpty {
                sessionState.maxTempC = sessionState.temperaturesByIndex.values.max()
                sessionState.minTempC = sessionState.temperaturesByIndex.values.min()
            }
        case .a5Balancing(let bal):
            sessionState.latestBalancing = bal; sessionState.latestFrameTag = "0x97"; lockA5()
        case .a5Faults(let faults):
            sessionState.latestFaults = faults; sessionState.latestFrameTag = "0x98"; lockA5()
        case .modbusStatus(let modbus):
            sessionState.latestModbus = modbus; sessionState.latestFrameTag = "0xD2_0x03"
            if config.protocolVariant == .auto { sessionState.detectedVariant = .modbusD2 }
            if let v = modbus.packVoltageVolts { sessionState.packVoltageVolts = v }
            if let rawI = modbus.rawCurrentAmps { sessionState.rawCurrentAmps = rawI }
            if let dsgI = modbus.dischargeCurrentAmps { sessionState.dischargeCurrentAmps = dsgI }
            if let p = modbus.dischargePowerWatts { sessionState.dischargePowerWatts = p }
            if let soc = modbus.socPercent { sessionState.socPercent = soc }
            if !modbus.cells.isEmpty {
                sessionState.cellCount = modbus.cells.count
                sessionState.cellVoltagesByIndex.removeAll(keepingCapacity: true)
                for entry in modbus.cells { sessionState.cellVoltagesByIndex[entry.index] = entry.value }
            }
            if let v = modbus.maxCellVoltageVolts { sessionState.maxCellVoltageVolts = v }
            if let i = modbus.maxCellIndex { sessionState.maxCellIndex = i }
            if let v = modbus.minCellVoltageVolts { sessionState.minCellVoltageVolts = v }
            if let i = modbus.minCellIndex { sessionState.minCellIndex = i }
            if let d = modbus.deltaCellMv { sessionState.deltaCellMv = d }
            if let a = modbus.avgCellVoltageVolts { sessionState.avgCellVoltageVolts = a }
            if !modbus.temperatures.isEmpty {
                sessionState.temperaturesByIndex.removeAll(keepingCapacity: true)
                for entry in modbus.temperatures { sessionState.temperaturesByIndex[entry.index] = entry.value }
            }
            if let t = modbus.maxTempC { sessionState.maxTempC = t }
            if let t = modbus.minTempC { sessionState.minTempC = t }
        }
    }

    private func recomputeCellExtremesFromMap() {
        let maxCount = sessionState.cellCount ?? 48
        let valid = sessionState.cellVoltagesByIndex.filter { $0.key >= 1 && $0.key <= maxCount }.sorted { $0.key < $1.key }
        guard let minEntry = valid.min(by: { $0.value < $1.value }),
              let maxEntry = valid.max(by: { $0.value < $1.value }) else { return }
        sessionState.minCellVoltageVolts = minEntry.value
        sessionState.minCellIndex = minEntry.key
        sessionState.maxCellVoltageVolts = maxEntry.value
        sessionState.maxCellIndex = maxEntry.key
        sessionState.deltaCellMv = (maxEntry.value - minEntry.value) * 1000.0
        let mean = valid.reduce(0.0) { $0 + $1.value } / Double(valid.count)
        sessionState.avgCellVoltageVolts = mean.isFinite ? mean : nil
    }

    private func makeMergedObservation(origin: TelemetryOrigin, config: DalyBMSConfig, timestamp: Date, uptime: TimeInterval) -> TelemetryObservation {
        let effectiveProtocol = (sessionState.detectedVariant ?? config.protocolVariant).rawValue
        var diag: [String: String] = [
            "daly.protocol": effectiveProtocol,
            "daly.frameType": sessionState.latestFrameTag,
            "daly.polarityConvention": config.invertCurrentPolarity
                ? "lineCurrentAmps:+charge/-discharge(inverted);daly.rawCurrentAmps:+charge/-discharge"
                : "lineCurrentAmps:+discharge/-charge;daly.rawCurrentAmps:+charge/-discharge"
        ]
        if let acq = sessionState.acquisitionVoltageVolts { diag["daly.acqVoltageV"] = String(format: "%.1f", acq) }
        if let rawI = sessionState.rawCurrentAmps { diag["daly.rawCurrentAmps"] = String(format: "%.1f", rawI) }
        if let maxV = sessionState.maxCellVoltageVolts { diag["daly.maxCellV"] = String(format: "%.3f", maxV) }
        if let maxIdx = sessionState.maxCellIndex { diag["daly.maxCellIndex"] = "\(maxIdx)" }
        if let minV = sessionState.minCellVoltageVolts { diag["daly.minCellV"] = String(format: "%.3f", minV) }
        if let minIdx = sessionState.minCellIndex { diag["daly.minCellIndex"] = "\(minIdx)" }
        if let delta = sessionState.deltaCellMv { diag["daly.deltaCellMv"] = String(format: "%.0f", delta) }
        if let avg = sessionState.avgCellVoltageVolts { diag["daly.avgCellV"] = String(format: "%.3f", avg) }
        if let maxT = sessionState.maxTempC { diag["daly.maxTempC"] = String(format: "%.0f", maxT) }
        if let maxTIdx = sessionState.maxTempIndex { diag["daly.maxTempIndex"] = "\(maxTIdx)" }
        if let minT = sessionState.minTempC { diag["daly.minTempC"] = String(format: "%.0f", minT) }
        if let minTIdx = sessionState.minTempIndex { diag["daly.minTempIndex"] = "\(minTIdx)" }
        for (idx, tempC) in sessionState.temperaturesByIndex.sorted(by: { $0.key < $1.key }) {
            diag["daly.temp\(idx)C"] = String(format: "%.0f", tempC)
        }
        if let mos = sessionState.latestMOSStatus {
            diag["daly.bmsState"] = "\(mos.bmsState)"
            diag["daly.chargingMOSFET"] = mos.chargingMOSFET ? "1" : "0"
            diag["daly.dischargingMOSFET"] = mos.dischargingMOSFET ? "1" : "0"
            diag["daly.bmsLife"] = "\(mos.bmsLife)"
            if let rem = mos.remainingCapacityAh { diag["daly.remainingAh"] = String(format: "%.3f", rem) }
        }
        if let counts = sessionState.latestSystemCounts {
            if let n = counts.cellCount { diag["daly.activeCells"] = "\(n)" }
            if let t = counts.tempSensorCount { diag["daly.tempSensorCount"] = "\(t)" }
            diag["daly.chargerConnected"] = counts.chargerConnected ? "1" : "0"
            diag["daly.loadConnected"] = counts.loadConnected ? "1" : "0"
            if let cycles = counts.cycles { diag["daly.cycles"] = "\(cycles)" }
        } else if let cellCount = sessionState.cellCount {
            diag["daly.activeCells"] = "\(cellCount)"
        }
        if let bal = sessionState.latestBalancing {
            let maxCells = sessionState.cellCount ?? 48
            diag["daly.balancingActiveCount"] = "\(bal.activeCellIndices.filter { $0 <= maxCells }.count)"
            diag["daly.balancingMask"] = "0x" + bal.maskBytes.map { String(format: "%02X", $0) }.joined()
        }
        if let faults = sessionState.latestFaults {
            diag["daly.errors"] = faults.rawMaskHex
            if !faults.activeFaults.isEmpty { diag["daly.errorSummary"] = faults.activeFaults.joined(separator: ", ") }
        }
        if let modbus = sessionState.latestModbus {
            if !modbus.errorWords.isEmpty { diag["daly.modbusErrors"] = modbus.errorWords.map { String(format: "0x%04X", $0) }.joined(separator: ",") }
            if let st = modbus.statusWord { diag["daly.modbusStatus"] = String(format: "0x%04X", st) }
        }

        return TelemetryObservation(
            origin: origin, observedUptime: uptime, timestamp: timestamp,
            lineCurrentAmps: sessionState.dischargeCurrentAmps, powerWatts: sessionState.dischargePowerWatts,
            controllerTempC: sessionState.maxTempC, batteryPercent: sessionState.socPercent,
            batteryVoltageVolts: sessionState.packVoltageVolts, powerEvidence: nil, diagnostics: diag
        )
    }

    private static func normalizeServiceUUID(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        return trimmed.count == 4 ? "0000\(trimmed)-0000-1000-8000-00805F9B34FB" : trimmed
    }
}
