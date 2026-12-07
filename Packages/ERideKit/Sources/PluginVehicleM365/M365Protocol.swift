import ERideDomain
import Foundation

// MARK: - Error & Hex Utilities

public enum M365Error: Error, LocalizedError, Equatable, Sendable {
    case message(String)
    public var errorDescription: String? {
        switch self { case .message(let text): return text }
    }
}

public enum M365Hex {
    public static func encode(_ data: Data) -> String {
        [UInt8](data).map { String(format: "%02x", $0) }.joined()
    }

    public static func encodeSpaced(_ data: Data) -> String {
        [UInt8](data).map { String(format: "%02X", $0) }.joined(separator: " ")
    }

    public static func byte(_ value: UInt8) -> String {
        String(format: "0x%02X", value)
    }

    public static func decode(_ string: String) -> Data? {
        var clean = string.lowercased()
            .replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "\n", with: "")
            .replacingOccurrences(of: "\r", with: "")
            .replacingOccurrences(of: "\t", with: "")
            .replacingOccurrences(of: "0x", with: "")
            .replacingOccurrences(of: "-", with: "")
        if clean.count % 2 == 1 { clean = "0" + clean }
        guard !clean.isEmpty, clean.count % 2 == 0 else { return nil }

        var out = [UInt8]()
        out.reserveCapacity(clean.count / 2)
        var idx = clean.startIndex
        while idx < clean.endIndex {
            let next = clean.index(idx, offsetBy: 2)
            guard let value = UInt8(clean[idx..<next], radix: 16) else { return nil }
            out.append(value)
            idx = next
        }
        return Data(out)
    }
}

// MARK: - Frame Variant & Configuration

/// Wire framing family for unencrypted Xiaomi M365 / legacy scooter UART-over-BLE protocols.
public enum M365FrameVariant: String, CaseIterable, Identifiable, Codable, Sendable {
    case auto = "auto"
    case classic55AA = "classic_55aa"
    case extended5AA5 = "extended_5aa5"

    public var id: String { rawValue }
    public var displayName: String {
        switch self {
        case .auto: return "自动识别 (55 AA / 5A A5)"
        case .classic55AA: return "经典 55 AA 帧"
        case .extended5AA5: return "扩展 5A A5 明文帧"
        }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = (try? container.decode(String.self)) ?? ""
        self = M365FrameVariant(rawValue: raw) ?? .auto
    }
}

/// Per-vehicle configuration persisted under `VehicleProfile.pluginConfigs["vehicle.m365"]`.
public struct M365VehicleConfig: Codable, Equatable, Sendable {
    public static let minPollIntervalMs = 100
    public static let maxPollIntervalMs = 2000
    public static let defaultPollIntervalMs = 250

    public var frameVariant: M365FrameVariant
    public var pollIntervalMs: Int
    public var autoConnect: Bool
    public var pollBMS: Bool
    public var boundPeripheralID: UUID?
    public var boundPeripheralName: String?

    public enum CodingKeys: String, CodingKey {
        case frameVariant, pollIntervalMs, autoConnect, pollBMS, boundPeripheralID, boundPeripheralName
    }

    public init(
        frameVariant: M365FrameVariant = .auto,
        pollIntervalMs: Int = M365VehicleConfig.defaultPollIntervalMs,
        autoConnect: Bool = true,
        pollBMS: Bool = true,
        boundPeripheralID: UUID? = nil,
        boundPeripheralName: String? = nil
    ) {
        self.frameVariant = frameVariant
        self.pollIntervalMs = Self.clampPollIntervalMs(pollIntervalMs)
        self.autoConnect = autoConnect
        self.pollBMS = pollBMS
        self.boundPeripheralID = boundPeripheralID
        self.boundPeripheralName = boundPeripheralName
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.frameVariant = (try? container.decodeIfPresent(M365FrameVariant.self, forKey: .frameVariant)) ?? .auto
        let rawPoll = (try? container.decodeIfPresent(Int.self, forKey: .pollIntervalMs)) ?? Self.defaultPollIntervalMs
        self.pollIntervalMs = Self.clampPollIntervalMs(rawPoll)
        self.autoConnect = (try? container.decodeIfPresent(Bool.self, forKey: .autoConnect)) ?? true
        self.pollBMS = (try? container.decodeIfPresent(Bool.self, forKey: .pollBMS)) ?? true
        self.boundPeripheralID = try? container.decodeIfPresent(UUID.self, forKey: .boundPeripheralID)
        self.boundPeripheralName = try? container.decodeIfPresent(String.self, forKey: .boundPeripheralName)
    }

    public static func clampPollIntervalMs(_ value: Int) -> Int {
        min(maxPollIntervalMs, max(minPollIntervalMs, value))
    }

    public static func decode(from profile: VehicleProfile, pluginID: String = M365VehicleHeadPlugin.pluginID) -> M365VehicleConfig {
        guard let data = profile.pluginConfigs[pluginID],
              let decoded = try? JSONDecoder().decode(M365VehicleConfig.self, from: data) else {
            return M365VehicleConfig()
        }
        return decoded
    }

    public func encodedData() -> Data? {
        try? JSONEncoder().encode(self)
    }
}

// MARK: - Wire Codec (55 AA & 5A A5)

/// Unencrypted M365 wire frame supporting classic `55 AA` (`LEN = 2 + payload.count`, `total = LEN + 6`)
/// and extended `5A A5` (`LEN = payload.count`, `total = LEN + 9`) with 16-bit `~sum` checksum (`[ck0, ck1]`).
public struct M365Frame: Equatable, Sendable {
    public static let classicMaxPayload = 246
    public static let extendedMaxPayload = 246

    public static let escRequestAddress: UInt8 = 0x20
    public static let escSourceAddress: UInt8 = 0x21
    public static let escTelemetryAddress: UInt8 = 0x23
    public static let bmsRequestAddress: UInt8 = 0x22
    public static let bmsResponseAddress: UInt8 = 0x25
    public static let appSourceAddress: UInt8 = 0x3E

    public var variant: M365FrameVariant
    public var src: UInt8
    public var dst: UInt8
    public var cmd: UInt8
    public var arg: UInt8
    public var payload: Data

    public init(
        variant: M365FrameVariant = .classic55AA,
        src: UInt8 = M365Frame.appSourceAddress,
        dst: UInt8,
        cmd: UInt8,
        arg: UInt8,
        payload: Data = Data()
    ) {
        self.variant = (variant == .auto) ? .classic55AA : variant
        self.src = src
        self.dst = dst
        self.cmd = cmd
        self.arg = arg
        self.payload = payload
    }

    public static func checksum(for bytes: ArraySlice<UInt8>) -> UInt16 {
        ~bytes.reduce(UInt16(0)) { $0 &+ UInt16($1) }
    }

    public func encode() -> Data {
        let payloadBytes = Array([UInt8](payload).prefix(Self.classicMaxPayload))
        var body: [UInt8]
        switch variant {
        case .auto, .classic55AA:
            let len = UInt8(truncatingIfNeeded: 2 + payloadBytes.count)
            body = [0x55, 0xAA, len, dst, cmd, arg]
        case .extended5AA5:
            let len = UInt8(truncatingIfNeeded: payloadBytes.count)
            body = [0x5A, 0xA5, len, src, dst, cmd, arg]
        }
        body.append(contentsOf: payloadBytes)
        let ck = Self.checksum(for: body[2..<body.count])
        body.append(UInt8(ck & 0xFF))
        body.append(UInt8((ck >> 8) & 0xFF))
        return Data(body)
    }

    public static func decode(_ data: Data) throws -> M365Frame {
        let bytes = [UInt8](data)
        guard bytes.count >= 8 else { throw M365Error.message("M365 frame too short (\(bytes.count)B)") }

        if bytes[0] == 0x55 && bytes[1] == 0xAA {
            let len = Int(bytes[2])
            guard len >= 2, len <= 248 else { throw M365Error.message("Invalid 55 AA length byte: \(len)") }
            let (total, overflow) = len.addingReportingOverflow(6)
            guard !overflow, bytes.count == total else {
                throw M365Error.message("55 AA length mismatch (expected \(total), got \(bytes.count))")
            }
            let expectedCk = checksum(for: bytes[2..<(total - 2)])
            let actualCk = UInt16(bytes[total - 2]) | (UInt16(bytes[total - 1]) << 8)
            guard expectedCk == actualCk else { throw M365Error.message("55 AA checksum mismatch") }
            return M365Frame(
                variant: .classic55AA,
                src: bytes[3],
                dst: bytes[3],
                cmd: bytes[4],
                arg: bytes[5],
                payload: Data(bytes[6..<(total - 2)])
            )
        }

        if bytes[0] == 0x5A && bytes[1] == 0xA5 {
            guard bytes.count >= 9 else { throw M365Error.message("5A A5 frame too short (\(bytes.count)B)") }
            let len = Int(bytes[2])
            guard len <= extendedMaxPayload else { throw M365Error.message("Invalid 5A A5 length byte: \(len)") }
            let (total, overflow) = len.addingReportingOverflow(9)
            guard !overflow, bytes.count == total else {
                throw M365Error.message("5A A5 length mismatch (expected \(total), got \(bytes.count))")
            }
            let expectedCk = checksum(for: bytes[2..<(total - 2)])
            let actualCk = UInt16(bytes[total - 2]) | (UInt16(bytes[total - 1]) << 8)
            guard expectedCk == actualCk else { throw M365Error.message("5A A5 checksum mismatch") }
            return M365Frame(
                variant: .extended5AA5,
                src: bytes[3],
                dst: bytes[4],
                cmd: bytes[5],
                arg: bytes[6],
                payload: Data(bytes[7..<(total - 2)])
            )
        }

        throw M365Error.message("Unknown M365 frame header")
    }
}

// MARK: - MTU Fragment Reassembler

/// Bounded `[UInt8]` stream assembler resynchronizing across `55 AA` and `5A A5` frames.
public final class M365FrameAssembler: @unchecked Sendable {
    public static let maxBufferBytes = 2048

    private let lock = NSLock()
    private var buffer: [UInt8] = []
    private var variant: M365FrameVariant

    public init(variant: M365FrameVariant = .auto) { self.variant = variant }
    public func setVariant(_ newVariant: M365FrameVariant) { lock.withLock { variant = newVariant } }
    public func reset() { lock.withLock { buffer.removeAll(keepingCapacity: false) } }

    public func feed(_ data: Data) -> [M365Frame] {
        let incoming = [UInt8](data)
        guard !incoming.isEmpty else { return [] }

        return lock.withLock {
            buffer.append(contentsOf: incoming)
            if buffer.count > Self.maxBufferBytes {
                buffer.removeFirst(buffer.count - Self.maxBufferBytes)
            }

            var frames: [M365Frame] = []
            while buffer.count >= 2 {
                guard let headerIdx = findNextHeaderIndex(in: buffer, variant: variant) else {
                    if let last = buffer.last, canStartHeader(last, variant: variant) {
                        buffer = [last]
                    } else {
                        buffer.removeAll(keepingCapacity: true)
                    }
                    break
                }
                if headerIdx > 0 { buffer.removeFirst(headerIdx) }
                guard buffer.count >= 3 else { break }

                let frameSpec: (validLen: Bool, total: Int)
                if buffer[0] == 0x55 && buffer[1] == 0xAA {
                    let len = Int(buffer[2])
                    let (total, ov) = len.addingReportingOverflow(6)
                    frameSpec = (len >= 2 && len <= 248 && !ov, total)
                } else if buffer[0] == 0x5A && buffer[1] == 0xA5 {
                    let len = Int(buffer[2])
                    let (total, ov) = len.addingReportingOverflow(9)
                    frameSpec = (len <= M365Frame.extendedMaxPayload && !ov, total)
                } else {
                    buffer.removeFirst()
                    continue
                }

                guard frameSpec.validLen else {
                    buffer.removeFirst()
                    continue
                }
                guard buffer.count >= frameSpec.total else { break }

                let expectedCk = M365Frame.checksum(for: buffer[2..<(frameSpec.total - 2)])
                let actualCk = UInt16(buffer[frameSpec.total - 2]) | (UInt16(buffer[frameSpec.total - 1]) << 8)
                if expectedCk == actualCk, let decoded = try? M365Frame.decode(Data(buffer[0..<frameSpec.total])) {
                    frames.append(decoded)
                    buffer.removeFirst(frameSpec.total)
                } else {
                    // Single-byte shift on bad checksum so embedded valid headers are never skipped.
                    buffer.removeFirst()
                }
            }
            return frames
        }
    }

    private func canStartHeader(_ byte: UInt8, variant: M365FrameVariant) -> Bool {
        switch variant {
        case .auto: return byte == 0x55 || byte == 0x5A
        case .classic55AA: return byte == 0x55
        case .extended5AA5: return byte == 0x5A
        }
    }

    private func findNextHeaderIndex(in buf: [UInt8], variant: M365FrameVariant) -> Int? {
        guard buf.count >= 2 else { return nil }
        for idx in 0..<(buf.count - 1) {
            let b0 = buf[idx], b1 = buf[idx + 1]
            switch variant {
            case .auto where (b0 == 0x55 && b1 == 0xAA) || (b0 == 0x5A && b1 == 0xA5): return idx
            case .classic55AA where b0 == 0x55 && b1 == 0xAA: return idx
            case .extended5AA5 where b0 == 0x5A && b1 == 0xA5: return idx
            default: continue
            }
        }
        return nil
    }
}

// MARK: - Read-Only Register Catalog & Telemetry Decoder

/// Whitelisted read-only M365 ESC and BMS registers.
public enum M365RegisterField: String, CaseIterable, Hashable, Sendable {
    case escMotorInfo, escSpeed, escRemainingRange, escRidingTime, escLockStatus
    case bmsRemainingCapacity, bmsBatteryPercent, bmsCurrent, bmsVoltage, bmsTemperatures

    private var descriptor: (isBMS: Bool, isOptional: Bool, reg: UInt8, readLen: UInt8) {
        switch self {
        case .escMotorInfo:         return (false, false, 0xB0, 0x20)
        case .escSpeed:             return (false, false, 0x26, 0x02)
        case .escRemainingRange:    return (false, true,  0x25, 0x02)
        case .escRidingTime:        return (false, true,  0x3A, 0x02)
        case .escLockStatus:        return (false, true,  0x7B, 0x02)
        case .bmsRemainingCapacity: return (true,  true,  0x31, 0x02)
        case .bmsBatteryPercent:    return (true,  true,  0x32, 0x02)
        case .bmsCurrent:           return (true,  true,  0x33, 0x02)
        case .bmsVoltage:           return (true,  true,  0x34, 0x02)
        case .bmsTemperatures:      return (true,  true,  0x35, 0x02)
        }
    }

    public var isBMS: Bool { descriptor.isBMS }
    public var isOptional: Bool { descriptor.isOptional }
    public var destinationAddress: UInt8 { isBMS ? M365Frame.bmsRequestAddress : M365Frame.escRequestAddress }
    public var registerAddress: UInt8 { descriptor.reg }
    public var readByteCount: UInt8 { descriptor.readLen }

    public func makeReadFrame(variant: M365FrameVariant = .classic55AA) -> M365Frame {
        M365Frame(
            variant: (variant == .auto) ? .classic55AA : variant,
            src: M365Frame.appSourceAddress,
            dst: destinationAddress,
            cmd: 0x01,
            arg: registerAddress,
            payload: Data([readByteCount])
        )
    }
}

public struct M365RegisterSpec: Equatable, Sendable {
    public var field: M365RegisterField
    public var enabled: Bool
    public init(field: M365RegisterField, enabled: Bool = true) {
        self.field = field
        self.enabled = enabled
    }
}

/// Decoded and range-sanitized Xiaomi M365 telemetry state (`CamiAlfa/M365-BLE-PROTOCOL`).
public struct M365TelemetryState: Equatable, Sendable {
    public var speedKmh: Double?
    public var batteryPercent: Double?
    public var batteryVoltageVolts: Double?
    public var lineCurrentAmps: Double?
    public var powerWatts: Double?
    public var controllerTempC: Double?
    public var bmsTemp1C: Double?
    public var bmsTemp2C: Double?
    public var estimatedRangeKm: Double?
    public var remainingCapacityMah: Double?
    public var ridingTimeSeconds: Int?
    public var odometerMeters: UInt32?
    public var controllerFaultFlags: UInt32?
    public var warningCode: UInt16?
    public var vehicleStatusRaw: UInt16?
    public var lockStatusRaw: UInt16?
    public var controllerGear: Int?
    public var mainPowerOn: Bool?
    public var lastUpdatedUptime: TimeInterval = 0
    public var successfulReads: Int = 0
    public var failedReads: Int = 0

    public init() {}

    public mutating func clearLiveReadings() {
        speedKmh = nil; batteryPercent = nil; batteryVoltageVolts = nil
        lineCurrentAmps = nil; powerWatts = nil; controllerTempC = nil
        bmsTemp1C = nil; bmsTemp2C = nil; estimatedRangeKm = nil
        remainingCapacityMah = nil; ridingTimeSeconds = nil; odometerMeters = nil
        controllerFaultFlags = nil; warningCode = nil; vehicleStatusRaw = nil
        lockStatusRaw = nil; controllerGear = nil; mainPowerOn = nil
        lastUpdatedUptime = 0
    }

    @discardableResult
    public mutating func applyFrame(_ frame: M365Frame, nowUptime: TimeInterval = 0) -> M365RegisterField? {
        guard frame.cmd == 0x01 || frame.cmd == 0x04 else { return nil }
        let bytes = [UInt8](frame.payload)
        if frame.src == M365Frame.bmsResponseAddress || frame.src == M365Frame.bmsRequestAddress {
            return applyBMSRegister(arg: frame.arg, bytes: bytes, nowUptime: nowUptime)
        }
        if frame.src == M365Frame.escTelemetryAddress
            || frame.src == M365Frame.escSourceAddress
            || frame.src == M365Frame.escRequestAddress {
            return applyESCRegister(arg: frame.arg, bytes: bytes, nowUptime: nowUptime)
        }
        return nil
    }

    private mutating func applyESCRegister(arg: UInt8, bytes: [UInt8], nowUptime: TimeInterval) -> M365RegisterField? {
        switch arg {
        case 0xB0:
            guard bytes.count >= 12 else { return nil }
            controllerFaultFlags = UInt32(Self.leUInt16(bytes, offset: 0))
            warningCode = Self.leUInt16(bytes, offset: 2)
            vehicleStatusRaw = Self.leUInt16(bytes, offset: 4)
            let mode = Self.leUInt16(bytes, offset: 6)
            if mode != 0xFFFF && mode <= 10 { controllerGear = Int(mode) }
            if bytes[8] <= 100 { batteryPercent = Double(bytes[8]) }
            let rawSpeedU16 = Self.leUInt16(bytes, offset: 10)
            if !Self.isSignedSentinel16(rawSpeedU16) {
                let kmh = abs(Double(Int16(bitPattern: rawSpeedU16))) / 1000.0
                if (0.0...120.0).contains(kmh) { speedKmh = kmh }
            }
            if bytes.count >= 22 {
                let rawTempU16 = Self.leUInt16(bytes, offset: 20)
                if !Self.isSignedSentinel16(rawTempU16) {
                    let tempC = Double(Int16(bitPattern: rawTempU16)) / 10.0
                    if (-40.0...120.0).contains(tempC) { controllerTempC = tempC }
                }
            }
            if bytes.count >= 28 {
                let odo = Self.leUInt32(bytes, offset: 24)
                if odo != 0xFFFF_FFFF { odometerMeters = odo }
            }
            recomputeMainPower()
            successfulReads += 1
            lastUpdatedUptime = nowUptime
            return .escMotorInfo

        case 0x26:
            guard bytes.count >= 2 else { return nil }
            let raw = Self.leUInt16(bytes, offset: 0)
            if !Self.isSignedSentinel16(raw) {
                let kmh = abs(Double(Int16(bitPattern: raw))) / 1000.0
                if (0.0...120.0).contains(kmh) { speedKmh = kmh }
            }
            successfulReads += 1; lastUpdatedUptime = nowUptime
            return .escSpeed

        case 0x25:
            guard bytes.count >= 2 else { return nil }
            let raw = Self.leUInt16(bytes, offset: 0)
            if raw != 0xFFFF {
                let km = Double(raw) * 0.01
                if (0.0...300.0).contains(km) { estimatedRangeKm = km }
            }
            successfulReads += 1; lastUpdatedUptime = nowUptime
            return .escRemainingRange

        case 0x3A:
            guard bytes.count >= 2 else { return nil }
            let raw = Self.leUInt16(bytes, offset: 0)
            if raw != 0xFFFF { ridingTimeSeconds = Int(raw) }
            successfulReads += 1; lastUpdatedUptime = nowUptime
            return .escRidingTime

        case 0x7B:
            guard bytes.count >= 2 else { return nil }
            let raw = Self.leUInt16(bytes, offset: 0)
            if raw != 0xFFFF { lockStatusRaw = raw; recomputeMainPower() }
            successfulReads += 1; lastUpdatedUptime = nowUptime
            return .escLockStatus

        default:
            return nil
        }
    }

    private mutating func applyBMSRegister(arg: UInt8, bytes: [UInt8], nowUptime: TimeInterval) -> M365RegisterField? {
        switch arg {
        case 0x31:
            guard bytes.count >= 2 else { return nil }
            let raw = Self.leUInt16(bytes, offset: 0)
            if raw != 0xFFFF { remainingCapacityMah = Double(raw) }
            successfulReads += 1; lastUpdatedUptime = nowUptime
            return .bmsRemainingCapacity

        case 0x32:
            guard !bytes.isEmpty else { return nil }
            let raw: UInt16 = bytes.count >= 2 ? Self.leUInt16(bytes, offset: 0) : UInt16(bytes[0])
            if raw != 0xFFFF && raw <= 100 { batteryPercent = Double(raw) }
            successfulReads += 1; lastUpdatedUptime = nowUptime
            return .bmsBatteryPercent

        case 0x33:
            guard bytes.count >= 2 else { return nil }
            let raw = Self.leUInt16(bytes, offset: 0)
            if !Self.isSignedSentinel16(raw) {
                let amps = Double(Int16(bitPattern: raw)) * 0.01
                if (-120.0...120.0).contains(amps) { lineCurrentAmps = amps; recomputePowerWatts() }
            }
            successfulReads += 1; lastUpdatedUptime = nowUptime
            return .bmsCurrent

        case 0x34:
            guard bytes.count >= 2 else { return nil }
            let raw = Self.leUInt16(bytes, offset: 0)
            if raw != 0xFFFF {
                let volts = Double(raw) * 0.01
                if (20.0...84.0).contains(volts) { batteryVoltageVolts = volts; recomputePowerWatts() }
            }
            successfulReads += 1; lastUpdatedUptime = nowUptime
            return .bmsVoltage

        case 0x35:
            guard bytes.count >= 2 else { return nil }
            let t1 = Double(Int(bytes[0]) - 20)
            let t2 = Double(Int(bytes[1]) - 20)
            if (-40.0...120.0).contains(t1) { bmsTemp1C = t1 }
            if (-40.0...120.0).contains(t2) { bmsTemp2C = t2 }
            successfulReads += 1; lastUpdatedUptime = nowUptime
            return .bmsTemperatures

        default:
            return nil
        }
    }

    private mutating func recomputeMainPower() {
        let lockedByFlag = vehicleStatusRaw.map { ($0 & 0x0002) != 0 } ?? false
        let standbyOff = vehicleStatusRaw.map { ($0 & 0x0008) != 0 } ?? false
        let lockedByReg = lockStatusRaw.map { $0 != 0 } ?? false
        if vehicleStatusRaw != nil || lockStatusRaw != nil {
            mainPowerOn = !(lockedByFlag || standbyOff || lockedByReg)
        }
    }

    private mutating func recomputePowerWatts() {
        guard let v = batteryVoltageVolts, let a = lineCurrentAmps else { return }
        let watts = v * a
        if watts.isFinite && (-10_000.0...10_000.0).contains(watts) { powerWatts = watts }
    }

    private static func leUInt16(_ bytes: [UInt8], offset: Int) -> UInt16 {
        UInt16(bytes[offset]) | (UInt16(bytes[offset + 1]) << 8)
    }

    private static func leUInt32(_ bytes: [UInt8], offset: Int) -> UInt32 {
        UInt32(bytes[offset]) | (UInt32(bytes[offset + 1]) << 8)
            | (UInt32(bytes[offset + 2]) << 16) | (UInt32(bytes[offset + 3]) << 24)
    }

    private static func isSignedSentinel16(_ raw: UInt16) -> Bool {
        raw == 0xFFFF || raw == 0x7FFF || raw == 0x8000
    }
}
