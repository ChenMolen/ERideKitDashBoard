import ERideDomain
import Foundation

// MARK: - Error & Hex Utilities

public enum OpenCANError: Error, LocalizedError, Equatable, Sendable {
    case message(String)
    public var errorDescription: String? {
        switch self { case .message(let text): return text }
    }
}

public enum OpenCANHex {
    public static func encode(_ data: Data) -> String {
        [UInt8](data).map { String(format: "%02x", $0) }.joined()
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

// MARK: - Protocol Enums & Lossy Configuration

public enum OpenCANFrameProtocol: String, CaseIterable, Identifiable, Codable, Sendable {
    case auto = "auto"
    case slcan = "slcan"
    case gvretBinary = "gvret_binary"

    public var id: String { rawValue }
    public var displayName: String {
        switch self {
        case .auto: return "自动识别 (SLCAN / GVRET)"
        case .slcan: return "SLCAN ASCII (Lawicel)"
        case .gvretBinary: return "GVRET 二进制 (0xF1 0x00)"
        }
    }

    public init(from decoder: Decoder) throws {
        let raw = (try? decoder.singleValueContainer().decode(String.self)) ?? ""
        self = OpenCANFrameProtocol(rawValue: raw) ?? .auto
    }
}

public enum OpenCANGVRETLayout: String, CaseIterable, Identifiable, Codable, Sendable {
    case auto = "auto"
    case timestamped = "timestamped"
    case compact = "compact"

    public var id: String { rawValue }
    public var displayName: String {
        switch self {
        case .auto: return "自动识别 (时间戳 / 紧凑)"
        case .timestamped: return "SavvyCAN 时间戳格式 (12+DLC)"
        case .compact: return "紧凑桥接格式 (8+DLC)"
        }
    }

    public init(from decoder: Decoder) throws {
        let raw = (try? decoder.singleValueContainer().decode(String.self)) ?? ""
        self = OpenCANGVRETLayout(rawValue: raw) ?? .auto
    }
}

public enum OpenCANDbcPreset: String, CaseIterable, Identifiable, Codable, Sendable {
    case standardLEV = "standard_lev"
    case custom = "custom"

    public var id: String { rawValue }
    public var displayName: String {
        switch self {
        case .standardLEV: return "标准 LEV CAN 映射 (0x100–0x104)"
        case .custom: return "自定义 DBC 信号映射"
        }
    }

    public init(from decoder: Decoder) throws {
        let raw = (try? decoder.singleValueContainer().decode(String.self)) ?? ""
        self = OpenCANDbcPreset(rawValue: raw) ?? .standardLEV
    }
}

public struct OpenCANSignalRule: Codable, Equatable, Sendable {
    public var canID: UInt32
    public var isExtendedID: Bool?
    public var byteOffset: Int
    public var byteLength: Int
    public var isSigned: Bool
    public var bigEndian: Bool?
    public var scale: Double
    public var offset: Double
    public var minValue: Double
    public var maxValue: Double
    public var ignitionBitMask: UInt32?

    public enum CodingKeys: String, CodingKey {
        case canID, isExtendedID, byteOffset, byteLength, isSigned
        case bigEndian, scale, offset, minValue, maxValue, ignitionBitMask
    }

    public init(
        canID: UInt32, isExtendedID: Bool? = nil, byteOffset: Int, byteLength: Int,
        isSigned: Bool = false, bigEndian: Bool? = nil, scale: Double = 1.0, offset: Double = 0.0,
        minValue: Double = -1_000_000.0, maxValue: Double = 1_000_000.0, ignitionBitMask: UInt32? = nil
    ) {
        self.canID = min(canID, 0x1FFF_FFFF)
        self.isExtendedID = isExtendedID
        self.byteOffset = min(7, max(0, byteOffset))
        self.byteLength = (byteLength == 1 || byteLength == 2 || byteLength == 4) ? byteLength : 1
        self.isSigned = isSigned
        self.bigEndian = bigEndian
        self.scale = scale.isFinite ? scale : 1.0
        self.offset = offset.isFinite ? offset : 0.0
        let lo = minValue.isFinite ? minValue : -1_000_000.0
        let hi = maxValue.isFinite ? maxValue : 1_000_000.0
        self.minValue = min(lo, hi)
        self.maxValue = max(lo, hi)
        self.ignitionBitMask = ignitionBitMask
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            canID: (try? c.decodeIfPresent(UInt32.self, forKey: .canID)) ?? 0x100,
            isExtendedID: try? c.decodeIfPresent(Bool.self, forKey: .isExtendedID),
            byteOffset: (try? c.decodeIfPresent(Int.self, forKey: .byteOffset)) ?? 0,
            byteLength: (try? c.decodeIfPresent(Int.self, forKey: .byteLength)) ?? 1,
            isSigned: (try? c.decodeIfPresent(Bool.self, forKey: .isSigned)) ?? false,
            bigEndian: try? c.decodeIfPresent(Bool.self, forKey: .bigEndian),
            scale: (try? c.decodeIfPresent(Double.self, forKey: .scale)) ?? 1.0,
            offset: (try? c.decodeIfPresent(Double.self, forKey: .offset)) ?? 0.0,
            minValue: (try? c.decodeIfPresent(Double.self, forKey: .minValue)) ?? -1_000_000.0,
            maxValue: (try? c.decodeIfPresent(Double.self, forKey: .maxValue)) ?? 1_000_000.0,
            ignitionBitMask: try? c.decodeIfPresent(UInt32.self, forKey: .ignitionBitMask)
        )
    }

    public func matches(frame: OpenCANFrame) -> Bool {
        guard frame.canID == canID else { return false }
        if let isExtendedID, frame.isExtended != isExtendedID { return false }
        return true
    }

    public func extractRawUnsigned(from payload: [UInt8], defaultBigEndian: Bool) -> UInt32? {
        guard byteOffset >= 0, byteOffset + byteLength <= payload.count else { return nil }
        let useBE = bigEndian ?? defaultBigEndian
        switch byteLength {
        case 1: return UInt32(payload[byteOffset])
        case 2:
            return useBE
                ? ((UInt32(payload[byteOffset]) << 8) | UInt32(payload[byteOffset + 1]))
                : (UInt32(payload[byteOffset]) | (UInt32(payload[byteOffset + 1]) << 8))
        case 4:
            return useBE
                ? ((UInt32(payload[byteOffset]) << 24) | (UInt32(payload[byteOffset + 1]) << 16)
                    | (UInt32(payload[byteOffset + 2]) << 8) | UInt32(payload[byteOffset + 3]))
                : (UInt32(payload[byteOffset]) | (UInt32(payload[byteOffset + 1]) << 8)
                    | (UInt32(payload[byteOffset + 2]) << 16) | (UInt32(payload[byteOffset + 3]) << 24))
        default: return nil
        }
    }

    public func extractValue(from payload: [UInt8], defaultBigEndian: Bool) -> Double? {
        guard let raw = extractRawUnsigned(from: payload, defaultBigEndian: defaultBigEndian) else { return nil }
        switch (byteLength, isSigned) {
        case (1, true) where raw == 0x7F || raw == 0x80: return nil
        case (2, true) where raw == 0xFFFF || raw == 0x7FFF || raw == 0x8000: return nil
        case (2, false) where raw == 0xFFFF: return nil
        case (4, true) where raw == 0xFFFF_FFFF || raw == 0x7FFF_FFFF || raw == 0x8000_0000: return nil
        case (4, false) where raw == 0xFFFF_FFFF: return nil
        default: break
        }
        let scalar: Double
        if isSigned {
            switch byteLength {
            case 1: scalar = Double(Int8(bitPattern: UInt8(raw & 0xFF)))
            case 2: scalar = Double(Int16(bitPattern: UInt16(raw & 0xFFFF)))
            case 4: scalar = Double(Int32(bitPattern: raw))
            default: return nil
            }
        } else {
            scalar = Double(raw)
        }
        let scaled = scalar * scale + offset
        guard scaled.isFinite, scaled >= minValue, scaled <= maxValue else { return nil }
        return scaled
    }
}

public struct OpenCANSignalMap: Codable, Equatable, Sendable {
    public var ignition: OpenCANSignalRule
    public var gear: OpenCANSignalRule?
    public var vehicleStatus: OpenCANSignalRule?
    public var speedKmh: OpenCANSignalRule?
    public var motorRPM: OpenCANSignalRule?
    public var estimatedRangeKm: OpenCANSignalRule?
    public var batteryVoltageVolts: OpenCANSignalRule?
    public var lineCurrentAmps: OpenCANSignalRule?
    public var batteryPercent: OpenCANSignalRule?
    public var controllerTempC: OpenCANSignalRule?
    public var motorTempC: OpenCANSignalRule?
    public var controllerFaultFlags: OpenCANSignalRule?
    public var frontTirePressureBar: OpenCANSignalRule?
    public var frontTireTempC: OpenCANSignalRule?
    public var rearTirePressureBar: OpenCANSignalRule?
    public var rearTireTempC: OpenCANSignalRule?

    public static let standardLEVDefault = OpenCANSignalMap()

    public init(
        ignition: OpenCANSignalRule = OpenCANSignalRule(canID: 0x100, isExtendedID: false, byteOffset: 0, byteLength: 1, minValue: 0, maxValue: 255, ignitionBitMask: 0x01),
        gear: OpenCANSignalRule? = OpenCANSignalRule(canID: 0x100, isExtendedID: false, byteOffset: 1, byteLength: 1, minValue: 0, maxValue: 10),
        vehicleStatus: OpenCANSignalRule? = OpenCANSignalRule(canID: 0x100, isExtendedID: false, byteOffset: 2, byteLength: 2, minValue: 0, maxValue: 65535),
        speedKmh: OpenCANSignalRule? = OpenCANSignalRule(canID: 0x101, isExtendedID: false, byteOffset: 0, byteLength: 2, scale: 0.01, minValue: 0, maxValue: 250),
        motorRPM: OpenCANSignalRule? = OpenCANSignalRule(canID: 0x101, isExtendedID: false, byteOffset: 2, byteLength: 2, isSigned: true, minValue: -25_000, maxValue: 25_000),
        estimatedRangeKm: OpenCANSignalRule? = OpenCANSignalRule(canID: 0x101, isExtendedID: false, byteOffset: 4, byteLength: 2, scale: 0.1, minValue: 0, maxValue: 500),
        batteryVoltageVolts: OpenCANSignalRule? = OpenCANSignalRule(canID: 0x102, isExtendedID: false, byteOffset: 0, byteLength: 2, scale: 0.1, minValue: 10, maxValue: 160),
        lineCurrentAmps: OpenCANSignalRule? = OpenCANSignalRule(canID: 0x102, isExtendedID: false, byteOffset: 2, byteLength: 2, isSigned: true, scale: 0.1, minValue: -500, maxValue: 500),
        batteryPercent: OpenCANSignalRule? = OpenCANSignalRule(canID: 0x102, isExtendedID: false, byteOffset: 4, byteLength: 1, minValue: 0, maxValue: 100),
        controllerTempC: OpenCANSignalRule? = OpenCANSignalRule(canID: 0x103, isExtendedID: false, byteOffset: 0, byteLength: 2, isSigned: true, scale: 0.1, minValue: -40, maxValue: 150),
        motorTempC: OpenCANSignalRule? = OpenCANSignalRule(canID: 0x103, isExtendedID: false, byteOffset: 2, byteLength: 2, isSigned: true, scale: 0.1, minValue: -40, maxValue: 200),
        controllerFaultFlags: OpenCANSignalRule? = OpenCANSignalRule(canID: 0x103, isExtendedID: false, byteOffset: 4, byteLength: 4, minValue: 0, maxValue: 4_294_967_295),
        frontTirePressureBar: OpenCANSignalRule? = OpenCANSignalRule(canID: 0x104, isExtendedID: false, byteOffset: 0, byteLength: 2, scale: 0.01, minValue: 0, maxValue: 8.0),
        frontTireTempC: OpenCANSignalRule? = OpenCANSignalRule(canID: 0x104, isExtendedID: false, byteOffset: 2, byteLength: 1, offset: -40, minValue: -40, maxValue: 120),
        rearTirePressureBar: OpenCANSignalRule? = OpenCANSignalRule(canID: 0x104, isExtendedID: false, byteOffset: 3, byteLength: 2, scale: 0.01, minValue: 0, maxValue: 8.0),
        rearTireTempC: OpenCANSignalRule? = OpenCANSignalRule(canID: 0x104, isExtendedID: false, byteOffset: 5, byteLength: 1, offset: -40, minValue: -40, maxValue: 120)
    ) {
        self.ignition = ignition; self.gear = gear; self.vehicleStatus = vehicleStatus
        self.speedKmh = speedKmh; self.motorRPM = motorRPM; self.estimatedRangeKm = estimatedRangeKm
        self.batteryVoltageVolts = batteryVoltageVolts; self.lineCurrentAmps = lineCurrentAmps; self.batteryPercent = batteryPercent
        self.controllerTempC = controllerTempC; self.motorTempC = motorTempC; self.controllerFaultFlags = controllerFaultFlags
        self.frontTirePressureBar = frontTirePressureBar; self.frontTireTempC = frontTireTempC
        self.rearTirePressureBar = rearTirePressureBar; self.rearTireTempC = rearTireTempC
    }

    public init(from decoder: Decoder) throws {
        let d = OpenCANSignalMap.standardLEVDefault
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.ignition = (try? c.decodeIfPresent(OpenCANSignalRule.self, forKey: .ignition)) ?? d.ignition
        self.gear = (try? c.decodeIfPresent(OpenCANSignalRule?.self, forKey: .gear)) ?? d.gear
        self.vehicleStatus = (try? c.decodeIfPresent(OpenCANSignalRule?.self, forKey: .vehicleStatus)) ?? d.vehicleStatus
        self.speedKmh = (try? c.decodeIfPresent(OpenCANSignalRule?.self, forKey: .speedKmh)) ?? d.speedKmh
        self.motorRPM = (try? c.decodeIfPresent(OpenCANSignalRule?.self, forKey: .motorRPM)) ?? d.motorRPM
        self.estimatedRangeKm = (try? c.decodeIfPresent(OpenCANSignalRule?.self, forKey: .estimatedRangeKm)) ?? d.estimatedRangeKm
        self.batteryVoltageVolts = (try? c.decodeIfPresent(OpenCANSignalRule?.self, forKey: .batteryVoltageVolts)) ?? d.batteryVoltageVolts
        self.lineCurrentAmps = (try? c.decodeIfPresent(OpenCANSignalRule?.self, forKey: .lineCurrentAmps)) ?? d.lineCurrentAmps
        self.batteryPercent = (try? c.decodeIfPresent(OpenCANSignalRule?.self, forKey: .batteryPercent)) ?? d.batteryPercent
        self.controllerTempC = (try? c.decodeIfPresent(OpenCANSignalRule?.self, forKey: .controllerTempC)) ?? d.controllerTempC
        self.motorTempC = (try? c.decodeIfPresent(OpenCANSignalRule?.self, forKey: .motorTempC)) ?? d.motorTempC
        self.controllerFaultFlags = (try? c.decodeIfPresent(OpenCANSignalRule?.self, forKey: .controllerFaultFlags)) ?? d.controllerFaultFlags
        self.frontTirePressureBar = (try? c.decodeIfPresent(OpenCANSignalRule?.self, forKey: .frontTirePressureBar)) ?? d.frontTirePressureBar
        self.frontTireTempC = (try? c.decodeIfPresent(OpenCANSignalRule?.self, forKey: .frontTireTempC)) ?? d.frontTireTempC
        self.rearTirePressureBar = (try? c.decodeIfPresent(OpenCANSignalRule?.self, forKey: .rearTirePressureBar)) ?? d.rearTirePressureBar
        self.rearTireTempC = (try? c.decodeIfPresent(OpenCANSignalRule?.self, forKey: .rearTireTempC)) ?? d.rearTireTempC
    }
}

/// Per-vehicle configuration persisted under `VehicleProfile.pluginConfigs["vehicle.open_can"]`.
public struct OpenCANVehicleConfig: Codable, Equatable, Sendable {
    public static let allowedBaudRates: Set<Int> = [125, 250, 500, 1000]
    public static let defaultBaudKbps = 500
    public static let defaultServiceUUID = "E7A00001-4B8A-4D2E-9F1C-0A5E2C4D0001"
    public static let defaultNotifyUUID = "E7A00002-4B8A-4D2E-9F1C-0A5E2C4D0001"

    private static let forbidden128BitUUIDs: Set<String> = [
        "0000FFE0-0000-1000-8000-00805F9B34FB", "0000FFE1-0000-1000-8000-00805F9B34FB",
        "0000FFE2-0000-1000-8000-00805F9B34FB", "0000FFF0-0000-1000-8000-00805F9B34FB",
        "0000FFF1-0000-1000-8000-00805F9B34FB", "0000FFF2-0000-1000-8000-00805F9B34FB",
        "0000FF00-0000-1000-8000-00805F9B34FB"
    ]

    public var frameProtocol: OpenCANFrameProtocol
    public var gvretLayout: OpenCANGVRETLayout
    public var dbcPreset: OpenCANDbcPreset
    public var canBaudKbps: Int
    public var bigEndianSignals: Bool
    public var autoConnect: Bool
    public var boundPeripheralID: UUID?
    public var boundPeripheralName: String?
    public var customServiceUUID: String?
    public var customNotifyUUID: String?
    public var signalMap: OpenCANSignalMap

    public enum CodingKeys: String, CodingKey {
        case frameProtocol, gvretLayout, dbcPreset, canBaudKbps, bigEndianSignals
        case autoConnect, boundPeripheralID, boundPeripheralName, customServiceUUID, customNotifyUUID, signalMap
    }

    public init(
        frameProtocol: OpenCANFrameProtocol = .auto, gvretLayout: OpenCANGVRETLayout = .auto,
        dbcPreset: OpenCANDbcPreset = .standardLEV, canBaudKbps: Int = OpenCANVehicleConfig.defaultBaudKbps,
        bigEndianSignals: Bool = false, autoConnect: Bool = true,
        boundPeripheralID: UUID? = nil, boundPeripheralName: String? = nil,
        customServiceUUID: String? = nil, customNotifyUUID: String? = nil,
        signalMap: OpenCANSignalMap = .standardLEVDefault
    ) {
        self.frameProtocol = frameProtocol
        self.gvretLayout = gvretLayout
        self.dbcPreset = dbcPreset
        self.canBaudKbps = Self.validateBaudKbps(canBaudKbps)
        self.bigEndianSignals = bigEndianSignals
        self.autoConnect = autoConnect
        self.boundPeripheralID = boundPeripheralID
        self.boundPeripheralName = boundPeripheralName
        let validSvc = Self.validatedCustomUUID(customServiceUUID)
        let validNtf = Self.validatedCustomUUID(customNotifyUUID)
        self.customServiceUUID = validSvc
        self.customNotifyUUID = (validNtf == (validSvc ?? Self.defaultServiceUUID)) ? nil : validNtf
        self.signalMap = signalMap
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            frameProtocol: (try? c.decodeIfPresent(OpenCANFrameProtocol.self, forKey: .frameProtocol)) ?? .auto,
            gvretLayout: (try? c.decodeIfPresent(OpenCANGVRETLayout.self, forKey: .gvretLayout)) ?? .auto,
            dbcPreset: (try? c.decodeIfPresent(OpenCANDbcPreset.self, forKey: .dbcPreset)) ?? .standardLEV,
            canBaudKbps: (try? c.decodeIfPresent(Int.self, forKey: .canBaudKbps)) ?? Self.defaultBaudKbps,
            bigEndianSignals: (try? c.decodeIfPresent(Bool.self, forKey: .bigEndianSignals)) ?? false,
            autoConnect: (try? c.decodeIfPresent(Bool.self, forKey: .autoConnect)) ?? true,
            boundPeripheralID: try? c.decodeIfPresent(UUID.self, forKey: .boundPeripheralID),
            boundPeripheralName: try? c.decodeIfPresent(String.self, forKey: .boundPeripheralName),
            customServiceUUID: try? c.decodeIfPresent(String.self, forKey: .customServiceUUID),
            customNotifyUUID: try? c.decodeIfPresent(String.self, forKey: .customNotifyUUID),
            signalMap: (try? c.decodeIfPresent(OpenCANSignalMap.self, forKey: .signalMap)) ?? .standardLEVDefault
        )
    }

    public var effectiveServiceUUID: String { Self.validatedCustomUUID(customServiceUUID) ?? Self.defaultServiceUUID }
    public var effectiveNotifyUUID: String {
        let svc = effectiveServiceUUID
        let candidate = Self.validatedCustomUUID(customNotifyUUID) ?? Self.defaultNotifyUUID
        guard candidate == svc else { return candidate }
        return svc == Self.defaultNotifyUUID ? Self.defaultServiceUUID : Self.defaultNotifyUUID
    }
    public static func validateBaudKbps(_ value: Int) -> Int { allowedBaudRates.contains(value) ? value : defaultBaudKbps }
    public static func validatedCustomUUID(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard trimmed.count == 36, UUID(uuidString: trimmed) != nil, !isForbiddenCustomUUID(trimmed) else { return nil }
        return trimmed
    }
    public static func isForbiddenCustomUUID(_ normalized128: String) -> Bool {
        forbidden128BitUUIDs.contains(normalized128)
            || normalized128.hasPrefix("6E400001")
            || normalized128.hasPrefix("6E400002")
            || normalized128.hasPrefix("6E400003")
    }
    public static func decode(from profile: VehicleProfile, pluginID: String = OpenCANVehicleHeadPlugin.pluginID) -> OpenCANVehicleConfig {
        guard let data = profile.pluginConfigs[pluginID],
              let decoded = try? JSONDecoder().decode(OpenCANVehicleConfig.self, from: data) else {
            return OpenCANVehicleConfig()
        }
        return decoded
    }
    public func encodedData() -> Data? { try? JSONEncoder().encode(self) }
}

// MARK: - CAN Wire Frame & Codecs

public struct OpenCANFrame: Equatable, Sendable {
    public var canID: UInt32
    public var isExtended: Bool
    public var isRTR: Bool
    public var bus: Int
    public var dlc: Int
    public var payload: [UInt8]
    public var timestampUs: UInt32?
    public var protocolSource: OpenCANFrameProtocol

    public init(
        canID: UInt32, isExtended: Bool = false, isRTR: Bool = false, bus: Int = 0,
        dlc: Int? = nil, payload: [UInt8] = [], timestampUs: UInt32? = nil, protocolSource: OpenCANFrameProtocol = .slcan
    ) {
        self.canID = canID; self.isExtended = isExtended; self.isRTR = isRTR; self.bus = bus
        self.dlc = dlc ?? min(8, payload.count)
        self.payload = isRTR ? [] : Array(payload.prefix(8))
        self.timestampUs = timestampUs; self.protocolSource = protocolSource
    }
}

/// Lawicel SLCAN ASCII parser (`t`, `T`, `r`, `R`) using pure `[UInt8]` indexing.
public enum OpenCANSLCANCodec {
    public static func decode(_ data: Data) throws -> OpenCANFrame {
        var bytes = [UInt8](data)
        while let last = bytes.last, last == 0x0D || last == 0x0A { bytes.removeLast() }
        guard !bytes.isEmpty else { throw OpenCANError.message("Empty SLCAN frame") }

        let isExtended: Bool
        let isRTR: Bool
        switch bytes[0] {
        case 0x74: isExtended = false; isRTR = false // 't'
        case 0x54: isExtended = true; isRTR = false  // 'T'
        case 0x72: isExtended = false; isRTR = true  // 'r'
        case 0x52: isExtended = true; isRTR = true   // 'R'
        default: throw OpenCANError.message("Unsupported SLCAN command byte \(bytes[0])")
        }

        let idHexLen = isExtended ? 8 : 3
        let minLen = 1 + idHexLen + 1
        guard bytes.count >= minLen else { throw OpenCANError.message("SLCAN frame too short") }

        let canID = try parseHexUInt32(bytes, start: 1, count: idHexLen)
        guard canID <= (isExtended ? 0x1FFF_FFFF : 0x7FF) else { throw OpenCANError.message("CAN ID out of range") }

        let dlcByte = bytes[1 + idHexLen]
        guard dlcByte >= 0x30 && dlcByte <= 0x38 else { throw OpenCANError.message("Invalid SLCAN DLC") }
        let dlc = Int(dlcByte - 0x30)
        let expectedLen = minLen + (isRTR ? 0 : dlc * 2)
        guard bytes.count == expectedLen else { throw OpenCANError.message("SLCAN length mismatch") }

        var payload: [UInt8] = []
        if !isRTR && dlc > 0 {
            payload.reserveCapacity(dlc)
            var idx = minLen
            for _ in 0..<dlc {
                guard let hi = hexNibble(bytes[idx]), let lo = hexNibble(bytes[idx + 1]) else {
                    throw OpenCANError.message("Invalid hex payload digit")
                }
                payload.append((hi << 4) | lo)
                idx += 2
            }
        }
        return OpenCANFrame(canID: canID, isExtended: isExtended, isRTR: isRTR, bus: 0, dlc: dlc, payload: payload, protocolSource: .slcan)
    }

    public static func encode(_ frame: OpenCANFrame) -> Data {
        let clampedDLC = min(8, max(0, frame.dlc))
        let cmd = frame.isExtended ? (frame.isRTR ? "R" : "T") : (frame.isRTR ? "r" : "t")
        let idHex = frame.isExtended ? String(format: "%08X", frame.canID & 0x1FFF_FFFF) : String(format: "%03X", frame.canID & 0x7FF)
        var line = "\(cmd)\(idHex)\(clampedDLC)"
        if !frame.isRTR {
            for idx in 0..<clampedDLC {
                line += String(format: "%02X", idx < frame.payload.count ? frame.payload[idx] : 0)
            }
        }
        return Data((line + "\r").utf8)
    }

    fileprivate static func hexNibble(_ ascii: UInt8) -> UInt8? {
        switch ascii {
        case 0x30...0x39: return ascii - 0x30
        case 0x41...0x46: return ascii - 0x41 + 10
        case 0x61...0x66: return ascii - 0x61 + 10
        default: return nil
        }
    }

    private static func parseHexUInt32(_ bytes: [UInt8], start: Int, count: Int) throws -> UInt32 {
        var value: UInt32 = 0
        for offset in 0..<count {
            guard let nibble = hexNibble(bytes[start + offset]) else { throw OpenCANError.message("Invalid hex CAN ID") }
            value = (value << 4) | UInt32(nibble)
        }
        return value
    }
}

/// GVRET binary `0xF1 0x00` parser supporting SavvyCAN timestamped (`12+dlc`) and compact (`8+dlc`) layouts.
public enum OpenCANGVRETCodec {
    public static func decode(_ data: Data, layout: OpenCANGVRETLayout = .auto) throws -> OpenCANFrame {
        let bytes = [UInt8](data)
        guard bytes.count >= 8, bytes[0] == 0xF1, bytes[1] == 0x00 else { throw OpenCANError.message("Invalid GVRET header") }
        switch layout {
        case .timestamped: return try decodeTimestamped(bytes)
        case .compact: return try decodeCompact(bytes)
        case .auto:
            if let tsFrame = try? decodeTimestamped(bytes) { return tsFrame }
            return try decodeCompact(bytes)
        }
    }

    public static func encodeTimestamped(_ frame: OpenCANFrame, timestampUs: UInt32 = 0) -> Data {
        let dlc = min(8, max(0, frame.dlc))
        let bus = min(15, max(0, frame.bus))
        let rawID = (frame.canID & (frame.isExtended ? 0x1FFF_FFFF : 0x7FF)) | (frame.isExtended ? 0x8000_0000 : 0)
        var out: [UInt8] = [0xF1, 0x00]
        appendLEUInt32(timestampUs, to: &out); appendLEUInt32(rawID, to: &out)
        out.append(UInt8(((bus & 0x0F) << 4) | (dlc & 0x0F)))
        for idx in 0..<dlc { out.append(idx < frame.payload.count ? frame.payload[idx] : 0) }
        out.append(0x00)
        return Data(out)
    }

    public static func encodeCompact(_ frame: OpenCANFrame) -> Data {
        let dlc = min(8, max(0, frame.dlc))
        let rawID = (frame.canID & (frame.isExtended ? 0x1FFF_FFFF : 0x7FF)) | (frame.isExtended ? 0x8000_0000 : 0)
        var out: [UInt8] = [0xF1, 0x00]
        appendLEUInt32(rawID, to: &out)
        out.append(UInt8(min(15, max(0, frame.bus)))); out.append(UInt8(dlc))
        for idx in 0..<dlc { out.append(idx < frame.payload.count ? frame.payload[idx] : 0) }
        return Data(out)
    }

    fileprivate static func decodeTimestamped(_ bytes: [UInt8]) throws -> OpenCANFrame {
        guard bytes.count >= 12 else { throw OpenCANError.message("GVRET timestamped too short") }
        let ts = leUInt32(bytes, offset: 2)
        let (canID, isExtended) = try parseRawID(leUInt32(bytes, offset: 6))
        let packed = bytes[10]
        let dlc = Int(packed & 0x0F)
        let bus = Int((packed >> 4) & 0x0F)
        guard dlc <= 8, bytes.count == 12 + dlc, bytes[11 + dlc] == 0x00 else {
            throw OpenCANError.message("GVRET timestamped frame invalid")
        }
        return OpenCANFrame(canID: canID, isExtended: isExtended, bus: bus, dlc: dlc, payload: Array(bytes[11..<(11 + dlc)]), timestampUs: ts, protocolSource: .gvretBinary)
    }

    fileprivate static func decodeCompact(_ bytes: [UInt8]) throws -> OpenCANFrame {
        guard bytes.count >= 8 else { throw OpenCANError.message("GVRET compact too short") }
        let (canID, isExtended) = try parseRawID(leUInt32(bytes, offset: 2))
        let bus = Int(bytes[6]); let dlc = Int(bytes[7])
        guard bus <= 0x0F, dlc <= 8, bytes.count == 8 + dlc else {
            throw OpenCANError.message("GVRET compact frame invalid")
        }
        return OpenCANFrame(canID: canID, isExtended: isExtended, bus: bus, dlc: dlc, payload: Array(bytes[8..<(8 + dlc)]), protocolSource: .gvretBinary)
    }

    fileprivate static func parseRawID(_ rawID: UInt32) throws -> (canID: UInt32, isExtended: Bool) {
        let isExtended = (rawID & 0x8000_0000) != 0
        if isExtended {
            guard (rawID & 0x6000_0000) == 0 else { throw OpenCANError.message("Invalid ext CAN ID") }
            return (rawID & 0x1FFF_FFFF, true)
        }
        guard (rawID & 0x7FFF_F800) == 0 else { throw OpenCANError.message("Invalid std CAN ID") }
        return (rawID & 0x7FF, false)
    }

    fileprivate static func leUInt32(_ bytes: [UInt8], offset: Int) -> UInt32 {
        UInt32(bytes[offset]) | (UInt32(bytes[offset + 1]) << 8)
            | (UInt32(bytes[offset + 2]) << 16) | (UInt32(bytes[offset + 3]) << 24)
    }

    private static func appendLEUInt32(_ value: UInt32, to buffer: inout [UInt8]) {
        buffer.append(UInt8(value & 0xFF)); buffer.append(UInt8((value >> 8) & 0xFF))
        buffer.append(UInt8((value >> 16) & 0xFF)); buffer.append(UInt8((value >> 24) & 0xFF))
    }
}

// MARK: - Bounded MTU Stream Assembler

/// Bounded `[UInt8]` stream assembler supporting fragmented SLCAN ASCII and GVRET binary frames.
public final class OpenCANFrameAssembler: @unchecked Sendable {
    public static let maxBufferBytes = 4096
    public static let maxSLCANLineBytes = 32

    private let lock = NSLock()
    private var buffer: [UInt8] = []
    private var frameProtocol: OpenCANFrameProtocol
    private var gvretLayout: OpenCANGVRETLayout

    public init(frameProtocol: OpenCANFrameProtocol = .auto, gvretLayout: OpenCANGVRETLayout = .auto) {
        self.frameProtocol = frameProtocol
        self.gvretLayout = gvretLayout
    }

    public func configure(frameProtocol: OpenCANFrameProtocol, gvretLayout: OpenCANGVRETLayout) {
        lock.withLock { self.frameProtocol = frameProtocol; self.gvretLayout = gvretLayout }
    }

    public func reset() { lock.withLock { buffer.removeAll(keepingCapacity: false) } }

    public func feed(_ data: Data) -> [OpenCANFrame] {
        let incoming = [UInt8](data)
        guard !incoming.isEmpty else { return [] }
        return lock.withLock {
            buffer.append(contentsOf: incoming)
            if buffer.count > Self.maxBufferBytes { buffer.removeFirst(buffer.count - Self.maxBufferBytes) }

            var out: [OpenCANFrame] = []
            while !buffer.isEmpty {
                let first = buffer[0]
                if first == 0x0D || first == 0x0A || first == 0x20 || first == 0x09 {
                    buffer.removeFirst(); continue
                }
                if first == 0xF1 && frameProtocol != .slcan {
                    guard buffer.count >= 2 else { break }
                    guard buffer[1] == 0x00 else { buffer.removeFirst(); continue }
                    switch tryDecodeGVRETPrefix() {
                    case .decoded(let frame, let consumed): out.append(frame); buffer.removeFirst(consumed)
                    case .needMoreBytes: return out
                    case .invalid: buffer.removeFirst()
                    }
                    continue
                }
                if isSLCANStart(first) && frameProtocol != .gvretBinary {
                    if let eolIdx = buffer.firstIndex(where: { $0 == 0x0D || $0 == 0x0A }) {
                        if eolIdx <= Self.maxSLCANLineBytes,
                           let frame = try? OpenCANSLCANCodec.decode(Data(buffer[0..<eolIdx])) {
                            out.append(frame); buffer.removeFirst(eolIdx + 1)
                        } else {
                            buffer.removeFirst()
                        }
                        continue
                    } else {
                        if buffer.count > Self.maxSLCANLineBytes || hasNonHexSLCANBody(in: buffer) {
                            buffer.removeFirst(); continue
                        }
                        break
                    }
                }
                buffer.removeFirst()
            }
            return out
        }
    }

    private enum GVRETOutcome { case decoded(OpenCANFrame, Int), needMoreBytes, invalid }

    private func tryDecodeGVRETPrefix() -> GVRETOutcome {
        switch gvretLayout {
        case .timestamped: return tryTimestampedPrefix()
        case .compact: return tryCompactPrefix()
        case .auto:
            let tsResult = tryTimestampedPrefix()
            switch tsResult {
            case .decoded, .needMoreBytes: return tsResult
            case .invalid: return tryCompactPrefix()
            }
        }
    }

    private func tryTimestampedPrefix() -> GVRETOutcome {
        guard buffer.count >= 10 else { return .needMoreBytes }
        guard (try? OpenCANGVRETCodec.parseRawID(OpenCANGVRETCodec.leUInt32(buffer, offset: 6))) != nil else { return .invalid }
        guard buffer.count >= 11 else { return .needMoreBytes }
        let dlc = Int(buffer[10] & 0x0F)
        guard dlc <= 8 else { return .invalid }
        let total = 12 + dlc
        guard buffer.count >= total else { return .needMoreBytes }
        guard let frame = try? OpenCANGVRETCodec.decodeTimestamped(Array(buffer[0..<total])) else { return .invalid }
        return .decoded(frame, total)
    }

    private func tryCompactPrefix() -> GVRETOutcome {
        guard buffer.count >= 8 else { return .needMoreBytes }
        guard (try? OpenCANGVRETCodec.parseRawID(OpenCANGVRETCodec.leUInt32(buffer, offset: 2))) != nil else { return .invalid }
        let bus = Int(buffer[6]); let dlc = Int(buffer[7])
        guard bus <= 0x0F, dlc <= 8 else { return .invalid }
        let total = 8 + dlc
        guard buffer.count >= total else { return .needMoreBytes }
        guard let frame = try? OpenCANGVRETCodec.decodeCompact(Array(buffer[0..<total])) else { return .invalid }
        return .decoded(frame, total)
    }

    private func isSLCANStart(_ byte: UInt8) -> Bool { byte == 0x74 || byte == 0x54 || byte == 0x72 || byte == 0x52 }
    private func hasNonHexSLCANBody(in buf: [UInt8]) -> Bool {
        guard buf.count >= 2 else { return false }
        for idx in 1..<buf.count where OpenCANSLCANCodec.hexNibble(buf[idx]) == nil { return true }
        return false
    }
}

// MARK: - Telemetry State & DBC Decoder (`standardLEV` + `custom`)

public struct OpenCANTelemetryState: Equatable, Sendable {
    public var mainPowerOn: Bool?
    public var controllerGear: Int?
    public var vehicleStatusRaw: UInt16?
    public var speedKmh: Double?
    public var motorRPM: Int?
    public var estimatedRangeKm: Double?
    public var batteryVoltageVolts: Double?
    public var lineCurrentAmps: Double?
    public var batteryPercent: Double?
    public var powerWatts: Double?
    public var controllerTempC: Double?
    public var motorTempC: Double?
    public var controllerFaultFlags: UInt32?
    public var tirePressure: TirePressureReading?
    public var lastUpdatedUptime: TimeInterval = 0
    public var framesDecoded: Int = 0
    public var validFramesReceived: Int = 0
    public var lastFrameProtocol: OpenCANFrameProtocol?

    public init() {}

    public mutating func clearLiveReadings() {
        mainPowerOn = nil; controllerGear = nil; vehicleStatusRaw = nil
        speedKmh = nil; motorRPM = nil; estimatedRangeKm = nil
        batteryVoltageVolts = nil; lineCurrentAmps = nil; batteryPercent = nil; powerWatts = nil
        controllerTempC = nil; motorTempC = nil; controllerFaultFlags = nil; tirePressure = nil
        lastUpdatedUptime = 0
    }

    @discardableResult
    public mutating func applyFrame(
        _ frame: OpenCANFrame, preset: OpenCANDbcPreset = .standardLEV,
        signalMap: OpenCANSignalMap = .standardLEVDefault, defaultBigEndian: Bool = false, nowUptime: TimeInterval = 0
    ) -> Bool {
        validFramesReceived += 1
        lastFrameProtocol = frame.protocolSource
        guard !frame.isRTR else { return false }

        let activeMap = (preset == .standardLEV) ? OpenCANSignalMap.standardLEVDefault : signalMap
        let bytes = frame.payload
        var matchedAny = false

        func eval(_ rule: OpenCANSignalRule?) -> Double? {
            guard let rule, rule.matches(frame: frame) else { return nil }
            return rule.extractValue(from: bytes, defaultBigEndian: defaultBigEndian)
        }

        if activeMap.ignition.matches(frame: frame),
           let raw = activeMap.ignition.extractRawUnsigned(from: bytes, defaultBigEndian: defaultBigEndian) {
            mainPowerOn = (raw & (activeMap.ignition.ignitionBitMask ?? 0x01)) != 0
            matchedAny = true
        }
        if let v = eval(activeMap.gear) { controllerGear = Int(v.rounded()); matchedAny = true }
        if let v = eval(activeMap.vehicleStatus) { vehicleStatusRaw = UInt16(clamping: Int(v.rounded())); matchedAny = true }
        if let v = eval(activeMap.speedKmh) { speedKmh = v; matchedAny = true }
        if let v = eval(activeMap.motorRPM) { motorRPM = Int(v.rounded()); matchedAny = true }
        if let v = eval(activeMap.estimatedRangeKm) { estimatedRangeKm = v; matchedAny = true }

        var updatedElectrical = false
        if let v = eval(activeMap.batteryVoltageVolts) { batteryVoltageVolts = v; updatedElectrical = true; matchedAny = true }
        if let v = eval(activeMap.lineCurrentAmps) { lineCurrentAmps = v; updatedElectrical = true; matchedAny = true }
        if updatedElectrical, let v = batteryVoltageVolts, let a = lineCurrentAmps {
            let watts = v * a
            if watts.isFinite, (-100_000.0...100_000.0).contains(watts) { powerWatts = watts }
        }
        if let v = eval(activeMap.batteryPercent) { batteryPercent = v; matchedAny = true }
        if let v = eval(activeMap.controllerTempC) { controllerTempC = v; matchedAny = true }
        if let v = eval(activeMap.motorTempC) { motorTempC = v; matchedAny = true }
        if let v = eval(activeMap.controllerFaultFlags) {
            let rounded = v.rounded()
            if rounded >= 0 && rounded <= Double(UInt32.max) { controllerFaultFlags = UInt32(rounded); matchedAny = true }
        }

        var tpms = tirePressure ?? TirePressureReading()
        var tpmsUpdated = false
        if let v = eval(activeMap.frontTirePressureBar) { tpms.frontPressureBar = v; tpmsUpdated = true }
        if let v = eval(activeMap.frontTireTempC) { tpms.frontTemperatureC = v; tpmsUpdated = true }
        if let v = eval(activeMap.rearTirePressureBar) { tpms.rearPressureBar = v; tpmsUpdated = true }
        if let v = eval(activeMap.rearTireTempC) { tpms.rearTemperatureC = v; tpmsUpdated = true }
        if tpmsUpdated && tpms.hasSamples { tirePressure = tpms; matchedAny = true }

        if matchedAny { framesDecoded += 1; lastUpdatedUptime = nowUptime }
        return matchedAny
    }
}
