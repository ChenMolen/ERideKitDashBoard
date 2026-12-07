import Foundation
import ERideDomain

/// Errors raised when loading or decoding bundled E2E test fixtures.
public enum FixtureLoaderError: Error, LocalizedError, Equatable, Sendable {
    case missingFixture(String)
    case invalidUTF8(String)
    case invalidHex(String)

    public var errorDescription: String? {
        switch self {
        case .missingFixture(let name):
            return "Missing bundled E2E fixture: \(name)"
        case .invalidUTF8(let name):
            return "E2E fixture is not valid UTF-8: \(name)"
        case .invalidHex(let hex):
            return "Invalid hexadecimal fixture payload (length \(hex.count))"
        }
    }
}

/// Decoded JSON shape for `legacy_ninebot_credential.json` and `legacy_ninebot_unknown_nus.json`.
public struct LegacyCredentialJSONFixture: Codable, Equatable, Sendable {
    public var sn: String
    public var pwd: String
    public var btName: String
    public var authParam: String
    public var advVersion: Int
    public var model: Int
    public var ident: String
    public var nusChannel: String
    public var bleBoard: Int
    public var createdAt: String
    public var tool: String

    public enum CodingKeys: String, CodingKey {
        case sn
        case pwd
        case btName = "bt_name"
        case authParam = "auth_param"
        case advVersion = "adv_version"
        case model
        case ident
        case nusChannel = "nus_channel"
        case bleBoard = "ble_board"
        case createdAt = "created_at"
        case tool
    }
}

/// Decoded JSON shape for `lingbo_real_frames.json`.
public struct LingboRealFramesFixture: Codable, Equatable, Sendable {
    public struct Frame1Expected: Codable, Equatable, Sendable {
        public var byteCount: Int
        public var rpm: Int
        public var vdc: Double
        public var idc: Double
        public var ecuTemp: Double
        public var motorTemp: Double
        public var phaseSq: Int
        public var gear: Int
        public var faultFlags: UInt32
        public var rawByte26: UInt8
        public var rawByte27: UInt8
    }

    public struct Frame2Expected: Codable, Equatable, Sendable {
        public var byteCount: Int
        public var rpm: Int
        public var vdc: Double
        public var idc: Double
        public var ecuTemp: Double
        public var motorTemp: Double
        public var phaseSq: Int
        public var gear: Int
        public var faultFlags: UInt32
    }

    public struct CoeffExpected: Codable, Equatable, Sendable {
        public var byteCount: Int
        public var iBase: Int
        public var vBaseVolts: Double
    }

    public struct ReadOnlyCommandExpected: Codable, Equatable, Sendable {
        public var name: String
        public var hex: String
    }

    public var source: String
    public var realFrame1Hex: String
    public var realFrame1Expected: Frame1Expected
    public var realFrame2Hex: String
    public var realFrame2Expected: Frame2Expected
    public var realCoeffHex: String
    public var realCoeffExpected: CoeffExpected
    public var readOnlyCommands: [String: ReadOnlyCommandExpected]

    public func realFrame1Data() throws -> Data {
        try FixtureLoader.decodeHex(realFrame1Hex)
    }

    public func realFrame2Data() throws -> Data {
        try FixtureLoader.decodeHex(realFrame2Hex)
    }

    public func realCoeffData() throws -> Data {
        try FixtureLoader.decodeHex(realCoeffHex)
    }

    public func readOnlyCommandData(forKey key: String) throws -> Data? {
        guard let entry = readOnlyCommands[key] else { return nil }
        return try FixtureLoader.decodeHex(entry.hex)
    }
}

/// Loads raw bytes, UTF-8 text, and typed JSON models from `Bundle.module` fixtures.
public enum FixtureLoader {
    public static func loadData(named filename: String) throws -> Data {
        guard let url = E2ETestSupportInfo.fixtureURL(named: filename) else {
            throw FixtureLoaderError.missingFixture(filename)
        }
        return try Data(contentsOf: url)
    }

    public static func loadString(named filename: String) throws -> String {
        let data = try loadData(named: filename)
        guard let string = String(data: data, encoding: .utf8) else {
            throw FixtureLoaderError.invalidUTF8(filename)
        }
        return string
    }

    public static func decodeJSON<T: Decodable>(
        _ type: T.Type,
        named filename: String,
        decoder: JSONDecoder = JSONDecoder()
    ) throws -> T {
        let data = try loadData(named: filename)
        return try decoder.decode(T.self, from: data)
    }

    public static func decodeHex(_ hex: String) throws -> Data {
        let cleaned = hex.filter { !$0.isWhitespace }
        guard cleaned.count.isMultiple(of: 2) else {
            throw FixtureLoaderError.invalidHex(hex)
        }
        var bytes: [UInt8] = []
        bytes.reserveCapacity(cleaned.count / 2)
        var index = cleaned.startIndex
        while index < cleaned.endIndex {
            let nextIndex = cleaned.index(index, offsetBy: 2)
            let slice = cleaned[index..<nextIndex]
            guard let byte = UInt8(slice, radix: 16) else {
                throw FixtureLoaderError.invalidHex(hex)
            }
            bytes.append(byte)
            index = nextIndex
        }
        return Data(bytes)
    }

    // MARK: - Canonical Fixture Helpers

    public static func legacyLingboRideHistoryData() throws -> Data {
        try loadData(named: "legacy_lingbo_ride_history.json")
    }

    public static func loadLegacyLingboRideHistory() throws -> [RideSessionRecord] {
        try decodeJSON([RideSessionRecord].self, named: "legacy_lingbo_ride_history.json")
    }

    public static func legacyNinebotCredentialData() throws -> Data {
        try loadData(named: "legacy_ninebot_credential.json")
    }

    public static func loadLegacyNinebotCredential() throws -> LegacyCredentialJSONFixture {
        try decodeJSON(LegacyCredentialJSONFixture.self, named: "legacy_ninebot_credential.json")
    }

    public static func legacyNinebotUnknownNUSData() throws -> Data {
        try loadData(named: "legacy_ninebot_unknown_nus.json")
    }

    public static func loadLegacyNinebotUnknownNUS() throws -> LegacyCredentialJSONFixture {
        try decodeJSON(LegacyCredentialJSONFixture.self, named: "legacy_ninebot_unknown_nus.json")
    }

    public static func lingboRealFramesData() throws -> Data {
        try loadData(named: "lingbo_real_frames.json")
    }

    public static func loadLingboRealFrames() throws -> LingboRealFramesFixture {
        try decodeJSON(LingboRealFramesFixture.self, named: "lingbo_real_frames.json")
    }

    // MARK: - Phase 2 Fixture Helpers

    public static func loadM365Frames() throws -> M365FramesFixture {
        try decodeJSON(M365FramesFixture.self, named: "m365_frames.json")
    }

    public static func loadOpenCANFrames() throws -> OpenCANFramesFixture {
        try decodeJSON(OpenCANFramesFixture.self, named: "opencan_frames.json")
    }

    public static func loadZeehoPXCFrames() throws -> ZeehoPXCFramesFixture {
        try decodeJSON(ZeehoPXCFramesFixture.self, named: "zeeho_pxc_frames.json")
    }

    public static func loadOpenCastVectors() throws -> OpenCastVectorsFixture {
        try decodeJSON(OpenCastVectorsFixture.self, named: "opencast_vectors.json")
    }

    public static func loadFarDriverFrames() throws -> FarDriverFramesFixture {
        try decodeJSON(FarDriverFramesFixture.self, named: "fardriver_frames.json")
    }

    public static func loadJKBMSFrames() throws -> JKBMSFramesFixture {
        try decodeJSON(JKBMSFramesFixture.self, named: "jkbms_frames.json")
    }

    public static func loadANTBMSFrames() throws -> ANTBMSFramesFixture {
        try decodeJSON(ANTBMSFramesFixture.self, named: "antbms_frames.json")
    }

    public static func loadDalyBMSFrames() throws -> DalyBMSFramesFixture {
        try decodeJSON(DalyBMSFramesFixture.self, named: "dalybms_frames.json")
    }
}

// MARK: - Phase 2 Codable Fixture Models

public struct M365FramesFixture: Codable, Equatable, Sendable {
    public struct ValidFrames: Codable, Equatable, Sendable {
        public struct ESCB0: Codable, Equatable, Sendable {
            public var hex: String
            public var expectedSpeedKmh: Double
            public var expectedBatteryPercent: Double
            public var expectedControllerTempC: Double
            public var expectedGear: Int
            public var expectedOdometerMeters: UInt32
            public var expectedMainPowerOn: Bool
        }
        public struct BMS34: Codable, Equatable, Sendable {
            public var hex: String
            public var expectedBatteryVoltageVolts: Double
        }
        public struct BMS33: Codable, Equatable, Sendable {
            public var hex: String
            public var expectedLineCurrentAmps: Double
        }
        public struct BMS32: Codable, Equatable, Sendable {
            public var hex: String
            public var expectedBatteryPercent: Double
        }
        public struct ESC26: Codable, Equatable, Sendable {
            public var hex: String
            public var expectedSpeedKmh: Double
        }

        public var classic55AA_escB0: ESCB0
        public var classic55AA_bms34_voltage: BMS34
        public var classic55AA_bms33_current: BMS33
        public var extended5AA5_bms32_percent: BMS32
        public var extended5AA5_esc26_speed: ESC26
    }

    public struct InvalidAndRejected: Codable, Equatable, Sendable {
        public var badChecksumHex: String
        public var truncatedHex: String
        public var forbiddenWrite0x03Hex: String
        public var forbiddenMiAuth0x5CHex: String
        public var ninebotEnc2ManufacturerHex: String
    }

    public var source: String
    public var validFrames: ValidFrames
    public var readOnlyCommands: [String: String]
    public var invalidAndRejected: InvalidAndRejected
}

public struct OpenCANFramesFixture: Codable, Equatable, Sendable {
    public struct SLCAN: Codable, Equatable, Sendable {
        public var ignition100: String
        public var speed101: String
        public var battery102: String
        public var extendedSample: String
        public var expectedSpeedKmh: Double
        public var expectedMotorRPM: Int
        public var expectedRangeKm: Double
        public var expectedBatteryVoltageVolts: Double
        public var expectedLineCurrentAmps: Double
        public var expectedBatteryPercent: Double
        public var expectedGear: Int
    }

    public struct GVRET: Codable, Equatable, Sendable {
        public var timestampedIgnition100Hex: String
        public var timestampedSpeed101Hex: String
        public var timestampedTemp103Hex: String
        public var timestampedTPMS104Hex: String
        public var compactBattery102Hex: String
        public var expectedFrontTireBar: Double
        public var expectedRearTireBar: Double
        public var expectedControllerTempC: Double
        public var expectedMotorTempC: Double
        public var expectedFaultFlags: UInt32
    }

    public struct InvalidAndRejected: Codable, Equatable, Sendable {
        public var invalidHexSLCAN: String
        public var invalidDLCSLCAN: String
        public var truncatedGVRETHex: String
        public var forbiddenWriteSLCAN: String
    }

    public var source: String
    public var slcan: SLCAN
    public var gvret: GVRET
    public var invalidAndRejected: InvalidAndRejected
}

public struct ZeehoPXCFramesFixture: Codable, Equatable, Sendable {
    public struct InvalidAndMalformed: Codable, Equatable, Sendable {
        public var truncatedCapabilityHex: String
        public var unknownCommandHex: String
        public var badCRC32Hex: String
        public var wrongSubnetIP: String
    }

    public var source: String
    public var probeRequestHex: String
    public var probeReplyHex: String
    public var authAckHex: String
    public var heartbeatHex: String
    public var capability848x480Hex: String
    public var capability1024x600Hex: String
    public var framePullRequestHex: String
    public var framePullResponseHex: String
    public var invalidAndMalformed: InvalidAndMalformed
}

public struct OpenCastVectorsFixture: Codable, Equatable, Sendable {
    public struct WebSocketKeyPair: Codable, Equatable, Sendable {
        public var key: String
        public var expectedAccept: String
    }

    public struct InvalidRequests: Codable, Equatable, Sendable {
        public var missingWebSocketKey: String
        public var nonGetMethod: String
        public var malformedHeader: String
    }

    public var source: String
    public var defaultPort: UInt16
    public var previewServerPort: UInt16
    public var websocketKeyPairs: [WebSocketKeyPair]
    public var sampleJPEGBytesHex: String
    public var serverBinaryFrameHex: String
    public var serverPongFrameHex: String
    public var serverCloseFrameHex: String
    public var validWSUpgradeRequest: String
    public var validMJPEGRequest: String
    public var invalidRequests: InvalidRequests
}

public struct FarDriverFramesFixture: Codable, Equatable, Sendable {
    public struct TelemetryFrames: Codable, Equatable, Sendable {
        public var e2SpeedGearHex: String
        public var e8VoltageCurrentHex: String
        public var eePhaseCurrentHex: String
        public var d6ControllerTempHex: String
        public var f4MotorTempSocHex: String
        public var expectedMotorRPM: Int
        public var expectedGear: Int
        public var expectedBusVoltageVolts: Double
        public var expectedLineCurrentAmps: Double
        public var expectedControllerTempC: Double
        public var expectedMotorTempC: Double
        public var expectedBatteryPercent: Double
    }

    public struct AutoParamFrames: Codable, Equatable, Sendable {
        public var addr12PolePairsHex: String
        public var addrA0ModelPrefixHex: String
        public var addrD0GeometryHex: String
        public var expectedPolePairs: Int
        public var expectedModelName: String
        public var expectedGearRatio: Double
    }

    public struct InvalidAndRejected: Codable, Equatable, Sendable {
        public var badCRC16Hex: String
        public var truncated15BHex: String
        public var forbiddenWriteCmdHex: String
    }

    public var source: String
    public var telemetryFrames: TelemetryFrames
    public var autoParamFrames: AutoParamFrames
    public var keepaliveCommandHex: String
    public var invalidAndRejected: InvalidAndRejected
}

public struct JKBMSFramesFixture: Codable, Equatable, Sendable {
    public struct Expected24S: Codable, Equatable, Sendable {
        public var packVoltageVolts: Double
        public var dischargeCurrentAmps: Double
        public var socPercent: Double
        public var temp1C: Double
        public var mosTempC: Double
        public var deltaCellVolts: Double
        public var activeCellCount: Int
    }

    public struct Expected32S: Codable, Equatable, Sendable {
        public var packVoltageVolts: Double
        public var dischargeCurrentAmps: Double
        public var socPercent: Double
        public var activeCellCount: Int
    }

    public struct InvalidAndRejected: Codable, Equatable, Sendable {
        public var badSum8Hex: String
        public var truncated299BHex: String
        public var forbiddenMOSWriteHex: String
    }

    public var source: String
    public var readCommands: [String: String]
    public var cellInfo24SHex: String
    public var cellInfo24SMTUChunksHex: [String]
    public var expected24S: Expected24S
    public var cellInfo32SHex: String
    public var expected32S: Expected32S
    public var invalidAndRejected: InvalidAndRejected
}

public struct ANTBMSFramesFixture: Codable, Equatable, Sendable {
    public struct ExpectedMetrics: Codable, Equatable, Sendable {
        public var packVoltageVolts: Double
        public var dischargeCurrentAmps: Double
        public var socPercent: Double
        public var mosfetTempC: Double?
        public var cellCount: Int
    }

    public struct InvalidAndRejected: Codable, Equatable, Sendable {
        public var badCRC16Hex: String
        public var missingTrailerHex: String
        public var badLegacySum16Hex: String
        public var forbiddenWrite0x51Hex: String
    }

    public var source: String
    public var readCommands: [String: String]
    public var status7EA1Hex: String
    public var expected7EA1: ExpectedMetrics
    public var legacy140Hex: String
    public var expectedLegacy: ExpectedMetrics
    public var invalidAndRejected: InvalidAndRejected
}

public struct DalyBMSFramesFixture: Codable, Equatable, Sendable {
    public struct A5Responses: Codable, Equatable, Sendable {
        public var cmd0x90Hex: String
        public var cmd0x91Hex: String
        public var cmd0x92Hex: String
        public var cmd0x93Hex: String
        public var cmd0x94Hex: String
        public var cmd0x95Hex: String
        public var expectedPackVoltageVolts: Double
        public var expectedDischargeCurrentAmps: Double
        public var expectedSocPercent: Double
        public var expectedMaxCellVolts: Double
        public var expectedMinCellVolts: Double
        public var expectedMaxTempC: Double
    }

    public struct ExpectedModbus: Codable, Equatable, Sendable {
        public var packVoltageVolts: Double
        public var dischargeCurrentAmps: Double
        public var socPercent: Double
        public var cellCount: Int
    }

    public struct InvalidAndRejected: Codable, Equatable, Sendable {
        public var badSum8Hex: String
        public var badModbusCRC16Hex: String
        public var shortFrameHex: String
        public var forbidden0xD9WriteHex: String
        public var forbidden0xDAWriteHex: String
        public var forbidden0x21WriteHex: String
        public var forbidden0x50WriteHex: String
    }

    public var source: String
    public var readCommands: [String: String]
    public var a5Responses: A5Responses
    public var modbusResponseHex: String
    public var expectedModbus: ExpectedModbus
    public var invalidAndRejected: InvalidAndRejected
}
