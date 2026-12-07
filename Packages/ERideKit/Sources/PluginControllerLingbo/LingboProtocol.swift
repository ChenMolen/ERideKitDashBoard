import ERideDomain
import Foundation

/// Whitelisted read-only Lingbo command codes (compile-time closed set; zero write/erase/OTA commands).
public enum LingboReadOnlyCommand: UInt8, CaseIterable, Codable, Sendable {
    case queryControllerBasic = 0x01
    case queryMotorCoeff = 0x20
    case queryFOCMonitor = 0x22

    public var defaultParam: [UInt8] { [0x00] }
}

/// Sanitized Lingbo FOC monitor snapshot decoded from `0x62` reply frames.
public struct LingboTelemetry: Equatable, Sendable {
    public var rpm: Int16?
    public var vdc: Double?
    public var idc: Double?
    public var ecuTemp: Int?
    public var motorTemp: Int?
    public var phaseCurrentA: Double?
    public var motorIBase: Int
    public var faultFlags: UInt32?
    public var gear: Int?
    public var rawByte26: UInt8?
    public var rawByte27: UInt8?
    public var speedKmh: Double?
    public var updatedAt: TimeInterval
    public var uptime: TimeInterval
    public var rawFrameHex: String

    public init(
        rpm: Int16? = nil,
        vdc: Double? = nil,
        idc: Double? = nil,
        ecuTemp: Int? = nil,
        motorTemp: Int? = nil,
        phaseCurrentA: Double? = nil,
        motorIBase: Int = LingboProtocol.defaultMotorIBase,
        faultFlags: UInt32? = nil,
        gear: Int? = nil,
        rawByte26: UInt8? = nil,
        rawByte27: UInt8? = nil,
        speedKmh: Double? = nil,
        updatedAt: TimeInterval = 0,
        uptime: TimeInterval = 0,
        rawFrameHex: String = ""
    ) {
        self.rpm = rpm
        self.vdc = vdc
        self.idc = idc
        self.ecuTemp = ecuTemp
        self.motorTemp = motorTemp
        self.phaseCurrentA = phaseCurrentA
        self.motorIBase = motorIBase
        self.faultFlags = faultFlags
        self.gear = gear
        self.rawByte26 = rawByte26
        self.rawByte27 = rawByte27
        self.speedKmh = speedKmh
        self.updatedAt = updatedAt
        self.uptime = uptime
        self.rawFrameHex = rawFrameHex
    }

    /// Bus-side electrical power (W). Preserves negative sign for regen / zero-drift.
    public var powerW: Double? {
        guard let vdc, let idc else { return nil }
        let product = vdc * idc
        return product.isFinite ? product : nil
    }

    public var powerKW: Double? {
        powerW.map { $0 / 1000.0 }
    }

    public static func computeSpeedKmh(rpm: Int16, circumferenceMeters: Double) -> Double? {
        guard circumferenceMeters.isFinite, circumferenceMeters > 0 else { return nil }
        let kmh = max(0, Double(rpm) * circumferenceMeters * 60.0 / 1000.0)
        return kmh.isFinite ? kmh : nil
    }

    public var hasSample: Bool { updatedAt > 0 }
}

/// Controller model/firmware metadata decoded from `0x41` (`QueryControllerBasic`) reply frames.
public struct LingboBasicInfo: Equatable, Sendable {
    public var rawText: String
    public var rawHex: String

    public init(rawText: String, rawHex: String) {
        self.rawText = rawText
        self.rawHex = rawHex
    }
}

/// Motor base coefficient decoded from `0x60` (`QueryMotorCoeff`) reply frames.
public struct LingboMotorCoeff: Equatable, Sendable {
    public var iBase: Int
    public var vBaseVolts: Double?
    public var rawHex: String

    public init(iBase: Int, vBaseVolts: Double? = nil, rawHex: String = "") {
        self.iBase = iBase
        self.vBaseVolts = vBaseVolts
        self.rawHex = rawHex
    }
}

/// Pure `[UInt8]`-backed Lingbo `AA 55` read-only protocol codec.
public enum LingboProtocol {
    public static let serviceUUIDString = "0000FFF0-0000-1000-8000-00805F9B34FB"
    public static let ffe0ServiceUUIDString = "0000FFE0-0000-1000-8000-00805F9B34FB"
    public static let notifyUUIDString = "0000FFF1-0000-1000-8000-00805F9B34FB"
    public static let writeUUIDString = "0000FFF2-0000-1000-8000-00805F9B34FB"
    public static let authCharacteristicUUIDString = "0000FFC0-0000-1000-8000-00805F9B34FB"

    public static let excludedNordicNUSServiceUUID = "6E400001-B5A3-F393-E0A9-E50E24DCCA9E"
    public static let excludedNinebotNUSServiceUUID = "6E400001-0000-0000-006E-696E65626F74"

    /// `AA 55 03 22 00 24` — QueryFOCMonitor (41-byte real-time telemetry).
    public static let queryFOCMonitor: Data = buildCommand(.queryFOCMonitor)

    /// `AA 55 03 01 00 03` — QueryControllerBasic (device model & firmware).
    public static let queryControllerBasic: Data = buildCommand(.queryControllerBasic)

    /// `AA 55 03 20 00 22` — QueryMotorCoeff (`iBase` & `vBase` calibration factors).
    public static let queryMotorCoeff: Data = buildCommand(.queryMotorCoeff)

    public static let replyControllerBasic: UInt8 = 0x41
    public static let replyMotorCoeff: UInt8 = 0x60
    public static let replyFOCMonitor: UInt8 = 0x62
    public static let defaultMotorIBase: Int = 512

    /// Builds an `AA 55` read-only command frame without any runtime precondition traps.
    public static func buildCommand(_ command: LingboReadOnlyCommand, param: [UInt8] = [0x00]) -> Data {
        let clampedParam = Array(param.prefix(124))
        let len = UInt8(truncatingIfNeeded: 1 + clampedParam.count + 1)
        var bytes: [UInt8] = [0xAA, 0x55, len, command.rawValue]
        bytes.append(contentsOf: clampedParam)
        let sum = bytes.reduce(0) { ($0 + Int($1)) & 0xFF }
        bytes.append(UInt8(sum))
        return Data(bytes)
    }

    public static func checksum(of data: Data) -> UInt8 {
        checksum(of: Array(data))
    }

    public static func checksum(of bytes: [UInt8]) -> UInt8 {
        UInt8(bytes.reduce(0) { ($0 + Int($1)) & 0xFF })
    }

    public static func verifyChecksum(_ frame: Data) -> Bool {
        verifyChecksum(Array(frame))
    }

    public static func verifyChecksum(_ bytes: [UInt8]) -> Bool {
        guard bytes.count >= 5, let last = bytes.last else { return false }
        let expected = bytes.dropLast().reduce(0) { ($0 + Int($1)) & 0xFF }
        return UInt8(expected) == last
    }

    public static func hexString(of data: Data) -> String {
        Array(data).map { String(format: "%02X", $0) }.joined(separator: " ")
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

    /// Parses a `0x62` QueryFOCMonitor reply frame (supports 19-byte short frames and 41-byte long frames).
    /// Sanitizes `0xFFFF` and physically impossible sentinel values to `nil`.
    public static func parseFOCMonitor(
        _ frame: Data,
        circumferenceMeters: Double,
        motorIBase: Int = defaultMotorIBase,
        timestamp: TimeInterval = Date().timeIntervalSince1970,
        uptime: TimeInterval = ProcessInfo.processInfo.systemUptime
    ) -> LingboTelemetry? {
        let bytes = Array(frame)
        guard bytes.count >= 19,
              bytes[0] == 0xAA,
              bytes[1] == 0x55,
              bytes[3] == replyFOCMonitor,
              verifyChecksum(bytes) else {
            return nil
        }

        func u16(_ offset: Int) -> UInt16 {
            UInt16(bytes[offset]) | (UInt16(bytes[offset + 1]) << 8)
        }
        func i16(_ offset: Int) -> Int16 {
            Int16(bitPattern: u16(offset))
        }
        func u32(_ offset: Int) -> UInt32 {
            UInt32(bytes[offset])
                | (UInt32(bytes[offset + 1]) << 8)
                | (UInt32(bytes[offset + 2]) << 16)
                | (UInt32(bytes[offset + 3]) << 24)
        }

        let safeIBase = (1...8192).contains(motorIBase) ? motorIBase : defaultMotorIBase

        let rawRpmU16 = u16(4)
        let rawRpmI16 = Int16(bitPattern: rawRpmU16)
        let rpm: Int16? = (rawRpmU16 != 0xFFFF
            && rawRpmI16 != Int16.min
            && rawRpmI16 != Int16.max
            && abs(Int(rawRpmI16)) <= 15_000) ? rawRpmI16 : nil

        let phaseSq = u32(6)
        let phaseCurrentA: Double?
        if phaseSq == 0xFFFF_FFFF {
            phaseCurrentA = nil
        } else {
            let rawPhaseA = sqrt(Double(phaseSq)) * Double(safeIBase) / 1024.0
            phaseCurrentA = (rawPhaseA.isFinite && rawPhaseA >= 0 && rawPhaseA <= 3200.0) ? rawPhaseA : nil
        }

        let rawVdcU16 = u16(10)
        let rawVdc = Double(rawVdcU16) / 100.0
        let vdc: Double? = (rawVdcU16 != 0xFFFF && rawVdc.isFinite && rawVdc >= 0 && rawVdc <= 200.0) ? rawVdc : nil

        let rawIdcI16 = i16(12)
        let rawIdc = Double(rawIdcI16) / 50.0
        let idc: Double? = (rawIdcI16 != Int16.min
            && rawIdcI16 != Int16.max
            && rawIdc.isFinite
            && abs(rawIdc) <= 500.0) ? rawIdc : nil

        let rawEcuTemp = u16(14)
        let ecuTemp: Int? = (rawEcuTemp != 0xFFFF && rawEcuTemp <= 200) ? Int(rawEcuTemp) : nil

        let rawMotorTemp = u16(16)
        let motorTemp: Int? = (rawMotorTemp != 0xFFFF && rawMotorTemp <= 250) ? Int(rawMotorTemp) : nil

        let faultFlags: UInt32?
        if bytes.count >= 23 {
            let rawFault = u32(18)
            faultFlags = (rawFault == 0xFFFF_FFFF) ? nil : rawFault
        } else {
            faultFlags = nil
        }

        let rawByte26: UInt8? = bytes.count >= 28 ? bytes[26] : nil
        let rawByte27: UInt8? = bytes.count >= 29 ? bytes[27] : nil
        let gear: Int? = rawByte26.flatMap { $0 <= 15 ? Int($0) : nil }

        let speedKmh = rpm.flatMap {
            LingboTelemetry.computeSpeedKmh(rpm: $0, circumferenceMeters: circumferenceMeters)
        }

        return LingboTelemetry(
            rpm: rpm,
            vdc: vdc,
            idc: idc,
            ecuTemp: ecuTemp,
            motorTemp: motorTemp,
            phaseCurrentA: phaseCurrentA,
            motorIBase: safeIBase,
            faultFlags: faultFlags,
            gear: gear,
            rawByte26: rawByte26,
            rawByte27: rawByte27,
            speedKmh: speedKmh,
            updatedAt: timestamp,
            uptime: uptime,
            rawFrameHex: bytes.map { String(format: "%02X", $0) }.joined(separator: " ")
        )
    }

    /// Parses a `0x60` (`QueryMotorCoeff`) reply frame.
    public static func parseMotorCoeff(_ frame: Data) -> LingboMotorCoeff? {
        let bytes = Array(frame)
        guard bytes.count >= 16,
              bytes[0] == 0xAA,
              bytes[1] == 0x55,
              bytes[3] == replyMotorCoeff,
              verifyChecksum(bytes) else {
            return nil
        }
        let rawIBaseU16 = UInt16(bytes[4]) | (UInt16(bytes[5]) << 8)
        let signedIBase = Int(Int16(bitPattern: rawIBaseU16))
        guard signedIBase != Int(Int16.min) else { return nil }
        let iBase = abs(signedIBase)
        guard (1...8192).contains(iBase) else { return nil }

        let rawVBase = UInt16(bytes[6]) | (UInt16(bytes[7]) << 8)
        let vBase = Double(rawVBase) / 100.0
        let validVBase: Double? = (rawVBase != 0xFFFF && vBase >= 15.0 && vBase <= 150.0) ? vBase : nil
        let hex = bytes.map { String(format: "%02X", $0) }.joined(separator: " ")
        return LingboMotorCoeff(iBase: iBase, vBaseVolts: validVBase, rawHex: hex)
    }

    /// Parses a `0x41` (`QueryControllerBasic`) reply frame.
    public static func parseControllerBasic(_ frame: Data) -> LingboBasicInfo? {
        let bytes = Array(frame)
        guard bytes.count >= 6,
              bytes[0] == 0xAA,
              bytes[1] == 0x55,
              bytes[3] == replyControllerBasic,
              verifyChecksum(bytes) else {
            return nil
        }
        let body = bytes[4..<(bytes.count - 1)]
        let printable = body.map { byte -> Character in
            (0x20...0x7E).contains(byte) ? Character(UnicodeScalar(byte)) : " "
        }
        let text = String(printable)
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
        let hex = bytes.map { String(format: "%02X", $0) }.joined(separator: " ")
        return LingboBasicInfo(rawText: text, rawHex: hex)
    }
}

/// `[UInt8]`-backed AA 55 frame reassembler safe against BLE MTU splits, garbage prefixes, and `Data` slices.
public struct LingboFrameAccumulator: Sendable {
    private var buffer: [UInt8] = []
    public private(set) var validFrames: Int = 0
    public private(set) var checksumErrors: Int = 0
    private let maxBufferSize = 512

    public init() {}

    public mutating func reset() {
        buffer.removeAll(keepingCapacity: true)
    }

    public mutating func feed(_ chunk: Data) -> [Data] {
        let incoming = Array(chunk)
        guard !incoming.isEmpty else { return [] }
        buffer.append(contentsOf: incoming)
        if buffer.count > maxBufferSize {
            buffer.removeFirst(buffer.count - maxBufferSize)
        }

        var frames: [Data] = []
        while true {
            guard let headerIndex = findHeader(in: buffer) else {
                if buffer.last == 0xAA {
                    buffer = [0xAA]
                } else {
                    buffer.removeAll(keepingCapacity: true)
                }
                break
            }

            if headerIndex > 0 {
                buffer.removeFirst(headerIndex)
            }

            guard buffer.count >= 4 else { break }
            let lengthField = Int(buffer[2])
            guard lengthField >= 2, lengthField <= 128 else {
                buffer.removeFirst(2)
                continue
            }

            let totalLength = 2 + lengthField + 1
            guard buffer.count >= totalLength else {
                break
            }

            let candidate = Array(buffer[0..<totalLength])
            if LingboProtocol.verifyChecksum(candidate) {
                buffer.removeFirst(totalLength)
                validFrames += 1
                frames.append(Data(candidate))
            } else {
                checksumErrors += 1
                buffer.removeFirst(2)
            }
        }

        return frames
    }

    private func findHeader(in bytes: [UInt8]) -> Int? {
        guard bytes.count >= 2 else { return nil }
        for idx in 0..<(bytes.count - 1) {
            if bytes[idx] == 0xAA && bytes[idx + 1] == 0x55 {
                return idx
            }
        }
        return nil
    }
}

/// Adaptive polling cadence calculator: 100ms while riding, 300ms after 1.5s stationary idle.
public struct LingboAdaptivePollCadence: Equatable, Sendable {
    public static let activeIntervalMs: Int = 100
    public static let idleIntervalMs: Int = 300
    public static let idleSpeedThresholdKmh: Double = 3.0
    public static let activePowerThresholdW: Double = 120.0
    public static let idleHysteresisSec: TimeInterval = 1.5

    public private(set) var currentIntervalMs: Int = activeIntervalMs
    private var lastActiveUptime: TimeInterval = -1e9

    public init() {}

    public mutating func reset() {
        currentIntervalMs = Self.activeIntervalMs
        lastActiveUptime = -1e9
    }

    @discardableResult
    public mutating func update(
        speedKmh: Double,
        powerWatts: Double,
        nowUptime: TimeInterval,
        adaptiveEnabled: Bool,
        manualIntervalMs: Int
    ) -> (intervalMs: Int, changed: Bool) {
        let desired: Int
        if !adaptiveEnabled {
            desired = max(100, min(1000, manualIntervalMs))
        } else {
            let safeSpeed = speedKmh.isFinite ? speedKmh : 0
            let safePower = powerWatts.isFinite ? powerWatts : 0
            let isActive = safeSpeed >= Self.idleSpeedThresholdKmh || abs(safePower) >= Self.activePowerThresholdW
            if isActive {
                lastActiveUptime = nowUptime
                desired = Self.activeIntervalMs
            } else if lastActiveUptime < 0 || (nowUptime - lastActiveUptime) >= Self.idleHysteresisSec {
                desired = Self.idleIntervalMs
            } else {
                desired = Self.activeIntervalMs
            }
        }
        let changed = desired != currentIntervalMs
        currentIntervalMs = desired
        return (desired, changed)
    }
}

/// Outbound command guard policy allowing ONLY checksum-valid read-only Lingbo `AA 55` queries (`0x01`, `0x20`, `0x22`).
public struct LingboCommandGuardPolicy: CommandGuardPolicy, Equatable, Sendable {
    public let policyID: String = "guard.controller.lingbo"

    public init() {}

    public func validateOutbound(_ frame: Data, permission: BLELinkPermission) -> CommandValidationResult {
        let bytes = Array(frame)
        guard bytes.count >= 5 else {
            return .rejected(reason: "Lingbo frame too short (\(bytes.count)B)")
        }
        guard bytes[0] == 0xAA, bytes[1] == 0x55 else {
            return .rejected(reason: "Missing Lingbo AA 55 frame header")
        }
        let lengthField = Int(bytes[2])
        guard lengthField >= 2, lengthField <= 128, bytes.count == 2 + lengthField + 1 else {
            return .rejected(reason: "Lingbo frame length mismatch (len=\(lengthField), total=\(bytes.count))")
        }
        guard let command = LingboReadOnlyCommand(rawValue: bytes[3]) else {
            return .rejected(reason: String(format: "Blocked non-read-only Lingbo command 0x%02X", bytes[3]))
        }
        guard LingboProtocol.verifyChecksum(bytes) else {
            return .rejected(reason: "Invalid Lingbo checksum for command \(String(format: "0x%02X", command.rawValue))")
        }
        return .allowed
    }
}
