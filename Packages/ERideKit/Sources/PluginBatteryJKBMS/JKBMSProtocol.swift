// SPDX-License-Identifier: GPL-3.0-or-later
// Clean-room JK / Jikong Smart BMS (JK02 24S & 32S) BLE wire codec, MTU accumulator, and fail-closed command guard.
// Derived strictly from publicly documented wire specifications (`syssi/esphome-jk-bms`, GPL-3.0).

import ERideDomain
import Foundation

/// JK02 frame layout variant (`24S` hardware < 11.0 vs `32S` hardware >= 11.0).
public enum JKBMSProtocolVariant: String, Codable, CaseIterable, Equatable, Sendable {
    case auto = "auto"
    case jk02_24s = "jk02_24s"
    case jk02_32s = "jk02_32s"

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = (try? container.decode(String.self)) ?? ""
        self = JKBMSProtocolVariant(rawValue: raw) ?? .auto
    }
}

/// Whitelisted read-only JK02 request commands (`AA 55 90 EB`).
public enum JKBMSReadOnlyCommand: UInt8, CaseIterable, Equatable, Sendable {
    case cellInfo = 0x96
    case deviceInfo = 0x97
}

/// JK02 response frame types (`55 AA EB 90`).
public enum JKBMSFrameType: UInt8, Equatable, Sendable {
    case settings = 0x01
    case cellInfo = 0x02
    case deviceInfo = 0x03
}

/// Active balancing state reported in JK02 `0x02` frames.
public enum JKBMSBalancingAction: UInt8, Equatable, Sendable {
    case off = 0x00
    case charging = 0x01
    case discharging = 0x02

    public var label: String {
        switch self {
        case .off: return "off"
        case .charging: return "charging"
        case .discharging: return "discharging"
        }
    }
}

/// Decoded JK02 `0x01` BMS protection settings and switch state snapshot.
public struct JKBMSSettingsReading: Equatable, Sendable {
    public var frameCounter: UInt8
    public var smartSleepVoltageVolts: Double?
    public var cellUVPVolts: Double?
    public var cellUVPRVolts: Double?
    public var cellOVPVolts: Double?
    public var cellOVPRVolts: Double?
    public var balanceTriggerVolts: Double?
    public var soc100CellVolts: Double?
    public var soc0CellVolts: Double?
    public var requestChargeCellVolts: Double?
    public var powerOffCellVolts: Double?
    public var maxChargeCurrentAmps: Double?
    public var chargeOCPDelaySeconds: UInt32?
    public var maxDischargeCurrentAmps: Double?
    public var dischargeOCPDelaySeconds: UInt32?
    public var chargeUndertempRecoveryC: Double?
    public var mosfetOTPRecoveryC: Double?
    public var cellCount: Int?
    public var chargeSwitchEnabled: Bool?
    public var dischargeSwitchEnabled: Bool?
    public var balancerSwitchEnabled: Bool?
    public var rawHex: String

    public init(
        frameCounter: UInt8 = 0,
        smartSleepVoltageVolts: Double? = nil,
        cellUVPVolts: Double? = nil,
        cellUVPRVolts: Double? = nil,
        cellOVPVolts: Double? = nil,
        cellOVPRVolts: Double? = nil,
        balanceTriggerVolts: Double? = nil,
        soc100CellVolts: Double? = nil,
        soc0CellVolts: Double? = nil,
        requestChargeCellVolts: Double? = nil,
        powerOffCellVolts: Double? = nil,
        maxChargeCurrentAmps: Double? = nil,
        chargeOCPDelaySeconds: UInt32? = nil,
        maxDischargeCurrentAmps: Double? = nil,
        dischargeOCPDelaySeconds: UInt32? = nil,
        chargeUndertempRecoveryC: Double? = nil,
        mosfetOTPRecoveryC: Double? = nil,
        cellCount: Int? = nil,
        chargeSwitchEnabled: Bool? = nil,
        dischargeSwitchEnabled: Bool? = nil,
        balancerSwitchEnabled: Bool? = nil,
        rawHex: String = ""
    ) {
        self.frameCounter = frameCounter
        self.smartSleepVoltageVolts = smartSleepVoltageVolts
        self.cellUVPVolts = cellUVPVolts
        self.cellUVPRVolts = cellUVPRVolts
        self.cellOVPVolts = cellOVPVolts
        self.cellOVPRVolts = cellOVPRVolts
        self.balanceTriggerVolts = balanceTriggerVolts
        self.soc100CellVolts = soc100CellVolts
        self.soc0CellVolts = soc0CellVolts
        self.requestChargeCellVolts = requestChargeCellVolts
        self.powerOffCellVolts = powerOffCellVolts
        self.maxChargeCurrentAmps = maxChargeCurrentAmps
        self.chargeOCPDelaySeconds = chargeOCPDelaySeconds
        self.maxDischargeCurrentAmps = maxDischargeCurrentAmps
        self.dischargeOCPDelaySeconds = dischargeOCPDelaySeconds
        self.chargeUndertempRecoveryC = chargeUndertempRecoveryC
        self.mosfetOTPRecoveryC = mosfetOTPRecoveryC
        self.cellCount = cellCount
        self.chargeSwitchEnabled = chargeSwitchEnabled
        self.dischargeSwitchEnabled = dischargeSwitchEnabled
        self.balancerSwitchEnabled = balancerSwitchEnabled
        self.rawHex = rawHex
    }
}

/// Decoded JK02 `0x03` device metadata frame.
/// Note: Device passcode (`62..77`) and setup passcode (`97..101`) are intentionally excluded and never stored or logged.
public struct JKBMSDeviceInfoReading: Equatable, Sendable {
    public var frameCounter: UInt8
    public var vendorID: String
    public var hardwareVersion: String
    public var softwareVersion: String
    public var uptimeSeconds: UInt32
    public var powerOnCount: UInt32
    public var deviceName: String
    public var manufacturingDate: String
    public var serialNumber: String
    public var hardwareMajorVersion: Int?
    public var softwareMajorVersion: Int?
    public var inferredVariant: JKBMSProtocolVariant?

    public init(
        frameCounter: UInt8 = 0,
        vendorID: String = "",
        hardwareVersion: String = "",
        softwareVersion: String = "",
        uptimeSeconds: UInt32 = 0,
        powerOnCount: UInt32 = 0,
        deviceName: String = "",
        manufacturingDate: String = "",
        serialNumber: String = "",
        hardwareMajorVersion: Int? = nil,
        softwareMajorVersion: Int? = nil,
        inferredVariant: JKBMSProtocolVariant? = nil
    ) {
        self.frameCounter = frameCounter
        self.vendorID = vendorID
        self.hardwareVersion = hardwareVersion
        self.softwareVersion = softwareVersion
        self.uptimeSeconds = uptimeSeconds
        self.powerOnCount = powerOnCount
        self.deviceName = deviceName
        self.manufacturingDate = manufacturingDate
        self.serialNumber = serialNumber
        self.hardwareMajorVersion = hardwareMajorVersion
        self.softwareMajorVersion = softwareMajorVersion
        self.inferredVariant = inferredVariant
    }
}

/// Decoded JK02 `0x02` live cell, voltage, current, temperature, SOC, and fault telemetry frame.
///
/// Polarity Convention:
/// - `rawCurrentAmps` / `rawSignedPowerWatts`: JK-BMS wire polarity (`+` = charging, `-` = discharging).
/// - `dischargeCurrentAmps` / `dischargePowerWatts`: ERideKit `TelemetryObservation` polarity (`+` = discharging/propulsion, `-` = charging/regen).
public struct JKBMSCellInfoReading: Equatable, Sendable {
    public var variant: JKBMSProtocolVariant
    public var frameCounter: UInt8
    public var cellVoltagesVolts: [Double]
    public var activeCellCount: Int
    public var enabledCellMask: UInt32
    public var averageCellVoltageVolts: Double?
    public var deltaCellVoltageVolts: Double?
    public var minCellVoltageVolts: Double?
    public var maxCellVoltageVolts: Double?
    public var minCellIndex: Int?
    public var maxCellIndex: Int?
    public var packVoltageVolts: Double?
    public var rawCurrentAmps: Double?
    public var dischargeCurrentAmps: Double?
    public var rawSignedPowerWatts: Double?
    public var dischargePowerWatts: Double?
    public var temp1C: Double?
    public var temp2C: Double?
    public var mosTempC: Double?
    public var errorsBitmask: UInt32
    public var activeErrors: [String]
    public var balancingCurrentAmps: Double?
    public var balancingAction: JKBMSBalancingAction?
    public var socPercent: Double?
    public var remainingCapacityAh: Double?
    public var nominalCapacityAh: Double?
    public var cycleCount: UInt32?
    public var totalCycleCapacityAh: Double?
    public var sohPercent: Double?
    public var prechargeStatus: Bool?
    public var userAlarmBitmask: UInt16
    public var totalRuntimeSeconds: UInt32
    public var chargingMOSFETEnabled: Bool?
    public var dischargingMOSFETEnabled: Bool?
    public var prechargingActive: Bool?
    public var rawHex: String

    public init(
        variant: JKBMSProtocolVariant,
        frameCounter: UInt8 = 0,
        cellVoltagesVolts: [Double] = [],
        activeCellCount: Int = 0,
        enabledCellMask: UInt32 = 0,
        averageCellVoltageVolts: Double? = nil,
        deltaCellVoltageVolts: Double? = nil,
        minCellVoltageVolts: Double? = nil,
        maxCellVoltageVolts: Double? = nil,
        minCellIndex: Int? = nil,
        maxCellIndex: Int? = nil,
        packVoltageVolts: Double? = nil,
        rawCurrentAmps: Double? = nil,
        dischargeCurrentAmps: Double? = nil,
        rawSignedPowerWatts: Double? = nil,
        dischargePowerWatts: Double? = nil,
        temp1C: Double? = nil,
        temp2C: Double? = nil,
        mosTempC: Double? = nil,
        errorsBitmask: UInt32 = 0,
        activeErrors: [String] = [],
        balancingCurrentAmps: Double? = nil,
        balancingAction: JKBMSBalancingAction? = nil,
        socPercent: Double? = nil,
        remainingCapacityAh: Double? = nil,
        nominalCapacityAh: Double? = nil,
        cycleCount: UInt32? = nil,
        totalCycleCapacityAh: Double? = nil,
        sohPercent: Double? = nil,
        prechargeStatus: Bool? = nil,
        userAlarmBitmask: UInt16 = 0,
        totalRuntimeSeconds: UInt32 = 0,
        chargingMOSFETEnabled: Bool? = nil,
        dischargingMOSFETEnabled: Bool? = nil,
        prechargingActive: Bool? = nil,
        rawHex: String = ""
    ) {
        self.variant = variant
        self.frameCounter = frameCounter
        self.cellVoltagesVolts = cellVoltagesVolts
        self.activeCellCount = activeCellCount
        self.enabledCellMask = enabledCellMask
        self.averageCellVoltageVolts = averageCellVoltageVolts
        self.deltaCellVoltageVolts = deltaCellVoltageVolts
        self.minCellVoltageVolts = minCellVoltageVolts
        self.maxCellVoltageVolts = maxCellVoltageVolts
        self.minCellIndex = minCellIndex
        self.maxCellIndex = maxCellIndex
        self.packVoltageVolts = packVoltageVolts
        self.rawCurrentAmps = rawCurrentAmps
        self.dischargeCurrentAmps = dischargeCurrentAmps
        self.rawSignedPowerWatts = rawSignedPowerWatts
        self.dischargePowerWatts = dischargePowerWatts
        self.temp1C = temp1C
        self.temp2C = temp2C
        self.mosTempC = mosTempC
        self.errorsBitmask = errorsBitmask
        self.activeErrors = activeErrors
        self.balancingCurrentAmps = balancingCurrentAmps
        self.balancingAction = balancingAction
        self.socPercent = socPercent
        self.remainingCapacityAh = remainingCapacityAh
        self.nominalCapacityAh = nominalCapacityAh
        self.cycleCount = cycleCount
        self.totalCycleCapacityAh = totalCycleCapacityAh
        self.sohPercent = sohPercent
        self.prechargeStatus = prechargeStatus
        self.userAlarmBitmask = userAlarmBitmask
        self.totalRuntimeSeconds = totalRuntimeSeconds
        self.chargingMOSFETEnabled = chargingMOSFETEnabled
        self.dischargingMOSFETEnabled = dischargingMOSFETEnabled
        self.prechargingActive = prechargingActive
        self.rawHex = rawHex
    }
}

/// Decoded JK02 frame payload.
public enum JKBMSDecodedFrame: Equatable, Sendable {
    case settings(JKBMSSettingsReading)
    case cellInfo(JKBMSCellInfoReading)
    case deviceInfo(JKBMSDeviceInfoReading)
    case unknown(frameType: UInt8)
}

/// Pure `[UInt8]`-backed JK02 wire protocol codec and checksum helpers.
public enum JKBMSProtocol {
    public static let serviceUUIDString = "0000FFE0-0000-1000-8000-00805F9B34FB"
    public static let notifyCharacteristicUUIDString = "0000FFE1-0000-1000-8000-00805F9B34FB"
    public static let writeCharacteristicUUIDString = "0000FFE1-0000-1000-8000-00805F9B34FB"

    public static let excludedNordicNUSServiceUUID = "6E400001-B5A3-F393-E0A9-E50E24DCCA9E"
    public static let excludedNinebotNUSServiceUUID = "6E400001-0000-0000-006E-696E65626F74"

    public static let requestPreamble: [UInt8] = [0xAA, 0x55, 0x90, 0xEB]
    public static let responsePreamble: [UInt8] = [0x55, 0xAA, 0xEB, 0x90]
    public static let requestFrameLength = 20
    public static let responseFrameLength = 300

    public static let queryCellInfo: Data = buildRequestFrame(command: .cellInfo)
    public static let queryDeviceInfo: Data = buildRequestFrame(command: .deviceInfo)

    public static let errorFlagDescriptions: [String] = [
        "Charge Overtemperature",
        "Charge Undertemperature",
        "Coprocessor Communication Error",
        "Cell Undervoltage",
        "Battery Pack Undervoltage",
        "Discharge Overcurrent",
        "Discharge Short Circuit",
        "Discharge Overtemperature",
        "Wire Resistance",
        "MOSFET Overtemperature",
        "Cell Count Mismatch",
        "Current Sensor Anomaly",
        "Cell Overvoltage",
        "Battery Pack Overvoltage",
        "Charge Overcurrent Protection",
        "Charge Short Circuit"
    ]

    public static func buildRequestFrame(command: JKBMSReadOnlyCommand) -> Data {
        var bytes: [UInt8] = [
            0xAA, 0x55, 0x90, 0xEB,
            command.rawValue,
            0x00,
            0x00, 0x00, 0x00, 0x00,
            0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00
        ]
        bytes.append(computeSum8(bytes))
        return Data(bytes)
    }

    public static func computeSum8(_ bytes: [UInt8]) -> UInt8 {
        var sum = 0
        for byte in bytes {
            sum = (sum + Int(byte)) & 0xFF
        }
        return UInt8(sum)
    }

    public static func verifyRequestChecksum(_ data: Data) -> Bool {
        verifyRequestChecksum([UInt8](data))
    }

    public static func verifyRequestChecksum(_ bytes: [UInt8]) -> Bool {
        guard bytes.count == requestFrameLength,
              bytes[0] == requestPreamble[0],
              bytes[1] == requestPreamble[1],
              bytes[2] == requestPreamble[2],
              bytes[3] == requestPreamble[3] else {
            return false
        }
        return computeSum8(Array(bytes[0..<19])) == bytes[19]
    }

    public static func verifyResponseChecksum(_ data: Data) -> Bool {
        verifyResponseChecksum([UInt8](data))
    }

    public static func verifyResponseChecksum(_ bytes: [UInt8]) -> Bool {
        guard bytes.count >= responseFrameLength,
              bytes[0] == responsePreamble[0],
              bytes[1] == responsePreamble[1],
              bytes[2] == responsePreamble[2],
              bytes[3] == responsePreamble[3] else {
            return false
        }
        return computeSum8(Array(bytes[0..<299])) == bytes[299]
    }

    public static func hexString(of data: Data) -> String {
        [UInt8](data).map { String(format: "%02X", $0) }.joined(separator: " ")
    }

    public static func data(fromHex hexString: String) -> Data? {
        let cleaned = hexString
            .replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "\n", with: "")
            .replacingOccurrences(of: "\r", with: "")
            .replacingOccurrences(of: "\t", with: "")
        guard !cleaned.isEmpty, cleaned.count % 2 == 0 else { return nil }
        var bytes: [UInt8] = []
        bytes.reserveCapacity(cleaned.count / 2)
        var index = cleaned.startIndex
        while index < cleaned.endIndex {
            let next = cleaned.index(index, offsetBy: 2)
            guard let value = UInt8(cleaned[index..<next], radix: 16) else { return nil }
            bytes.append(value)
            index = next
        }
        return Data(bytes)
    }

    /// Parses and validates a 300-byte JK02 response frame (`55 AA EB 90`).
    /// Trailing bytes past index 299 (up to 320-byte firmware variants) are ignored safely while validating `sum8` at byte 299.
    public static func parseFrame(
        _ data: Data,
        variant: JKBMSProtocolVariant = .auto,
        hintedVariant: JKBMSProtocolVariant? = nil
    ) -> JKBMSDecodedFrame? {
        let rawBytes = [UInt8](data)
        guard verifyResponseChecksum(rawBytes) else {
            return nil
        }
        let bytes = Array(rawBytes[0..<responseFrameLength])
        let frameType = bytes[4]

        switch frameType {
        case JKBMSFrameType.settings.rawValue:
            return .settings(decodeSettings(bytes))
        case JKBMSFrameType.cellInfo.rawValue:
            let resolvedVariant: JKBMSProtocolVariant
            switch variant {
            case .jk02_24s:
                resolvedVariant = .jk02_24s
            case .jk02_32s:
                resolvedVariant = .jk02_32s
            case .auto:
                resolvedVariant = detectCellInfoVariant(bytes: bytes, hintedVariant: hintedVariant)
            }
            return .cellInfo(decodeCellInfo(bytes, variant: resolvedVariant))
        case JKBMSFrameType.deviceInfo.rawValue:
            return .deviceInfo(decodeDeviceInfo(bytes))
        default:
            return .unknown(frameType: frameType)
        }
    }

    /// Detects whether a validated 300-byte `0x02` frame uses `JK02_24S` or `JK02_32S` byte offsets.
    public static func detectCellInfoVariant(
        bytes: [UInt8],
        hintedVariant: JKBMSProtocolVariant? = nil
    ) -> JKBMSProtocolVariant {
        guard bytes.count >= responseFrameLength else { return .jk02_24s }

        let eval24 = evaluateLayout(bytes: bytes, is32S: false)
        let eval32 = evaluateLayout(bytes: bytes, is32S: true)

        if eval32.activeCellCount > 24 && eval32.packVoltageMatches {
            return .jk02_32s
        }
        if eval32.packVoltageMatches && !eval24.packVoltageMatches {
            return .jk02_32s
        }
        if eval24.packVoltageMatches && !eval32.packVoltageMatches {
            return .jk02_24s
        }

        // Only consider structural tie-break toward 32S when 32S actually has positive cell/voltage evidence or an explicit hint.
        let hasPositive32SEvidence = eval32.activeCellCount > 24 || eval32.packVoltageMatches || hintedVariant == .jk02_32s
        guard hasPositive32SEvidence else {
            return .jk02_24s
        }

        let total24 = eval24.score + (hintedVariant == .jk02_24s ? 3 : 0)
        let total32 = eval32.score + (hintedVariant == .jk02_32s ? 3 : 0)
        if total32 > total24 {
            return .jk02_32s
        }
        if total24 > total32 {
            return .jk02_24s
        }
        return hintedVariant == .jk02_32s ? .jk02_32s : .jk02_24s
    }

    private static func evaluateLayout(bytes: [UInt8], is32S: Bool) -> (score: Int, activeCellCount: Int, packVoltageMatches: Bool) {
        let maxCells = is32S ? 32 : 24
        let offset1 = is32S ? 16 : 0
        let offset2 = is32S ? 32 : 0
        var score = 0

        var activeCellsMv: [Int] = []
        for idx in 0..<maxCells {
            let mv = Int(u16LE(bytes, offset: 6 + idx * 2))
            if (500...5500).contains(mv) {
                activeCellsMv.append(mv)
            }
        }
        if is32S && activeCellsMv.count > 24 {
            score += 6
        }

        let packMv = Int(u32LE(bytes, offset: 118 + offset2))
        var packVoltageMatches = false
        if !activeCellsMv.isEmpty, (500...200_000).contains(packMv) {
            let sumCellsMv = activeCellsMv.reduce(0, +)
            let tolerance = max(2_000, activeCellsMv.count * 150)
            if abs(packMv - sumCellsMv) <= tolerance {
                packVoltageMatches = true
                score += 10
            }
        }

        if !activeCellsMv.isEmpty {
            let avgMv = Int(u16LE(bytes, offset: 58 + offset1))
            let meanMv = activeCellsMv.reduce(0, +) / activeCellsMv.count
            if abs(avgMv - meanMv) <= 100 {
                score += 4
            }
            let maxIdx = Int(bytes[62 + offset1])
            let minIdx = Int(bytes[63 + offset1])
            if maxIdx < maxCells && minIdx < maxCells {
                score += 2
            }
        }

        if !activeCellsMv.isEmpty || packMv > 0 {
            let soc = bytes[141 + offset2]
            if soc <= 100 {
                score += 2
            }
            let chg = bytes[166 + offset2]
            let dsg = bytes[167 + offset2]
            if chg <= 1 && dsg <= 1 {
                score += 2
            }
            let mosOffset = is32S ? 144 : 134
            if decodeTemp(bytes, offset: mosOffset) != nil {
                score += 1
            }
        }

        return (score, activeCellsMv.count, packVoltageMatches)
    }

    private static func decodeCellInfo(_ bytes: [UInt8], variant: JKBMSProtocolVariant) -> JKBMSCellInfoReading {
        let is32S = (variant == .jk02_32s)
        let maxCells = is32S ? 32 : 24
        let offset1 = is32S ? 16 : 0
        let offset2 = is32S ? 32 : 0

        var cellVoltages: [Double] = []
        cellVoltages.reserveCapacity(maxCells)
        var minMv: Int?
        var maxMv: Int?

        for idx in 0..<maxCells {
            let mv = Int(u16LE(bytes, offset: 6 + idx * 2))
            guard (500...5500).contains(mv) else { continue }
            let volts = Double(mv) * 0.001
            guard volts.isFinite else { continue }
            cellVoltages.append(volts)
            if let curMin = minMv {
                if mv < curMin { minMv = mv }
            } else {
                minMv = mv
            }
            if let curMax = maxMv {
                if mv > curMax { maxMv = mv }
            } else {
                maxMv = mv
            }
        }

        let enabledMask = u32LE(bytes, offset: 54 + offset1)
        let rawAvgMv = Int(u16LE(bytes, offset: 58 + offset1))
        let avgVolts: Double?
        if (500...5500).contains(rawAvgMv) {
            avgVolts = Double(rawAvgMv) * 0.001
        } else if !cellVoltages.isEmpty {
            let mean = cellVoltages.reduce(0, +) / Double(cellVoltages.count)
            avgVolts = mean.isFinite ? mean : nil
        } else {
            avgVolts = nil
        }

        let rawDeltaMv = Int(u16LE(bytes, offset: 60 + offset1))
        let deltaVolts: Double? = rawDeltaMv <= 5000 ? Double(rawDeltaMv) * 0.001 : nil

        let rawMaxIdx = Int(bytes[62 + offset1])
        let rawMinIdx = Int(bytes[63 + offset1])
        let maxCellIdx: Int? = rawMaxIdx < maxCells ? (rawMaxIdx + 1) : nil
        let minCellIdx: Int? = rawMinIdx < maxCells ? (rawMinIdx + 1) : nil

        let rawPackMv = u32LE(bytes, offset: 118 + offset2)
        let packVoltsCandidate = Double(rawPackMv) * 0.001
        let packVoltageVolts: Double? = (rawPackMv != 0xFFFF_FFFF
            && packVoltsCandidate.isFinite
            && packVoltsCandidate >= 0.5
            && packVoltsCandidate <= 200.0) ? packVoltsCandidate : nil

        let rawCurrentMa = i32LE(bytes, offset: 126 + offset2)
        let rawCurrentCandidate = Double(rawCurrentMa) * 0.001
        let rawCurrentAmps: Double? = (rawCurrentMa != Int32.min
            && rawCurrentMa != Int32.max
            && rawCurrentCandidate.isFinite
            && abs(rawCurrentCandidate) <= 1000.0) ? rawCurrentCandidate : nil

        let dischargeCurrentAmps: Double? = rawCurrentAmps.map { amps in
            amps == 0.0 ? 0.0 : -amps
        }

        let rawSignedPowerWatts: Double?
        if let v = packVoltageVolts, let i = rawCurrentAmps {
            let p = v * i
            rawSignedPowerWatts = p.isFinite ? (p == 0.0 ? 0.0 : p) : nil
        } else {
            rawSignedPowerWatts = nil
        }

        let dischargePowerWatts: Double?
        if let v = packVoltageVolts, let i = dischargeCurrentAmps {
            let p = v * i
            dischargePowerWatts = p.isFinite ? (p == 0.0 ? 0.0 : p) : nil
        } else {
            dischargePowerWatts = nil
        }

        let temp1C = decodeTemp(bytes, offset: 130 + offset2)
        let temp2C = decodeTemp(bytes, offset: 132 + offset2)
        let mosTempC = decodeTemp(bytes, offset: is32S ? 144 : 134)

        let errorsBitmask: UInt32 = is32S
            ? u32LE(bytes, offset: 166)
            : UInt32(u16LE(bytes, offset: 136))

        var activeErrors: [String] = []
        for bit in 0..<errorFlagDescriptions.count {
            if (errorsBitmask & (UInt32(1) << bit)) != 0 {
                activeErrors.append(errorFlagDescriptions[bit])
            }
        }

        let rawBalMa = i16LE(bytes, offset: 138 + offset2)
        let balCandidate = Double(rawBalMa) * 0.001
        let balancingCurrentAmps: Double? = (rawBalMa != Int16.min
            && rawBalMa != Int16.max
            && balCandidate.isFinite
            && abs(balCandidate) <= 20.0) ? balCandidate : nil

        let balancingAction = JKBMSBalancingAction(rawValue: bytes[140 + offset2])

        let rawSoc = bytes[141 + offset2]
        let socPercent: Double? = rawSoc <= 100 ? Double(rawSoc) : nil

        let remMah = u32LE(bytes, offset: 142 + offset2)
        let remainingCapacityAh: Double? = remMah != 0xFFFF_FFFF ? Double(remMah) * 0.001 : nil

        let nomMah = u32LE(bytes, offset: 146 + offset2)
        let nominalCapacityAh: Double? = nomMah != 0xFFFF_FFFF ? Double(nomMah) * 0.001 : nil

        let rawCycles = u32LE(bytes, offset: 150 + offset2)
        let cycleCount: UInt32? = rawCycles != 0xFFFF_FFFF ? rawCycles : nil

        let totCycleMah = u32LE(bytes, offset: 154 + offset2)
        let totalCycleCapacityAh: Double? = totCycleMah != 0xFFFF_FFFF ? Double(totCycleMah) * 0.001 : nil

        let rawSoh = bytes[158 + offset2]
        let sohPercent: Double? = rawSoh <= 100 ? Double(rawSoh) : nil

        let prechargeStatus: Bool? = decodeBoolFlag(bytes[159 + offset2])
        let userAlarmBitmask = u16LE(bytes, offset: 160 + offset2)
        let totalRuntimeSeconds = u32LE(bytes, offset: 162 + offset2)
        let chargingMOSFETEnabled = decodeBoolFlag(bytes[166 + offset2])
        let dischargingMOSFETEnabled = decodeBoolFlag(bytes[167 + offset2])
        let prechargingActive = decodeBoolFlag(bytes[168 + offset2])

        return JKBMSCellInfoReading(
            variant: variant,
            frameCounter: bytes[5],
            cellVoltagesVolts: cellVoltages,
            activeCellCount: cellVoltages.count,
            enabledCellMask: enabledMask,
            averageCellVoltageVolts: avgVolts,
            deltaCellVoltageVolts: deltaVolts,
            minCellVoltageVolts: minMv.map { Double($0) * 0.001 },
            maxCellVoltageVolts: maxMv.map { Double($0) * 0.001 },
            minCellIndex: minCellIdx,
            maxCellIndex: maxCellIdx,
            packVoltageVolts: packVoltageVolts,
            rawCurrentAmps: rawCurrentAmps,
            dischargeCurrentAmps: dischargeCurrentAmps,
            rawSignedPowerWatts: rawSignedPowerWatts,
            dischargePowerWatts: dischargePowerWatts,
            temp1C: temp1C,
            temp2C: temp2C,
            mosTempC: mosTempC,
            errorsBitmask: errorsBitmask,
            activeErrors: activeErrors,
            balancingCurrentAmps: balancingCurrentAmps,
            balancingAction: balancingAction,
            socPercent: socPercent,
            remainingCapacityAh: remainingCapacityAh,
            nominalCapacityAh: nominalCapacityAh,
            cycleCount: cycleCount,
            totalCycleCapacityAh: totalCycleCapacityAh,
            sohPercent: sohPercent,
            prechargeStatus: prechargeStatus,
            userAlarmBitmask: userAlarmBitmask,
            totalRuntimeSeconds: totalRuntimeSeconds,
            chargingMOSFETEnabled: chargingMOSFETEnabled,
            dischargingMOSFETEnabled: dischargingMOSFETEnabled,
            prechargingActive: prechargingActive,
            rawHex: bytes.map { String(format: "%02X", $0) }.joined(separator: " ")
        )
    }

    private static func decodeSettings(_ bytes: [UInt8]) -> JKBMSSettingsReading {
        func cellVolts(_ offset: Int) -> Double? {
            let mv = u32LE(bytes, offset: offset)
            guard mv != 0xFFFF_FFFF, mv <= 10_000 else { return nil }
            return Double(mv) * 0.001
        }
        func currentAmps(_ offset: Int) -> Double? {
            let ma = u32LE(bytes, offset: offset)
            guard ma != 0xFFFF_FFFF, ma <= 1_000_000 else { return nil }
            return Double(ma) * 0.001
        }
        func tempC32(_ offset: Int) -> Double? {
            let raw = i32LE(bytes, offset: offset)
            guard raw != Int32.min, raw != Int32.max else { return nil }
            let c = Double(raw) * 0.1
            guard c.isFinite, (-60.0...150.0).contains(c) else { return nil }
            return c
        }

        let rawCellCount = u32LE(bytes, offset: 114)
        let cellCount: Int? = (1...32).contains(rawCellCount) ? Int(rawCellCount) : nil

        return JKBMSSettingsReading(
            frameCounter: bytes[5],
            smartSleepVoltageVolts: cellVolts(6),
            cellUVPVolts: cellVolts(10),
            cellUVPRVolts: cellVolts(14),
            cellOVPVolts: cellVolts(18),
            cellOVPRVolts: cellVolts(22),
            balanceTriggerVolts: cellVolts(26),
            soc100CellVolts: cellVolts(30),
            soc0CellVolts: cellVolts(34),
            requestChargeCellVolts: cellVolts(38),
            powerOffCellVolts: cellVolts(46),
            maxChargeCurrentAmps: currentAmps(50),
            chargeOCPDelaySeconds: u32LE(bytes, offset: 54),
            maxDischargeCurrentAmps: currentAmps(62),
            dischargeOCPDelaySeconds: u32LE(bytes, offset: 66),
            chargeUndertempRecoveryC: tempC32(102),
            mosfetOTPRecoveryC: tempC32(110),
            cellCount: cellCount,
            chargeSwitchEnabled: decodeBoolFlag32(u32LE(bytes, offset: 118)),
            dischargeSwitchEnabled: decodeBoolFlag32(u32LE(bytes, offset: 122)),
            balancerSwitchEnabled: decodeBoolFlag32(u32LE(bytes, offset: 126)),
            rawHex: bytes.map { String(format: "%02X", $0) }.joined(separator: " ")
        )
    }

    private static func decodeDeviceInfo(_ bytes: [UInt8]) -> JKBMSDeviceInfoReading {
        let vendorID = extractASCII(Array(bytes[6..<22]))
        let hardwareVersion = extractASCII(Array(bytes[22..<30]))
        let softwareVersion = extractASCII(Array(bytes[30..<38]))
        let uptimeSeconds = u32LE(bytes, offset: 38)
        let powerOnCount = u32LE(bytes, offset: 42)
        let deviceName = extractASCII(Array(bytes[46..<62]))
        // Bytes 62..<78 (Device Passcode) and 97..<102 (Setup Passcode) are intentionally skipped.
        let manufacturingDate = extractASCII(Array(bytes[78..<86]))
        let serialNumber = extractASCII(Array(bytes[86..<97]))

        let hwMajor = parseLeadingMajorVersion(hardwareVersion)
        let swMajor = parseLeadingMajorVersion(softwareVersion)
        let inferredVariant: JKBMSProtocolVariant?
        if let hwMajor {
            if hwMajor >= 11 {
                inferredVariant = .jk02_32s
            } else if (6...10).contains(hwMajor) {
                inferredVariant = .jk02_24s
            } else {
                inferredVariant = nil
            }
        } else if let swMajor {
            if swMajor >= 11 {
                inferredVariant = .jk02_32s
            } else if (6...10).contains(swMajor) {
                inferredVariant = .jk02_24s
            } else {
                inferredVariant = nil
            }
        } else {
            inferredVariant = nil
        }

        return JKBMSDeviceInfoReading(
            frameCounter: bytes[5],
            vendorID: vendorID,
            hardwareVersion: hardwareVersion,
            softwareVersion: softwareVersion,
            uptimeSeconds: uptimeSeconds,
            powerOnCount: powerOnCount,
            deviceName: deviceName,
            manufacturingDate: manufacturingDate,
            serialNumber: serialNumber,
            hardwareMajorVersion: hwMajor,
            softwareMajorVersion: swMajor,
            inferredVariant: inferredVariant
        )
    }

    private static func parseLeadingMajorVersion(_ version: String) -> Int? {
        var digits = ""
        for ch in version {
            if ch.isNumber {
                digits.append(ch)
            } else {
                break
            }
        }
        guard !digits.isEmpty else { return nil }
        return Int(digits)
    }

    private static func decodeTemp(_ bytes: [UInt8], offset: Int) -> Double? {
        let rawU16 = u16LE(bytes, offset: offset)
        let rawI16 = Int16(bitPattern: rawU16)
        guard rawI16 != Int16.min, rawI16 != Int16.max else { return nil }
        let tempC = Double(rawI16) * 0.1
        guard tempC.isFinite, tempC >= -50.0, tempC <= 150.0 else { return nil }
        return tempC
    }

    private static func decodeBoolFlag(_ byte: UInt8) -> Bool? {
        switch byte {
        case 0: return false
        case 1: return true
        default: return nil
        }
    }

    private static func decodeBoolFlag32(_ raw: UInt32) -> Bool? {
        switch raw {
        case 0: return false
        case 1: return true
        default: return nil
        }
    }

    private static func extractASCII(_ bytes: [UInt8]) -> String {
        var chars: [Character] = []
        for byte in bytes {
            if byte == 0x00 {
                break
            }
            if (0x20...0x7E).contains(byte) {
                chars.append(Character(UnicodeScalar(byte)))
            }
        }
        return String(chars).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func u16LE(_ bytes: [UInt8], offset: Int) -> UInt16 {
        UInt16(bytes[offset]) | (UInt16(bytes[offset + 1]) << 8)
    }

    private static func i16LE(_ bytes: [UInt8], offset: Int) -> Int16 {
        Int16(bitPattern: u16LE(bytes, offset: offset))
    }

    private static func u32LE(_ bytes: [UInt8], offset: Int) -> UInt32 {
        UInt32(bytes[offset])
            | (UInt32(bytes[offset + 1]) << 8)
            | (UInt32(bytes[offset + 2]) << 16)
            | (UInt32(bytes[offset + 3]) << 24)
    }

    private static func i32LE(_ bytes: [UInt8], offset: Int) -> Int32 {
        Int32(bitPattern: u32LE(bytes, offset: offset))
    }
}

/// Bounded `[UInt8]`-backed JK02 300-byte BLE MTU frame accumulator.
/// Handles 20-byte MTU splits, split preambles, leading/mid-stream garbage resync on `55 AA EB 90`,
/// trailing bytes past 300B, and non-zero `Data` slices.
public struct JKBMSFrameAccumulator: Sendable {
    private var buffer: [UInt8] = []
    public private(set) var validFrames: Int = 0
    public private(set) var checksumErrors: Int = 0
    private let maxBufferSize = 1024

    public init() {}

    public mutating func reset() {
        buffer.removeAll(keepingCapacity: true)
    }

    public mutating func feed(_ chunk: Data) -> [Data] {
        let incoming = [UInt8](chunk)
        guard !incoming.isEmpty else { return [] }
        buffer.append(contentsOf: incoming)
        if buffer.count > maxBufferSize {
            buffer.removeFirst(buffer.count - maxBufferSize)
        }

        var frames: [Data] = []
        while buffer.count >= 4 {
            guard let preambleIdx = findPreambleIndex(in: buffer) else {
                retainTrailingPartialPreamble()
                break
            }
            if preambleIdx > 0 {
                buffer.removeFirst(preambleIdx)
            }
            guard buffer.count >= JKBMSProtocol.responseFrameLength else {
                break
            }

            let candidate = Array(buffer[0..<JKBMSProtocol.responseFrameLength])
            if JKBMSProtocol.verifyResponseChecksum(candidate) {
                buffer.removeFirst(JKBMSProtocol.responseFrameLength)
                validFrames += 1
                frames.append(Data(candidate))
            } else {
                checksumErrors += 1
                // Advance past the 4-byte false/corrupted preamble to allow immediate resync on nested preambles.
                buffer.removeFirst(1)
            }
        }
        return frames
    }

    private func findPreambleIndex(in buf: [UInt8]) -> Int? {
        guard buf.count >= 4 else { return nil }
        for idx in 0...(buf.count - 4) {
            if buf[idx] == JKBMSProtocol.responsePreamble[0]
                && buf[idx + 1] == JKBMSProtocol.responsePreamble[1]
                && buf[idx + 2] == JKBMSProtocol.responsePreamble[2]
                && buf[idx + 3] == JKBMSProtocol.responsePreamble[3] {
                return idx
            }
        }
        return nil
    }

    private mutating func retainTrailingPartialPreamble() {
        // Keep up to 3 trailing bytes if they match a prefix of [0x55, 0xAA, 0xEB, 0x90].
        let preamble = JKBMSProtocol.responsePreamble
        for keepCount in stride(from: min(3, buffer.count), through: 1, by: -1) {
            let tail = Array(buffer[(buffer.count - keepCount)..<buffer.count])
            if tail == Array(preamble[0..<keepCount]) {
                buffer = tail
                return
            }
        }
        buffer.removeAll(keepingCapacity: true)
    }
}

/// Fail-closed outbound command guard policy for `PluginBatteryJKBMS`.
/// Allows ONLY exact 20-byte `AA 55 90 EB` `0x96`/`0x97` read requests with `len=0`, zero value/padding,
/// and valid `sum8` under `BLELinkPermission.readOnlyTelemetry`.
/// Strictly rejects all MOSFET/balancer/setting writes and malformed frames under ALL permission levels.
public struct JKBMSCommandGuardPolicy: CommandGuardPolicy, Equatable, Sendable {
    public let policyID: String = "guard.battery.jk_bms"

    public init() {}

    public func validateOutbound(_ frame: Data, permission: BLELinkPermission) -> CommandValidationResult {
        guard permission == .readOnlyTelemetry else {
            return .rejected(reason: "JK BMS commands are permitted only under readOnlyTelemetry")
        }

        let bytes = [UInt8](frame)
        guard bytes.count == JKBMSProtocol.requestFrameLength else {
            return .rejected(reason: "JK BMS request must be exactly 20 bytes (got \(bytes.count)B)")
        }
        guard bytes[0] == JKBMSProtocol.requestPreamble[0],
              bytes[1] == JKBMSProtocol.requestPreamble[1],
              bytes[2] == JKBMSProtocol.requestPreamble[2],
              bytes[3] == JKBMSProtocol.requestPreamble[3] else {
            return .rejected(reason: "Missing JK BMS AA 55 90 EB request preamble")
        }
        guard JKBMSReadOnlyCommand(rawValue: bytes[4]) != nil else {
            return .rejected(reason: String(format: "Blocked non-read-only JK BMS command 0x%02X", bytes[4]))
        }
        guard bytes[5] == 0x00 else {
            return .rejected(reason: String(format: "Blocked JK BMS request with non-zero length byte 0x%02X", bytes[5]))
        }
        for idx in 6..<19 {
            if bytes[idx] != 0x00 {
                return .rejected(reason: "Blocked JK BMS request with non-zero payload/padding")
            }
        }
        let expectedSum = JKBMSProtocol.computeSum8(Array(bytes[0..<19]))
        guard bytes[19] == expectedSum else {
            return .rejected(reason: "Invalid JK BMS request sum8 checksum")
        }
        return .allowed
    }
}
