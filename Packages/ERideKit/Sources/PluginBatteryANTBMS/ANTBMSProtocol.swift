// SPDX-License-Identifier: GPL-3.0-or-later
// Clean-room ANT Smart BMS (`7E A1` CRC-16/MODBUS LE + legacy `AA 55 AA FF` 140B BE)
// BLE wire codec, MTU accumulator, and fail-closed command guard.
// Derived strictly from publicly documented wire specifications (`syssi/esphome-ant-bms`, GPL-3.0).

import ERideDomain
import Foundation

/// Decoded live battery status reading from either `7E A1` (`0x11`) or legacy `AA 55 AA FF` frames.
///
/// Polarity Convention:
/// - `rawCurrentAmps` / `rawReportedPowerWatts`: ANT BMS wire polarity (`+` = charging, `-` = discharging).
/// - `dischargeCurrentAmps` / `dischargePowerWatts`: ERideKit `TelemetryObservation` polarity
///   (`+` = discharging/propulsion, `-` = charging/regen), inverted if `invertCurrentPolarity` is enabled.
public struct ANTBMSStatusReading: Equatable, Sendable {
    public var protocolVariant: ANTBMSProtocolVariant
    public var cellCount: Int
    public var cellVoltagesVolts: [Double]
    public var temperatureSensorsC: [Double?]
    public var mosfetTempC: Double?
    public var balancerTempC: Double?
    public var packVoltageVolts: Double?
    public var rawCurrentAmps: Double?
    public var dischargeCurrentAmps: Double?
    public var dischargePowerWatts: Double?
    public var rawReportedPowerWatts: Double?
    public var socPercent: Double?
    public var sohPercent: Double?
    public var chargeMOSFETStatus: UInt8?
    public var dischargeMOSFETStatus: UInt8?
    public var balanceStatus: UInt8?
    public var totalCapacityAh: Double?
    public var remainingCapacityAh: Double?
    public var cycleCapacityAh: Double?
    public var runtimeSeconds: UInt32?
    public var balancedCellMask: UInt32?
    public var maxCellVoltageVolts: Double?
    public var maxCellIndex: Int?
    public var minCellVoltageVolts: Double?
    public var minCellIndex: Int?
    public var deltaCellVoltageVolts: Double?
    public var averageCellVoltageVolts: Double?
    public var rawHex: String

    public init(
        protocolVariant: ANTBMSProtocolVariant, cellCount: Int = 0, cellVoltagesVolts: [Double] = [],
        temperatureSensorsC: [Double?] = [], mosfetTempC: Double? = nil, balancerTempC: Double? = nil,
        packVoltageVolts: Double? = nil, rawCurrentAmps: Double? = nil, dischargeCurrentAmps: Double? = nil,
        dischargePowerWatts: Double? = nil, rawReportedPowerWatts: Double? = nil, socPercent: Double? = nil,
        sohPercent: Double? = nil, chargeMOSFETStatus: UInt8? = nil, dischargeMOSFETStatus: UInt8? = nil,
        balanceStatus: UInt8? = nil, totalCapacityAh: Double? = nil, remainingCapacityAh: Double? = nil,
        cycleCapacityAh: Double? = nil, runtimeSeconds: UInt32? = nil, balancedCellMask: UInt32? = nil,
        maxCellVoltageVolts: Double? = nil, maxCellIndex: Int? = nil, minCellVoltageVolts: Double? = nil,
        minCellIndex: Int? = nil, deltaCellVoltageVolts: Double? = nil, averageCellVoltageVolts: Double? = nil,
        rawHex: String = ""
    ) {
        self.protocolVariant = protocolVariant
        self.cellCount = cellCount; self.cellVoltagesVolts = cellVoltagesVolts; self.temperatureSensorsC = temperatureSensorsC
        self.mosfetTempC = mosfetTempC; self.balancerTempC = balancerTempC; self.packVoltageVolts = packVoltageVolts
        self.rawCurrentAmps = rawCurrentAmps; self.dischargeCurrentAmps = dischargeCurrentAmps
        self.dischargePowerWatts = dischargePowerWatts; self.rawReportedPowerWatts = rawReportedPowerWatts
        self.socPercent = socPercent; self.sohPercent = sohPercent
        self.chargeMOSFETStatus = chargeMOSFETStatus; self.dischargeMOSFETStatus = dischargeMOSFETStatus; self.balanceStatus = balanceStatus
        self.totalCapacityAh = totalCapacityAh; self.remainingCapacityAh = remainingCapacityAh; self.cycleCapacityAh = cycleCapacityAh
        self.runtimeSeconds = runtimeSeconds; self.balancedCellMask = balancedCellMask
        self.maxCellVoltageVolts = maxCellVoltageVolts; self.maxCellIndex = maxCellIndex
        self.minCellVoltageVolts = minCellVoltageVolts; self.minCellIndex = minCellIndex
        self.deltaCellVoltageVolts = deltaCellVoltageVolts; self.averageCellVoltageVolts = averageCellVoltageVolts
        self.rawHex = rawHex
    }
}

/// Decoded `7E A1` `0x12` device info metadata (`address == 0x026C`).
public struct ANTBMSDeviceInfoReading: Equatable, Sendable {
    public var address: UInt16
    public var deviceModel: String
    public var softwareVersion: String
    public var rawHex: String

    public init(address: UInt16 = 0x026C, deviceModel: String = "", softwareVersion: String = "", rawHex: String = "") {
        self.address = address; self.deviceModel = deviceModel; self.softwareVersion = softwareVersion; self.rawHex = rawHex
    }
}

/// Decoded `7E A1` `0x12` register readback for addresses other than `0x026C`.
public struct ANTBMSSettingsReading: Equatable, Sendable {
    public var address: UInt16
    public var payloadBytes: [UInt8]
    public var rawHex: String

    public init(address: UInt16, payloadBytes: [UInt8] = [], rawHex: String = "") {
        self.address = address; self.payloadBytes = payloadBytes; self.rawHex = rawHex
    }
}

/// Decoded ANT BMS wire frame.
public enum ANTBMSDecodedFrame: Equatable, Sendable {
    case status(ANTBMSStatusReading)
    case deviceInfo(ANTBMSDeviceInfoReading)
    case settings(ANTBMSSettingsReading)
    case unknown(functionCode: UInt8)
}

/// Pure `[UInt8]`-backed ANT BMS wire protocol codec and checksum helpers.
public enum ANTBMSProtocol {
    public static let serviceUUIDString = "0000FFE0-0000-1000-8000-00805F9B34FB"
    public static let ffe1UUIDString = "0000FFE1-0000-1000-8000-00805F9B34FB"
    public static let ffe2UUIDString = "0000FFE2-0000-1000-8000-00805F9B34FB"
    public static let ffe4UUIDString = "0000FFE4-0000-1000-8000-00805F9B34FB"

    public static let excludedNordicNUSServiceUUID = "6E400001-B5A3-F393-E0A9-E50E24DCCA9E"
    public static let excludedNinebotNUSServiceUUID = "6E400001-0000-0000-006E-696E65626F74"

    public static let newPreamble: [UInt8] = [0x7E, 0xA1]
    public static let newTrailer: [UInt8] = [0xAA, 0x55]
    public static let legacyPreamble: [UInt8] = [0xAA, 0x55, 0xAA, 0xFF]
    public static let legacyFrameLength = 140
    public static let newRequestLength = 10

    /// `7E A1 01 00 00 BE 18 55 AA 55` (`0x01` live status read request).
    public static let query7EA1Status = Data([0x7E, 0xA1, 0x01, 0x00, 0x00, 0xBE, 0x18, 0x55, 0xAA, 0x55])

    /// `7E A1 02 6C 02 20 58 C4 AA 55` (`0x02` device model/version read request at `0x026C`, length `0x20`).
    public static let query7EA1DeviceInfo = build7EA1ReadRequest(address: 0x026C, length: 0x20)

    /// `DB DB 00 00 00 00` (legacy 140-byte status request).
    public static let queryLegacyStatus = Data([0xDB, 0xDB, 0x00, 0x00, 0x00, 0x00])

    public static func build7EA1ReadRequest(address: UInt16, length: UInt8) -> Data {
        let addrLo = UInt8(address & 0xFF)
        let addrHi = UInt8(address >> 8)
        let body: [UInt8] = [0xA1, 0x02, addrLo, addrHi, length]
        let crc = crc16Modbus(body)
        return Data([
            0x7E,
            0xA1, 0x02, addrLo, addrHi, length,
            UInt8(crc & 0xFF), UInt8(crc >> 8),
            0xAA, 0x55
        ])
    }

    /// CRC-16/MODBUS (`init = 0xFFFF`, reflected polynomial `0xA001`).
    public static func crc16Modbus(_ bytes: [UInt8]) -> UInt16 {
        var crc: UInt16 = 0xFFFF
        for byte in bytes {
            crc ^= UInt16(byte)
            for _ in 0..<8 {
                if (crc & 0x0001) != 0 {
                    crc = (crc >> 1) ^ 0xA001
                } else {
                    crc >>= 1
                }
            }
        }
        return crc
    }

    public static func computeSum16(_ bytes: [UInt8]) -> UInt16 {
        var sum: UInt32 = 0
        for byte in bytes {
            sum = (sum + UInt32(byte)) & 0xFFFF
        }
        return UInt16(sum)
    }

    public static func verify7EA1Request(_ data: Data) -> Bool {
        verify7EA1Request([UInt8](data))
    }

    public static func verify7EA1Request(_ bytes: [UInt8]) -> Bool {
        guard bytes.count == newRequestLength,
              bytes[0] == 0x7E, bytes[1] == 0xA1,
              bytes[8] == 0xAA, bytes[9] == 0x55 else {
            return false
        }
        let calc = crc16Modbus(Array(bytes[1..<6]))
        let got = u16LE(bytes, offset: 6)
        return calc == got
    }

    public static func verify7EA1Response(_ data: Data) -> Bool {
        verify7EA1Response([UInt8](data))
    }

    public static func verify7EA1Response(_ bytes: [UInt8]) -> Bool {
        guard bytes.count >= 10,
              bytes[0] == 0x7E, bytes[1] == 0xA1 else {
            return false
        }
        let dataLen = Int(bytes[5])
        let expectedLen = 6 + dataLen + 4
        guard bytes.count == expectedLen else {
            return false
        }
        guard bytes[expectedLen - 2] == 0xAA,
              bytes[expectedLen - 1] == 0x55 else {
            return false
        }
        let calc = crc16Modbus(Array(bytes[1..<(expectedLen - 4)]))
        let got = u16LE(bytes, offset: expectedLen - 4)
        return calc == got
    }

    public static func verifyLegacyResponse(_ data: Data) -> Bool {
        verifyLegacyResponse([UInt8](data))
    }

    public static func verifyLegacyResponse(_ bytes: [UInt8]) -> Bool {
        guard bytes.count == legacyFrameLength,
              bytes[0] == 0xAA, bytes[1] == 0x55,
              bytes[2] == 0xAA, bytes[3] == 0xFF else {
            return false
        }
        let calc = computeSum16(Array(bytes[4..<138]))
        let got = u16BE(bytes, offset: 138)
        return calc == got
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

    public static func parseFrame(
        _ data: Data,
        variant: ANTBMSProtocolVariant = .auto,
        invertCurrentPolarity: Bool = false
    ) -> ANTBMSDecodedFrame? {
        let bytes = [UInt8](data)
        guard bytes.count >= 10 else { return nil }

        if bytes[0] == 0x7E && bytes[1] == 0xA1 {
            guard variant == .auto || variant == .new7EA1 else { return nil }
            guard verify7EA1Response(bytes) else { return nil }
            let functionCode = bytes[2]
            switch functionCode {
            case 0x11:
                guard let status = decode7EA1Status(bytes, invertCurrentPolarity: invertCurrentPolarity) else {
                    return nil
                }
                return .status(status)
            case 0x12:
                return decode7EA1InfoOrSettings(bytes)
            default:
                return .unknown(functionCode: functionCode)
            }
        }

        if bytes.count == legacyFrameLength,
           bytes[0] == 0xAA, bytes[1] == 0x55, bytes[2] == 0xAA, bytes[3] == 0xFF {
            guard variant == .auto || variant == .legacyAA55 else { return nil }
            guard verifyLegacyResponse(bytes) else { return nil }
            guard let status = decodeLegacyStatus(bytes, invertCurrentPolarity: invertCurrentPolarity) else {
                return nil
            }
            return .status(status)
        }

        return nil
    }

    private static func decode7EA1Status(
        _ bytes: [UInt8],
        invertCurrentPolarity: Bool
    ) -> ANTBMSStatusReading? {
        let payloadEnd = bytes.count - 4
        guard payloadEnd >= 50 else { return nil }

        let tempCount = Int(bytes[8])
        let cellCount = Int(bytes[9])
        guard (1...32).contains(cellCount), tempCount <= 16 else {
            return nil
        }

        let cellOffset = 34
        let tempOffset = cellOffset + cellCount * 2
        let tailOffset = tempOffset + tempCount * 2
        // Minimum required bytes up to balancer/MOSFET/voltage/current/SOC/SOH + MOSFET statuses (tailOffset + 15)
        guard payloadEnd >= tailOffset + 15 else {
            return nil
        }

        var cellVoltages: [Double] = []
        cellVoltages.reserveCapacity(cellCount)
        var computedMinMv: Int?
        var computedMaxMv: Int?
        for i in 0..<cellCount {
            let mv = Int(u16LE(bytes, offset: cellOffset + i * 2))
            guard (500...5500).contains(mv) else { continue }
            let v = Double(mv) * 0.001
            guard v.isFinite else { continue }
            cellVoltages.append(v)
            if let curMin = computedMinMv {
                if mv < curMin { computedMinMv = mv }
            } else {
                computedMinMv = mv
            }
            if let curMax = computedMaxMv {
                if mv > curMax { computedMaxMv = mv }
            } else {
                computedMaxMv = mv
            }
        }

        var sensorTemps: [Double?] = []
        sensorTemps.reserveCapacity(tempCount)
        for i in 0..<tempCount {
            sensorTemps.append(decodeTemp1C(i16LE(bytes, offset: tempOffset + i * 2)))
        }

        let mosfetTempC = decodeTemp1C(i16LE(bytes, offset: tailOffset))
        let balancerTempC = decodeTemp1C(i16LE(bytes, offset: tailOffset + 2))

        let rawPackV = u16LE(bytes, offset: tailOffset + 4)
        let packCandidate = Double(rawPackV) * 0.01
        let packVoltageVolts: Double? = (rawPackV != 0xFFFF
            && packCandidate.isFinite
            && (0.5...200.0).contains(packCandidate)) ? packCandidate : nil

        let rawCurrentI16 = i16LE(bytes, offset: tailOffset + 6)
        let currentCandidate = Double(rawCurrentI16) * 0.1
        let rawCurrentAmps: Double? = (rawCurrentI16 != Int16.min
            && rawCurrentI16 != Int16.max
            && currentCandidate.isFinite
            && abs(currentCandidate) <= 1000.0) ? currentCandidate : nil

        let dischargeCurrentAmps = applyPolarity(rawCurrentAmps, invertPolarity: invertCurrentPolarity)
        let dischargePowerWatts = computeDischargePower(packVoltageVolts: packVoltageVolts, dischargeCurrentAmps: dischargeCurrentAmps)

        let rawSOC = u16LE(bytes, offset: tailOffset + 8)
        let socPercent: Double? = rawSOC <= 100 ? Double(rawSOC) : nil

        let rawSOH = u16LE(bytes, offset: tailOffset + 10)
        let sohPercent: Double? = rawSOH <= 100 ? Double(rawSOH) : nil

        let chgMOS = bytes[tailOffset + 12]
        let dsgMOS = bytes[tailOffset + 13]
        let balStatus = bytes[tailOffset + 14]

        let totalCapacityAh: Double? = payloadEnd >= tailOffset + 20
            ? sanitizeCapacityAh(u32LE(bytes, offset: tailOffset + 16), scale: 1e-6)
            : nil
        let remainingCapacityAh: Double? = payloadEnd >= tailOffset + 24
            ? sanitizeCapacityAh(u32LE(bytes, offset: tailOffset + 20), scale: 1e-6)
            : nil
        let cycleCapacityAh: Double? = payloadEnd >= tailOffset + 28
            ? sanitizeCapacityAh(u32LE(bytes, offset: tailOffset + 24), scale: 0.001)
            : nil

        let rawReportedPowerWatts: Double?
        if payloadEnd >= tailOffset + 32 {
            let rawP = i32LE(bytes, offset: tailOffset + 28)
            rawReportedPowerWatts = (rawP != Int32.min && rawP != Int32.max && abs(Double(rawP)) <= 200_000.0)
                ? Double(rawP)
                : nil
        } else {
            rawReportedPowerWatts = nil
        }

        let runtimeSeconds: UInt32? = payloadEnd >= tailOffset + 36
            ? u32LE(bytes, offset: tailOffset + 32)
            : nil
        let balancedCellMask: UInt32? = payloadEnd >= tailOffset + 40
            ? u32LE(bytes, offset: tailOffset + 36)
            : nil

        let maxCellVoltageVolts: Double?
        if payloadEnd >= tailOffset + 42 {
            maxCellVoltageVolts = sanitizeCellVolts(u16LE(bytes, offset: tailOffset + 40)) ?? computedMaxMv.map { Double($0) * 0.001 }
        } else {
            maxCellVoltageVolts = computedMaxMv.map { Double($0) * 0.001 }
        }

        let maxCellIndex: Int?
        if payloadEnd >= tailOffset + 44 {
            let idx = Int(u16LE(bytes, offset: tailOffset + 42))
            maxCellIndex = (1...cellCount).contains(idx) ? idx : nil
        } else {
            maxCellIndex = nil
        }

        let minCellVoltageVolts: Double?
        if payloadEnd >= tailOffset + 46 {
            minCellVoltageVolts = sanitizeCellVolts(u16LE(bytes, offset: tailOffset + 44)) ?? computedMinMv.map { Double($0) * 0.001 }
        } else {
            minCellVoltageVolts = computedMinMv.map { Double($0) * 0.001 }
        }

        let minCellIndex: Int?
        if payloadEnd >= tailOffset + 48 {
            let idx = Int(u16LE(bytes, offset: tailOffset + 46))
            minCellIndex = (1...cellCount).contains(idx) ? idx : nil
        } else {
            minCellIndex = nil
        }

        let deltaCellVoltageVolts: Double?
        if payloadEnd >= tailOffset + 50 {
            let d = Int(u16LE(bytes, offset: tailOffset + 48))
            deltaCellVoltageVolts = d <= 5000 ? Double(d) * 0.001 : nil
        } else if let lo = minCellVoltageVolts, let hi = maxCellVoltageVolts, hi >= lo {
            deltaCellVoltageVolts = hi - lo
        } else {
            deltaCellVoltageVolts = nil
        }

        let averageCellVoltageVolts: Double?
        if payloadEnd >= tailOffset + 52 {
            averageCellVoltageVolts = sanitizeCellVolts(u16LE(bytes, offset: tailOffset + 50)) ?? meanCellVolts(cellVoltages)
        } else {
            averageCellVoltageVolts = meanCellVolts(cellVoltages)
        }

        return ANTBMSStatusReading(
            protocolVariant: .new7EA1,
            cellCount: cellCount,
            cellVoltagesVolts: cellVoltages,
            temperatureSensorsC: sensorTemps,
            mosfetTempC: mosfetTempC,
            balancerTempC: balancerTempC,
            packVoltageVolts: packVoltageVolts,
            rawCurrentAmps: rawCurrentAmps,
            dischargeCurrentAmps: dischargeCurrentAmps,
            dischargePowerWatts: dischargePowerWatts,
            rawReportedPowerWatts: rawReportedPowerWatts,
            socPercent: socPercent,
            sohPercent: sohPercent,
            chargeMOSFETStatus: chgMOS,
            dischargeMOSFETStatus: dsgMOS,
            balanceStatus: balStatus,
            totalCapacityAh: totalCapacityAh,
            remainingCapacityAh: remainingCapacityAh,
            cycleCapacityAh: cycleCapacityAh,
            runtimeSeconds: runtimeSeconds,
            balancedCellMask: balancedCellMask,
            maxCellVoltageVolts: maxCellVoltageVolts,
            maxCellIndex: maxCellIndex,
            minCellVoltageVolts: minCellVoltageVolts,
            minCellIndex: minCellIndex,
            deltaCellVoltageVolts: deltaCellVoltageVolts,
            averageCellVoltageVolts: averageCellVoltageVolts,
            rawHex: bytes.map { String(format: "%02X", $0) }.joined(separator: " ")
        )
    }

    private static func decode7EA1InfoOrSettings(_ bytes: [UInt8]) -> ANTBMSDecodedFrame {
        let addr = u16LE(bytes, offset: 3)
        let payloadEnd = bytes.count - 4
        let rawHex = bytes.map { String(format: "%02X", $0) }.joined(separator: " ")
        if addr == 0x026C, payloadEnd >= 38 {
            let model = extractASCII(Array(bytes[6..<22]))
            let sw = extractASCII(Array(bytes[22..<38]))
            return .deviceInfo(
                ANTBMSDeviceInfoReading(
                    address: addr,
                    deviceModel: model,
                    softwareVersion: sw,
                    rawHex: rawHex
                )
            )
        }
        let payload = payloadEnd > 6 ? Array(bytes[6..<payloadEnd]) : []
        return .settings(
            ANTBMSSettingsReading(
                address: addr,
                payloadBytes: payload,
                rawHex: rawHex
            )
        )
    }

    private static func decodeLegacyStatus(
        _ bytes: [UInt8],
        invertCurrentPolarity: Bool
    ) -> ANTBMSStatusReading? {
        guard bytes.count == legacyFrameLength else { return nil }

        let declaredCount = Int(bytes[123])
        guard declaredCount <= 32 else { return nil }

        var cellVoltages: [Double] = []
        var computedMinMv: Int?
        var computedMaxMv: Int?
        let scanCount = declaredCount > 0 ? declaredCount : 32
        cellVoltages.reserveCapacity(scanCount)

        for i in 0..<scanCount {
            let mv = Int(u16BE(bytes, offset: 6 + i * 2))
            guard (500...5500).contains(mv) else { continue }
            let v = Double(mv) * 0.001
            guard v.isFinite else { continue }
            cellVoltages.append(v)
            if let curMin = computedMinMv {
                if mv < curMin { computedMinMv = mv }
            } else {
                computedMinMv = mv
            }
            if let curMax = computedMaxMv {
                if mv > curMax { computedMaxMv = mv }
            } else {
                computedMaxMv = mv
            }
        }

        let effectiveCellCount = declaredCount > 0 ? declaredCount : cellVoltages.count

        let rawPackV = u16BE(bytes, offset: 4)
        let packCandidate = Double(rawPackV) * 0.1
        let packVoltageVolts: Double? = (rawPackV != 0xFFFF
            && packCandidate.isFinite
            && (0.5...200.0).contains(packCandidate)) ? packCandidate : nil

        let rawCurrentI32 = i32BE(bytes, offset: 70)
        let currentCandidate = Double(rawCurrentI32) * 0.1
        let rawCurrentAmps: Double? = (rawCurrentI32 != Int32.min
            && rawCurrentI32 != Int32.max
            && currentCandidate.isFinite
            && abs(currentCandidate) <= 1000.0) ? currentCandidate : nil

        let dischargeCurrentAmps = applyPolarity(rawCurrentAmps, invertPolarity: invertCurrentPolarity)
        let dischargePowerWatts = computeDischargePower(packVoltageVolts: packVoltageVolts, dischargeCurrentAmps: dischargeCurrentAmps)

        let rawSOC = bytes[74]
        let socPercent: Double? = rawSOC <= 100 ? Double(rawSOC) : nil

        let totalCapacityAh = sanitizeCapacityAh(u32BE(bytes, offset: 75), scale: 1e-6)
        let remainingCapacityAh = sanitizeCapacityAh(u32BE(bytes, offset: 79), scale: 1e-6)
        let cycleCapacityAh = sanitizeCapacityAh(u32BE(bytes, offset: 83), scale: 1e-6)
        let runtimeSeconds = u32BE(bytes, offset: 87)

        let mosfetTempC = decodeTemp1C(i16BE(bytes, offset: 91))
        let balancerTempC = decodeTemp1C(i16BE(bytes, offset: 93))
        let extTemps: [Double?] = [
            decodeTemp1C(i16BE(bytes, offset: 95)),
            decodeTemp1C(i16BE(bytes, offset: 97)),
            decodeTemp1C(i16BE(bytes, offset: 99)),
            decodeTemp1C(i16BE(bytes, offset: 101))
        ]

        let chgMOS = bytes[103]
        let dsgMOS = bytes[104]
        let balStatus = bytes[105]

        let rawPwr = i32BE(bytes, offset: 111)
        let rawReportedPowerWatts: Double? = (rawPwr != Int32.min && rawPwr != Int32.max && abs(Double(rawPwr)) <= 200_000.0)
            ? Double(rawPwr)
            : nil

        let rawMaxIdx = Int(bytes[115])
        let maxCellIndex: Int? = (effectiveCellCount > 0 && (1...effectiveCellCount).contains(rawMaxIdx)) ? rawMaxIdx : nil
        let maxCellVoltageVolts = sanitizeCellVolts(u16BE(bytes, offset: 116)) ?? computedMaxMv.map { Double($0) * 0.001 }

        let rawMinIdx = Int(bytes[118])
        let minCellIndex: Int? = (effectiveCellCount > 0 && (1...effectiveCellCount).contains(rawMinIdx)) ? rawMinIdx : nil
        let minCellVoltageVolts = sanitizeCellVolts(u16BE(bytes, offset: 119)) ?? computedMinMv.map { Double($0) * 0.001 }

        let deltaCellVoltageVolts: Double?
        if let lo = minCellVoltageVolts, let hi = maxCellVoltageVolts, hi >= lo {
            deltaCellVoltageVolts = hi - lo
        } else {
            deltaCellVoltageVolts = nil
        }

        let averageCellVoltageVolts = sanitizeCellVolts(u16BE(bytes, offset: 121)) ?? meanCellVolts(cellVoltages)

        return ANTBMSStatusReading(
            protocolVariant: .legacyAA55,
            cellCount: effectiveCellCount,
            cellVoltagesVolts: cellVoltages,
            temperatureSensorsC: extTemps,
            mosfetTempC: mosfetTempC,
            balancerTempC: balancerTempC,
            packVoltageVolts: packVoltageVolts,
            rawCurrentAmps: rawCurrentAmps,
            dischargeCurrentAmps: dischargeCurrentAmps,
            dischargePowerWatts: dischargePowerWatts,
            rawReportedPowerWatts: rawReportedPowerWatts,
            socPercent: socPercent,
            sohPercent: nil,
            chargeMOSFETStatus: chgMOS,
            dischargeMOSFETStatus: dsgMOS,
            balanceStatus: balStatus,
            totalCapacityAh: totalCapacityAh,
            remainingCapacityAh: remainingCapacityAh,
            cycleCapacityAh: cycleCapacityAh,
            runtimeSeconds: runtimeSeconds,
            balancedCellMask: nil,
            maxCellVoltageVolts: maxCellVoltageVolts,
            maxCellIndex: maxCellIndex,
            minCellVoltageVolts: minCellVoltageVolts,
            minCellIndex: minCellIndex,
            deltaCellVoltageVolts: deltaCellVoltageVolts,
            averageCellVoltageVolts: averageCellVoltageVolts,
            rawHex: bytes.map { String(format: "%02X", $0) }.joined(separator: " ")
        )
    }

    private static func applyPolarity(_ rawAmps: Double?, invertPolarity: Bool) -> Double? {
        guard let rawAmps else { return nil }
        if rawAmps == 0.0 { return 0.0 }
        return invertPolarity ? rawAmps : -rawAmps
    }

    private static func computeDischargePower(packVoltageVolts: Double?, dischargeCurrentAmps: Double?) -> Double? {
        guard let v = packVoltageVolts, let i = dischargeCurrentAmps else { return nil }
        let p = v * i
        guard p.isFinite else { return nil }
        return p == 0.0 ? 0.0 : p
    }

    private static func decodeTemp1C(_ rawI16: Int16) -> Double? {
        guard rawI16 != Int16.min, rawI16 != Int16.max, rawI16 != -40 else {
            return nil
        }
        let c = Double(rawI16)
        guard c.isFinite, c > -40.0, c <= 150.0 else {
            return nil
        }
        return c == 0.0 ? 0.0 : c
    }

    private static func sanitizeCellVolts(_ mv: UInt16) -> Double? {
        guard (500...5500).contains(mv) else { return nil }
        return Double(mv) * 0.001
    }

    private static func sanitizeCapacityAh(_ raw: UInt32, scale: Double) -> Double? {
        guard raw != 0xFFFF_FFFF else { return nil }
        let ah = Double(raw) * scale
        guard ah.isFinite, ah >= 0.0, ah <= 10_000.0 else { return nil }
        return ah
    }

    private static func meanCellVolts(_ cells: [Double]) -> Double? {
        guard !cells.isEmpty else { return nil }
        let mean = cells.reduce(0.0, +) / Double(cells.count)
        return mean.isFinite ? mean : nil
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

    public static func u16LE(_ bytes: [UInt8], offset: Int) -> UInt16 {
        UInt16(bytes[offset]) | (UInt16(bytes[offset + 1]) << 8)
    }

    public static func i16LE(_ bytes: [UInt8], offset: Int) -> Int16 { Int16(bitPattern: u16LE(bytes, offset: offset)) }

    public static func u32LE(_ bytes: [UInt8], offset: Int) -> UInt32 {
        UInt32(bytes[offset]) | (UInt32(bytes[offset + 1]) << 8) | (UInt32(bytes[offset + 2]) << 16) | (UInt32(bytes[offset + 3]) << 24)
    }

    public static func i32LE(_ bytes: [UInt8], offset: Int) -> Int32 { Int32(bitPattern: u32LE(bytes, offset: offset)) }

    public static func u16BE(_ bytes: [UInt8], offset: Int) -> UInt16 {
        (UInt16(bytes[offset]) << 8) | UInt16(bytes[offset + 1])
    }

    public static func i16BE(_ bytes: [UInt8], offset: Int) -> Int16 { Int16(bitPattern: u16BE(bytes, offset: offset)) }

    public static func u32BE(_ bytes: [UInt8], offset: Int) -> UInt32 {
        (UInt32(bytes[offset]) << 24) | (UInt32(bytes[offset + 1]) << 16) | (UInt32(bytes[offset + 2]) << 8) | UInt32(bytes[offset + 3])
    }

    public static func i32BE(_ bytes: [UInt8], offset: Int) -> Int32 { Int32(bitPattern: u32BE(bytes, offset: offset)) }
}

/// Bounded `[UInt8]`-backed dual-protocol ANT BMS BLE MTU frame accumulator.
/// Reassembles 20-byte MTU chunks for both `7E A1 ... AA 55` and `AA 55 AA FF` (140B),
/// retains trailing partial preambles across chunk boundaries, and resyncs 1 byte on bad CRC/checksum.
public struct ANTBMSFrameAccumulator: Sendable {
    private enum PreambleMatch {
        case new7EA1(index: Int)
        case legacyAA55(index: Int)

        var index: Int {
            switch self {
            case .new7EA1(let index), .legacyAA55(let index):
                return index
            }
        }
    }

    private var buffer: [UInt8] = []
    public private(set) var validFrames: Int = 0
    public private(set) var checksumErrors: Int = 0
    private let maxBufferSize = 1024

    public init() {}

    public mutating func reset() {
        buffer.removeAll(keepingCapacity: true)
    }

    public mutating func feed(_ chunk: Data, variant: ANTBMSProtocolVariant = .auto) -> [Data] {
        let incoming = [UInt8](chunk)
        guard !incoming.isEmpty else { return [] }
        buffer.append(contentsOf: incoming)
        if buffer.count > maxBufferSize {
            buffer.removeFirst(buffer.count - maxBufferSize)
        }

        var frames: [Data] = []
        while !buffer.isEmpty {
            guard let match = findEarliestPreamble(in: buffer, variant: variant) else {
                retainTrailingPartialPreamble(variant: variant)
                break
            }
            if match.index > 0 {
                buffer.removeFirst(match.index)
            }

            switch match {
            case .new7EA1:
                guard buffer.count >= 6 else {
                    return frames
                }
                // Detect echoed 10-byte read requests (`0x01`/`0x02`) so they do not stall stream parsing.
                if buffer.count >= ANTBMSProtocol.newRequestLength,
                   (buffer[2] == 0x01 || buffer[2] == 0x02) {
                    let reqCandidate = Array(buffer[0..<ANTBMSProtocol.newRequestLength])
                    if ANTBMSProtocol.verify7EA1Request(reqCandidate) {
                        buffer.removeFirst(ANTBMSProtocol.newRequestLength)
                        continue
                    }
                }
                let dataLen = Int(buffer[5])
                let expectedLen = 6 + dataLen + 4
                guard buffer.count >= expectedLen else {
                    return frames
                }
                let candidate = Array(buffer[0..<expectedLen])
                if ANTBMSProtocol.verify7EA1Response(candidate) {
                    buffer.removeFirst(expectedLen)
                    validFrames += 1
                    frames.append(Data(candidate))
                } else {
                    checksumErrors += 1
                    buffer.removeFirst(1)
                }

            case .legacyAA55:
                guard buffer.count >= ANTBMSProtocol.legacyFrameLength else {
                    return frames
                }
                let candidate = Array(buffer[0..<ANTBMSProtocol.legacyFrameLength])
                if ANTBMSProtocol.verifyLegacyResponse(candidate) {
                    buffer.removeFirst(ANTBMSProtocol.legacyFrameLength)
                    validFrames += 1
                    frames.append(Data(candidate))
                } else {
                    checksumErrors += 1
                    buffer.removeFirst(1)
                }
            }
        }
        return frames
    }

    private func findEarliestPreamble(in buf: [UInt8], variant: ANTBMSProtocolVariant) -> PreambleMatch? {
        let allowNew = (variant == .auto || variant == .new7EA1)
        let allowLegacy = (variant == .auto || variant == .legacyAA55)

        for idx in 0..<buf.count {
            if allowNew,
               idx + 1 < buf.count,
               buf[idx] == 0x7E,
               buf[idx + 1] == 0xA1 {
                return .new7EA1(index: idx)
            }
            if allowLegacy,
               idx + 3 < buf.count,
               buf[idx] == 0xAA,
               buf[idx + 1] == 0x55,
               buf[idx + 2] == 0xAA,
               buf[idx + 3] == 0xFF {
                return .legacyAA55(index: idx)
            }
        }
        return nil
    }

    private mutating func retainTrailingPartialPreamble(variant: ANTBMSProtocolVariant) {
        let allowNew = (variant == .auto || variant == .new7EA1)
        let allowLegacy = (variant == .auto || variant == .legacyAA55)

        if allowLegacy {
            let legacy = ANTBMSProtocol.legacyPreamble
            for keepCount in stride(from: min(3, buffer.count), through: 1, by: -1) {
                let tail = Array(buffer[(buffer.count - keepCount)..<buffer.count])
                if tail == Array(legacy[0..<keepCount]) {
                    buffer = tail
                    return
                }
            }
        }
        if allowNew, let last = buffer.last, last == 0x7E {
            buffer = [0x7E]
            return
        }
        buffer.removeAll(keepingCapacity: true)
    }
}

/// Fail-closed outbound command guard policy for `PluginBatteryANTBMS`.
/// Allows ONLY under `BLELinkPermission.readOnlyTelemetry`:
///   - Exact 6-byte `DB DB 00 00 00 00`
///   - Exact 10-byte `7E A1 01 00 00 BE 18 55 AA 55`
///   - Exact 10-byte `7E A1 02 <addrLo> <addrHi> <len 1...32> <crcLo> <crcHi> AA 55` with valid CRC-16/MODBUS LE
/// Strictly rejects `0x51` FET/reset/zero commands, `0x03`/`0x23` writes/auth, malformed frames,
/// and all elevated permissions.
public struct ANTBMSCommandGuardPolicy: CommandGuardPolicy, Equatable, Sendable {
    public let policyID: String = "guard.battery.ant_bms"

    public init() {}

    public func validateOutbound(_ frame: Data, permission: BLELinkPermission) -> CommandValidationResult {
        guard permission == .readOnlyTelemetry else {
            return .rejected(reason: "ANT BMS commands are permitted only under readOnlyTelemetry")
        }

        let bytes = [UInt8](frame)
        if bytes == [0xDB, 0xDB, 0x00, 0x00, 0x00, 0x00] {
            return .allowed
        }

        guard bytes.count == ANTBMSProtocol.newRequestLength else {
            return .rejected(reason: "ANT BMS request must be 6B DBDB or 10B 7E A1 (got \(bytes.count)B)")
        }
        guard bytes[0] == 0x7E, bytes[1] == 0xA1 else {
            return .rejected(reason: "Missing ANT BMS 7E A1 request preamble")
        }
        guard bytes[8] == 0xAA, bytes[9] == 0x55 else {
            return .rejected(reason: "Missing ANT BMS AA 55 request trailer")
        }

        let expectedCRC = ANTBMSProtocol.crc16Modbus(Array(bytes[1..<6]))
        let frameCRC = ANTBMSProtocol.u16LE(bytes, offset: 6)
        guard frameCRC == expectedCRC else {
            return .rejected(reason: "Invalid ANT BMS request CRC-16/MODBUS checksum")
        }

        switch bytes[2] {
        case 0x01:
            guard bytes == [0x7E, 0xA1, 0x01, 0x00, 0x00, 0xBE, 0x18, 0x55, 0xAA, 0x55] else {
                return .rejected(reason: "Non-canonical ANT BMS 0x01 status request")
            }
            return .allowed

        case 0x02:
            guard (1...32).contains(bytes[5]) else {
                return .rejected(reason: "ANT BMS 0x02 read length \(bytes[5]) outside 1...32")
            }
            return .allowed

        default:
            return .rejected(reason: String(format: "Blocked non-read-only ANT BMS command 0x%02X", bytes[2]))
        }
    }
}
