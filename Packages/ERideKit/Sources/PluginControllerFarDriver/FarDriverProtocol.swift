// SPDX-License-Identifier: GPL-3.0-or-later
// Clean-room FarDriver 0xAA wire protocol codec, CRC16 validator, and fail-closed command guard.
// Derived strictly from publicly documented FarDriver wire specifications
// (jackhumbert/fardriver-controllers & bobecek79/ESP32-Fardriver-BLE-Reader).

import ERideDomain
import Foundation

/// Decoded `0xE2` live speed/gear/fault/brake bucket.
public struct FarDriverE2Reading: Equatable, Sendable {
    public var measureSpeedRaw: Int?
    public var gear: Int?
    public var forward: Bool
    public var reverse: Bool
    public var motion: Bool
    public var brake: Bool
    public var faultFlags: UInt32

    public init(
        measureSpeedRaw: Int? = nil,
        gear: Int? = nil,
        forward: Bool = false,
        reverse: Bool = false,
        motion: Bool = false,
        brake: Bool = false,
        faultFlags: UInt32 = 0
    ) {
        self.measureSpeedRaw = measureSpeedRaw
        self.gear = gear
        self.forward = forward
        self.reverse = reverse
        self.motion = motion
        self.brake = brake
        self.faultFlags = faultFlags
    }
}

/// Decoded `0xE8` bus voltage, line current (signed for regen), and throttle depth bucket.
public struct FarDriverE8Reading: Equatable, Sendable {
    public var busVoltageVolts: Double?
    public var lineCurrentAmps: Double?
    public var throttleDepthRaw: Int?

    public init(
        busVoltageVolts: Double? = nil,
        lineCurrentAmps: Double? = nil,
        throttleDepthRaw: Int? = nil
    ) {
        self.busVoltageVolts = busVoltageVolts
        self.lineCurrentAmps = lineCurrentAmps
        self.throttleDepthRaw = throttleDepthRaw
    }

    public var powerWatts: Double? {
        guard let v = busVoltageVolts, let i = lineCurrentAmps else { return nil }
        let product = v * i
        return product.isFinite ? product : nil
    }
}

/// Decoded `0xEE` big-endian 24-bit phase current bucket.
public struct FarDriverEEReading: Equatable, Sendable {
    public var phaseACurrentAmps: Double?
    public var phaseCCurrentAmps: Double?

    public init(phaseACurrentAmps: Double? = nil, phaseCCurrentAmps: Double? = nil) {
        self.phaseACurrentAmps = phaseACurrentAmps
        self.phaseCCurrentAmps = phaseCCurrentAmps
    }

    public var peakPhaseCurrentAmps: Double? {
        switch (phaseACurrentAmps, phaseCCurrentAmps) {
        case (.some(let a), .some(let c)): return max(a, c)
        case (.some(let a), .none): return a
        case (.none, .some(let c)): return c
        case (.none, .none): return nil
        }
    }
}

/// Decoded `0xD6` MOSFET / controller temperature bucket.
public struct FarDriverD6Reading: Equatable, Sendable {
    public var controllerTempC: Double?

    public init(controllerTempC: Double? = nil) {
        self.controllerTempC = controllerTempC
    }
}

/// Decoded `0xF4` motor temperature and battery SOC bucket.
public struct FarDriverF4Reading: Equatable, Sendable {
    public var motorTempC: Double?
    public var batteryPercent: Double?

    public init(motorTempC: Double? = nil, batteryPercent: Double? = nil) {
        self.motorTempC = motorTempC
        self.batteryPercent = batteryPercent
    }
}

/// Decoded `0xD0` wheel geometry & speed rate-ratio configuration bucket.
public struct FarDriverD0Geometry: Equatable, Sendable {
    public var wheelRatio: UInt8
    public var wheelRadiusInches: UInt8
    public var wheelWidthMm: UInt8
    public var rateRatio: UInt16
    public var outerDiameterMm: Double
    public var wheelDiameterInches: Double?
    public var suggestedCircumferenceMeters: Double?

    public func gearRatio(polePairs: Int) -> Double? {
        guard polePairs >= 1, polePairs <= 64, rateRatio > 0 else { return nil }
        let computed = Double(rateRatio) / (250.0 * Double(polePairs))
        guard computed.isFinite, computed >= 0.1, computed <= 20.0 else { return nil }
        return computed
    }
}

/// Classified decoded content from a validated 16-byte FarDriver `0xAA` frame.
public enum FarDriverDecodedPacket: Equatable, Sendable {
    case e2(FarDriverE2Reading)
    case e8(FarDriverE8Reading)
    case ee(FarDriverEEReading)
    case d6(FarDriverD6Reading)
    case f4(FarDriverF4Reading)
    case polePairs(Int)
    case modelPrefix(text: String, hasNullTerminator: Bool)
    case modelSuffix(text: String)
    case wheelGeometry(FarDriverD0Geometry)
    case other(address: UInt8)
}

/// Parsed 16-byte FarDriver frame envelope.
public struct FarDriverFrame: Equatable, Sendable {
    public var flags: UInt8
    public var id: UInt8
    public var address: UInt8
    public var payload: [UInt8]
    public var rawHex: String

    public init(flags: UInt8, id: UInt8, address: UInt8, payload: [UInt8], rawHex: String) {
        self.flags = flags
        self.id = id
        self.address = address
        self.payload = payload
        self.rawHex = rawHex
    }
}

/// Pure `[UInt8]`-backed FarDriver `0xAA` telemetry codec & CRC-16 implementation.
public enum FarDriverProtocol {
    public static let serviceUUIDString = "0000FFE0-0000-1000-8000-00805F9B34FB"
    public static let notifyCharacteristicUUIDString = "0000FFE1-0000-1000-8000-00805F9B34FB"
    public static let ffecCharacteristicUUIDString = "0000FFEC-0000-1000-8000-00805F9B34FB"
    public static let writeCharacteristicUUIDString = "0000FFE1-0000-1000-8000-00805F9B34FB"

    public static let excludedNordicNUSServiceUUID = "6E400001-B5A3-F393-E0A9-E50E24DCCA9E"
    public static let excludedNinebotNUSServiceUUID = "6E400001-0000-0000-006E-696E65626F74"

    public static let frameLength = 16
    public static let frameMagic: UInt8 = 0xAA
    public static let maxFrameID: UInt8 = 0x37 // 0x00...0x36 (55 buckets)
    public static let defaultPolePairs: Int = 20
    public static let defaultGearRatio: Double = 1.0

    /// Canonical 8-byte status stream keepalive command: `AA 13 EC 07 01 F1 A2 5D`.
    public static let statusKeepaliveFrame: Data = buildStatusKeepaliveFrame(v1: 0x01, v2: 0xF1)

    /// 55-entry FarDriver flash read base address map indexed by `id = byte1 & 0x3F` (`0x00...0x36`).
    public static let flashReadAddr: [UInt8] = [
        0xE2, 0xE8, 0xEE, 0x00, 0x06, 0x0C, 0x12,
        0xE2, 0xE8, 0xEE, 0x18, 0x1E, 0x24, 0x2A,
        0xE2, 0xE8, 0xEE, 0x30, 0x5D, 0x63, 0x69,
        0xE2, 0xE8, 0xEE, 0x7C, 0x82, 0x88, 0x8E,
        0xE2, 0xE8, 0xEE, 0x94, 0x9A, 0xA0, 0xA6,
        0xE2, 0xE8, 0xEE, 0xAC, 0xB2, 0xB8, 0xBE,
        0xE2, 0xE8, 0xEE, 0xC4, 0xCA, 0xD0,
        0xE2, 0xE8, 0xEE, 0xD6, 0xDC, 0xF4, 0xFA
    ]

    /// Low-byte XOR table for reflected CRC-16/MODBUS (`0xA001`), matching `jackhumbert/fardriver_message.hpp` naming.
    public static let crcTableHi: [UInt8] = [
        0x00, 0xC1, 0x81, 0x40, 0x01, 0xC0, 0x80, 0x41, 0x01, 0xC0, 0x80, 0x41, 0x00, 0xC1, 0x81, 0x40,
        0x01, 0xC0, 0x80, 0x41, 0x00, 0xC1, 0x81, 0x40, 0x00, 0xC1, 0x81, 0x40, 0x01, 0xC0, 0x80, 0x41,
        0x01, 0xC0, 0x80, 0x41, 0x00, 0xC1, 0x81, 0x40, 0x00, 0xC1, 0x81, 0x40, 0x01, 0xC0, 0x80, 0x41,
        0x00, 0xC1, 0x81, 0x40, 0x01, 0xC0, 0x80, 0x41, 0x01, 0xC0, 0x80, 0x41, 0x00, 0xC1, 0x81, 0x40,
        0x01, 0xC0, 0x80, 0x41, 0x00, 0xC1, 0x81, 0x40, 0x00, 0xC1, 0x81, 0x40, 0x01, 0xC0, 0x80, 0x41,
        0x00, 0xC1, 0x81, 0x40, 0x01, 0xC0, 0x80, 0x41, 0x01, 0xC0, 0x80, 0x41, 0x00, 0xC1, 0x81, 0x40,
        0x00, 0xC1, 0x81, 0x40, 0x01, 0xC0, 0x80, 0x41, 0x01, 0xC0, 0x80, 0x41, 0x00, 0xC1, 0x81, 0x40,
        0x01, 0xC0, 0x80, 0x41, 0x00, 0xC1, 0x81, 0x40, 0x00, 0xC1, 0x81, 0x40, 0x01, 0xC0, 0x80, 0x41,
        0x01, 0xC0, 0x80, 0x41, 0x00, 0xC1, 0x81, 0x40, 0x00, 0xC1, 0x81, 0x40, 0x01, 0xC0, 0x80, 0x41,
        0x00, 0xC1, 0x81, 0x40, 0x01, 0xC0, 0x80, 0x41, 0x01, 0xC0, 0x80, 0x41, 0x00, 0xC1, 0x81, 0x40,
        0x00, 0xC1, 0x81, 0x40, 0x01, 0xC0, 0x80, 0x41, 0x01, 0xC0, 0x80, 0x41, 0x00, 0xC1, 0x81, 0x40,
        0x01, 0xC0, 0x80, 0x41, 0x00, 0xC1, 0x81, 0x40, 0x00, 0xC1, 0x81, 0x40, 0x01, 0xC0, 0x80, 0x41,
        0x00, 0xC1, 0x81, 0x40, 0x01, 0xC0, 0x80, 0x41, 0x01, 0xC0, 0x80, 0x41, 0x00, 0xC1, 0x81, 0x40,
        0x01, 0xC0, 0x80, 0x41, 0x00, 0xC1, 0x81, 0x40, 0x00, 0xC1, 0x81, 0x40, 0x01, 0xC0, 0x80, 0x41,
        0x01, 0xC0, 0x80, 0x41, 0x00, 0xC1, 0x81, 0x40, 0x00, 0xC1, 0x81, 0x40, 0x01, 0xC0, 0x80, 0x41,
        0x00, 0xC1, 0x81, 0x40, 0x01, 0xC0, 0x80, 0x41, 0x01, 0xC0, 0x80, 0x41, 0x00, 0xC1, 0x81, 0x40
    ]

    /// High-byte table for reflected CRC-16/MODBUS (`0xA001`), seeded with `a = 0x3C`, `b = 0x7F`.
    public static let crcTableLo: [UInt8] = [
        0x00, 0xC0, 0xC1, 0x01, 0xC3, 0x03, 0x02, 0xC2, 0xC6, 0x06, 0x07, 0xC7, 0x05, 0xC5, 0xC4, 0x04,
        0xCC, 0x0C, 0x0D, 0xCD, 0x0F, 0xCF, 0xCE, 0x0E, 0x0A, 0xCA, 0xCB, 0x0B, 0xC9, 0x09, 0x08, 0xC8,
        0xD8, 0x18, 0x19, 0xD9, 0x1B, 0xDB, 0xDA, 0x1A, 0x1E, 0xDE, 0xDF, 0x1F, 0xDD, 0x1D, 0x1C, 0xDC,
        0x14, 0xD4, 0xD5, 0x15, 0xD7, 0x17, 0x16, 0xD6, 0xD2, 0x12, 0x13, 0xD3, 0x11, 0xD1, 0xD0, 0x10,
        0xF0, 0x30, 0x31, 0xF1, 0x33, 0xF3, 0xF2, 0x32, 0x36, 0xF6, 0xF7, 0x37, 0xF5, 0x35, 0x34, 0xF4,
        0x3C, 0xFC, 0xFD, 0x3D, 0xFF, 0x3F, 0x3E, 0xFE, 0xFA, 0x3A, 0x3B, 0xFB, 0x39, 0xF9, 0xF8, 0x38,
        0x28, 0xE8, 0xE9, 0x29, 0xEB, 0x2B, 0x2A, 0xEA, 0xEE, 0x2E, 0x2F, 0xEF, 0x2D, 0xED, 0xEC, 0x2C,
        0xE4, 0x24, 0x25, 0xE5, 0x27, 0xE7, 0xE6, 0x26, 0x22, 0xE2, 0xE3, 0x23, 0xE1, 0x21, 0x20, 0xE0,
        0xA0, 0x60, 0x61, 0xA1, 0x63, 0xA3, 0xA2, 0x62, 0x66, 0xA6, 0xA7, 0x67, 0xA5, 0x65, 0x64, 0xA4,
        0x6C, 0xAC, 0xAD, 0x6D, 0xAF, 0x6F, 0x6E, 0xAE, 0xAA, 0x6A, 0x6B, 0xAB, 0x69, 0xA9, 0xA8, 0x68,
        0x78, 0xB8, 0xB9, 0x79, 0xBB, 0x7B, 0x7A, 0xBA, 0xBE, 0x7E, 0x7F, 0xBF, 0x7D, 0xBD, 0xBC, 0x7C,
        0xB4, 0x74, 0x75, 0xB5, 0x77, 0xB7, 0xB6, 0x76, 0x72, 0xB2, 0xB3, 0x73, 0xB1, 0x71, 0x70, 0xB0,
        0x50, 0x90, 0x91, 0x51, 0x93, 0x53, 0x52, 0x92, 0x96, 0x56, 0x57, 0x97, 0x55, 0x95, 0x94, 0x54,
        0x9C, 0x5C, 0x5D, 0x9D, 0x5F, 0x9F, 0x9E, 0x5E, 0x5A, 0x9A, 0x9B, 0x5B, 0x99, 0x59, 0x58, 0x98,
        0x88, 0x48, 0x49, 0x89, 0x4B, 0x8B, 0x8A, 0x4A, 0x4E, 0x8E, 0x8F, 0x4F, 0x8D, 0x4D, 0x4C, 0x8C,
        0x44, 0x84, 0x85, 0x45, 0x87, 0x47, 0x46, 0x86, 0x82, 0x42, 0x43, 0x83, 0x41, 0x81, 0x80, 0x40
    ]

    /// Builds an 8-byte status stream keepalive command (`AA 13 EC 07 <v1> <v2> <sum8> <~sum8>`).
    public static func buildStatusKeepaliveFrame(v1: UInt8 = 0x01, v2: UInt8 = 0xF1) -> Data {
        var bytes: [UInt8] = [0xAA, 0x13, 0xEC, 0x07, v1, v2]
        let sum = UInt8(bytes.reduce(0) { ($0 + Int($1)) & 0xFF })
        bytes.append(sum)
        bytes.append(~sum)
        return Data(bytes)
    }

    public static func computeCRC16(_ data: Data) -> (a: UInt8, b: UInt8) {
        computeCRC16([UInt8](data))
    }

    public static func computeCRC16(_ bytes: [UInt8]) -> (a: UInt8, b: UInt8) {
        var a: UInt8 = 0x3C
        var b: UInt8 = 0x7F
        for byte in bytes {
            let idx = Int(a ^ byte)
            a = b ^ crcTableHi[idx]
            b = crcTableLo[idx]
        }
        return (a, b)
    }

    public static func verifyCRC16(_ data: Data) -> Bool {
        verifyCRC16([UInt8](data))
    }

    public static func verifyCRC16(_ bytes: [UInt8]) -> Bool {
        guard bytes.count >= 4 else { return false }
        let body = Array(bytes.dropLast(2))
        let expected = computeCRC16(body)
        return bytes[bytes.count - 2] == expected.a && bytes[bytes.count - 1] == expected.b
    }

    public static func isValidTelemetryHeaderByte1(_ byte1: UInt8) -> Bool {
        let flags = (byte1 >> 6) & 0x03
        let id = byte1 & 0x3F
        return (flags == 0 || flags == 2) && id < maxFrameID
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

    /// Parses and validates a single 16-byte `0xAA` FarDriver telemetry/config frame.
    public static func parseFrame(_ data: Data) -> (frame: FarDriverFrame, packet: FarDriverDecodedPacket)? {
        let bytes = [UInt8](data)
        guard bytes.count == frameLength,
              bytes[0] == frameMagic,
              isValidTelemetryHeaderByte1(bytes[1]),
              verifyCRC16(bytes) else {
            return nil
        }

        let flags = (bytes[1] >> 6) & 0x03
        let id = bytes[1] & 0x3F
        let address = flashReadAddr[Int(id)]
        let payload = Array(bytes[2..<14])
        let hex = bytes.map { String(format: "%02X", $0) }.joined(separator: " ")
        let frame = FarDriverFrame(flags: flags, id: id, address: address, payload: payload, rawHex: hex)
        let decoded = decodePayload(payload, address: address)
        return (frame, decoded)
    }

    public static func decodePayload(_ p: [UInt8], address: UInt8) -> FarDriverDecodedPacket {
        guard p.count == 12 else { return .other(address: address) }
        switch address {
        case 0xE2:
            return .e2(decodeE2(p))
        case 0xE8:
            return .e8(decodeE8(p))
        case 0xEE:
            return .ee(decodeEE(p))
        case 0xD6:
            return .d6(decodeD6(p))
        case 0xF4:
            return .f4(decodeF4(p))
        case 0x12:
            let rawPolePairs = Int(p[4])
            if (1...64).contains(rawPolePairs) {
                return .polePairs(rawPolePairs)
            }
            return .other(address: address)
        case 0xA0:
            let (text, hasNul) = extractASCII(Array(p[2..<12]))
            return .modelPrefix(text: text, hasNullTerminator: hasNul)
        case 0xA6:
            let (text, _) = extractASCII(Array(p[0..<10]))
            return .modelSuffix(text: text)
        case 0xD0:
            if let geom = decodeD0(p) {
                return .wheelGeometry(geom)
            }
            return .other(address: address)
        default:
            return .other(address: address)
        }
    }

    public static func computeMotorRPM(measureSpeedRaw: Int, polePairs: Int) -> Int? {
        guard polePairs >= 1, polePairs <= 64, measureSpeedRaw >= 0, measureSpeedRaw <= 60_000 else {
            return nil
        }
        let rpm = Double(measureSpeedRaw) * 4.0 / Double(polePairs)
        guard rpm.isFinite else { return nil }
        return Int(rpm.rounded())
    }

    public static func computeSpeedKmh(
        measureSpeedRaw: Int,
        polePairs: Int,
        gearRatio: Double,
        circumferenceMeters: Double
    ) -> Double? {
        guard polePairs >= 1, polePairs <= 64,
              gearRatio.isFinite, gearRatio > 0,
              circumferenceMeters.isFinite, circumferenceMeters > 0,
              measureSpeedRaw >= 0, measureSpeedRaw <= 60_000 else {
            return nil
        }
        let rpm = Double(measureSpeedRaw) * 4.0 / (Double(polePairs) * gearRatio)
        let kmh = rpm * circumferenceMeters * 60.0 / 1000.0
        guard kmh.isFinite, kmh >= 0, kmh <= 350.0 else { return nil }
        return kmh
    }

    private static func decodeE2(_ p: [UInt8]) -> FarDriverE2Reading {
        let flagsByte = p[0]
        let forward = (flagsByte & 0x01) != 0
        let reverse = (flagsByte & 0x02) != 0
        let rawGear = Int((flagsByte >> 2) & 0x03) + 1
        let gear: Int? = (1...4).contains(rawGear) ? rawGear : nil
        let motion = (flagsByte & 0x20) != 0

        let brake = (p[3] & 0x80) != 0
        let faultFlags = UInt32(p[2]) | (UInt32(p[3] & 0x7F) << 8)

        let rawSpeedU16 = u16LE(p, offset: 6)
        let rawSpeedI16 = Int16(bitPattern: rawSpeedU16)
        let measureSpeed: Int? = (rawSpeedU16 != 0xFFFF
            && rawSpeedI16 >= 0
            && rawSpeedI16 != Int16.max
            && Int(rawSpeedU16) <= 60_000) ? Int(rawSpeedU16) : nil

        return FarDriverE2Reading(
            measureSpeedRaw: measureSpeed,
            gear: gear,
            forward: forward,
            reverse: reverse,
            motion: motion,
            brake: brake,
            faultFlags: faultFlags
        )
    }

    private static func decodeE8(_ p: [UInt8]) -> FarDriverE8Reading {
        let rawVoltageU16 = u16LE(p, offset: 0)
        let rawVoltageI16 = Int16(bitPattern: rawVoltageU16)
        let volts = Double(rawVoltageU16) / 10.0
        let busVoltage: Double? = (rawVoltageU16 != 0xFFFF
            && rawVoltageI16 != Int16.max
            && rawVoltageI16 != Int16.min
            && volts.isFinite
            && volts >= 0.0
            && volts <= 200.0) ? volts : nil

        let rawCurrentI16 = i16LE(p, offset: 4)
        let amps = Double(rawCurrentI16) / 4.0
        let lineCurrent: Double? = (rawCurrentI16 != Int16.min
            && rawCurrentI16 != Int16.max
            && amps.isFinite
            && amps >= -500.0
            && amps <= 1000.0) ? amps : nil

        let rawThrottleI16 = i16LE(p, offset: 10)
        let throttle: Int? = (rawThrottleI16 != Int16.min && rawThrottleI16 != Int16.max)
            ? Int(rawThrottleI16)
            : nil

        return FarDriverE8Reading(
            busVoltageVolts: busVoltage,
            lineCurrentAmps: lineCurrent,
            throttleDepthRaw: throttle
        )
    }

    private static func decodeEE(_ p: [UInt8]) -> FarDriverEEReading {
        let phaseA = decodePhase24BE(p, offset: 4)
        let phaseC = decodePhase24BE(p, offset: 7)
        return FarDriverEEReading(phaseACurrentAmps: phaseA, phaseCCurrentAmps: phaseC)
    }

    private static func decodePhase24BE(_ p: [UInt8], offset: Int) -> Double? {
        let raw24 = (UInt32(p[offset]) << 16) | (UInt32(p[offset + 1]) << 8) | UInt32(p[offset + 2])
        guard raw24 != 0x00FF_FFFF else { return nil }
        let amps = 1.953125 * sqrt(Double(raw24))
        guard amps.isFinite, amps >= 0.0, amps <= 3200.0 else { return nil }
        return amps
    }

    private static func decodeD6(_ p: [UInt8]) -> FarDriverD6Reading {
        let rawTempU16 = u16LE(p, offset: 10)
        let rawTempI16 = Int16(bitPattern: rawTempU16)
        let tempC = Double(rawTempI16)
        let validTemp: Double? = (rawTempU16 != 0xFFFF
            && rawTempI16 != Int16.min
            && rawTempI16 != Int16.max
            && tempC.isFinite
            && tempC >= -40.0
            && tempC <= 200.0) ? tempC : nil
        return FarDriverD6Reading(controllerTempC: validTemp)
    }

    private static func decodeF4(_ p: [UInt8]) -> FarDriverF4Reading {
        let rawTempU16 = u16LE(p, offset: 0)
        let rawTempI16 = Int16(bitPattern: rawTempU16)
        let tempC = Double(rawTempI16)
        let validTemp: Double? = (rawTempU16 != 0xFFFF
            && rawTempI16 != Int16.min
            && rawTempI16 != Int16.max
            && tempC.isFinite
            && tempC >= -40.0
            && tempC <= 250.0) ? tempC : nil

        let rawSoc = p[3]
        let validSoc: Double? = rawSoc <= 100 ? Double(rawSoc) : nil
        return FarDriverF4Reading(motorTempC: validTemp, batteryPercent: validSoc)
    }

    private static func decodeD0(_ p: [UInt8]) -> FarDriverD0Geometry? {
        let wheelRatio = p[4]
        let wheelRadius = p[5]
        let wheelWidth = p[7]
        let rateRatio = u16LE(p, offset: 8)
        guard wheelRadius > 0, rateRatio > 0, (wheelRatio > 0 || wheelWidth > 0) else {
            return nil
        }
        let outerDiameterMm = (Double(wheelRadius) * 1270.0 + Double(wheelWidth) * Double(wheelRatio)) / 50.0
        guard outerDiameterMm.isFinite, outerDiameterMm > 0 else { return nil }
        let inches = outerDiameterMm / 25.4
        let validInches: Double? = (inches.isFinite && inches >= 4.0 && inches <= 40.0) ? inches : nil
        let circumference = Double.pi * outerDiameterMm / 1000.0
        let validCirc: Double? = (circumference.isFinite && circumference >= 0.20 && circumference <= 3.50) ? circumference : nil
        return FarDriverD0Geometry(
            wheelRatio: wheelRatio,
            wheelRadiusInches: wheelRadius,
            wheelWidthMm: wheelWidth,
            rateRatio: rateRatio,
            outerDiameterMm: outerDiameterMm,
            wheelDiameterInches: validInches,
            suggestedCircumferenceMeters: validCirc
        )
    }

    private static func extractASCII(_ bytes: [UInt8]) -> (text: String, hasNullTerminator: Bool) {
        var chars: [Character] = []
        var hasNul = false
        for byte in bytes {
            if byte == 0x00 {
                hasNul = true
                break
            }
            if (0x20...0x7E).contains(byte) {
                chars.append(Character(UnicodeScalar(byte)))
            }
        }
        let text = String(chars).trimmingCharacters(in: .whitespacesAndNewlines)
        return (text, hasNul)
    }

    private static func u16LE(_ bytes: [UInt8], offset: Int) -> UInt16 {
        UInt16(bytes[offset]) | (UInt16(bytes[offset + 1]) << 8)
    }

    private static func i16LE(_ bytes: [UInt8], offset: Int) -> Int16 {
        Int16(bitPattern: u16LE(bytes, offset: offset))
    }
}

/// `[UInt8]`-backed 16-byte `0xAA` stream reassembler safe against MTU splits, noise, and non-zero `Data` slices.
public struct FarDriverFrameAccumulator: Sendable {
    private var buffer: [UInt8] = []
    public private(set) var validFrames: Int = 0
    public private(set) var checksumErrors: Int = 0
    private let maxBufferSize = 512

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
        while !buffer.isEmpty {
            guard let magicIdx = buffer.firstIndex(of: FarDriverProtocol.frameMagic) else {
                buffer.removeAll(keepingCapacity: true)
                break
            }

            if magicIdx > 0 {
                buffer.removeFirst(magicIdx)
            }

            guard buffer.count >= 2 else { break }

            if !FarDriverProtocol.isValidTelemetryHeaderByte1(buffer[1]) {
                buffer.removeFirst(1)
                continue
            }

            guard buffer.count >= FarDriverProtocol.frameLength else { break }

            let candidate = Array(buffer[0..<FarDriverProtocol.frameLength])
            if FarDriverProtocol.verifyCRC16(candidate) {
                buffer.removeFirst(FarDriverProtocol.frameLength)
                validFrames += 1
                frames.append(Data(candidate))
            } else {
                checksumErrors += 1
                buffer.removeFirst(1)
            }
        }
        return frames
    }
}

/// Fail-closed outbound command guard policy for FarDriver.
/// When `allowKeepalive == false`, rejects every outbound frame.
/// When `allowKeepalive == true`, allows ONLY valid 8-byte `AA 13 EC 07 <v1> <v2> <sum8> <~sum8>` keepalive frames under `.readOnlyTelemetry`.
public struct FarDriverCommandGuardPolicy: CommandGuardPolicy, Equatable, Sendable {
    public let policyID: String = "guard.controller.fardriver"
    public let allowKeepalive: Bool

    public init(allowKeepalive: Bool = false) {
        self.allowKeepalive = allowKeepalive
    }

    public func validateOutbound(_ frame: Data, permission: BLELinkPermission) -> CommandValidationResult {
        guard allowKeepalive else {
            return .rejected(reason: "FarDriver outbound writes disabled in passive telemetry mode")
        }
        guard permission == .readOnlyTelemetry else {
            return .rejected(reason: "FarDriver keepalive is permitted only under readOnlyTelemetry")
        }

        let bytes = [UInt8](frame)
        guard bytes.count == 8 else {
            return .rejected(reason: "FarDriver keepalive must be exactly 8 bytes (got \(bytes.count)B)")
        }
        guard bytes[0] == 0xAA else {
            return .rejected(reason: "Missing FarDriver 0xAA header")
        }
        guard bytes[1] == 0x13, bytes[2] == 0xEC, bytes[3] == 0x07 else {
            return .rejected(reason: String(format: "Blocked non-keepalive FarDriver command (b1=0x%02X, b2=0x%02X, b3=0x%02X)", bytes[1], bytes[2], bytes[3]))
        }

        let sum = UInt8((Int(bytes[0]) + Int(bytes[1]) + Int(bytes[2]) + Int(bytes[3]) + Int(bytes[4]) + Int(bytes[5])) & 0xFF)
        let inv = ~sum
        guard bytes[6] == sum && bytes[7] == inv else {
            return .rejected(reason: "Invalid FarDriver keepalive sum8/~sum8 checksum")
        }
        return .allowed
    }
}
