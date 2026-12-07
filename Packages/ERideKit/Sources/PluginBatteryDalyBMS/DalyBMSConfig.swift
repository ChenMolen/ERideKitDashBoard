// SPDX-License-Identifier: GPL-3.0-or-later
// Clean-room Daly Smart BMS configuration model for ERideKitDashBoard.

import ERideDomain
import Foundation

/// Wire protocol family selection for Daly Smart BMS (`0xA5` UART vs `0xD2` Modbus-RTU).
public enum DalyBMSProtocolVariant: String, Codable, CaseIterable, Equatable, Sendable {
    case auto = "auto"
    case classicA5 = "classic_a5"
    case modbusD2 = "modbus_d2"

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = (try? container.decode(String.self)) ?? ""
        self = DalyBMSProtocolVariant(rawValue: raw) ?? .auto
    }
}

/// Per-vehicle configuration persisted under `VehicleProfile.pluginConfigs[DalyBMSDriver.pluginID]`.
public struct DalyBMSConfig: Codable, Equatable, Sendable {
    public var autoConnect: Bool
    public var protocolVariant: DalyBMSProtocolVariant
    public var hostAddress: UInt8
    public var pollIntervalMs: Int
    public var pollExtendedFrames: Bool
    public var invertCurrentPolarity: Bool
    public var whitelistedNameKeywords: [String]
    public var boundPeripheralName: String?

    public enum CodingKeys: String, CodingKey {
        case autoConnect
        case protocolVariant
        case hostAddress
        case pollIntervalMs
        case pollExtendedFrames
        case invertCurrentPolarity
        case whitelistedNameKeywords
        case boundPeripheralName
    }

    public init(
        autoConnect: Bool = true,
        protocolVariant: DalyBMSProtocolVariant = .auto,
        hostAddress: UInt8 = 0x80,
        pollIntervalMs: Int = 1000,
        pollExtendedFrames: Bool = true,
        invertCurrentPolarity: Bool = false,
        whitelistedNameKeywords: [String] = [],
        boundPeripheralName: String? = nil
    ) {
        self.autoConnect = autoConnect
        self.protocolVariant = protocolVariant
        self.hostAddress = Self.sanitizeHostAddress(hostAddress)
        self.pollIntervalMs = Self.clampPollInterval(pollIntervalMs)
        self.pollExtendedFrames = pollExtendedFrames
        self.invertCurrentPolarity = invertCurrentPolarity
        self.whitelistedNameKeywords = Self.sanitizeKeywords(whitelistedNameKeywords)
        self.boundPeripheralName = Self.sanitizeOptionalName(boundPeripheralName)
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.autoConnect = (try? container.decodeIfPresent(Bool.self, forKey: .autoConnect)) ?? true
        self.protocolVariant = (try? container.decodeIfPresent(DalyBMSProtocolVariant.self, forKey: .protocolVariant)) ?? .auto
        let rawHost = (try? container.decodeIfPresent(UInt8.self, forKey: .hostAddress)) ?? 0x80
        self.hostAddress = Self.sanitizeHostAddress(rawHost)
        let rawPoll = (try? container.decodeIfPresent(Int.self, forKey: .pollIntervalMs)) ?? 1000
        self.pollIntervalMs = Self.clampPollInterval(rawPoll)
        self.pollExtendedFrames = (try? container.decodeIfPresent(Bool.self, forKey: .pollExtendedFrames)) ?? true
        self.invertCurrentPolarity = (try? container.decodeIfPresent(Bool.self, forKey: .invertCurrentPolarity)) ?? false
        let rawKeywords = (try? container.decodeIfPresent([String].self, forKey: .whitelistedNameKeywords)) ?? []
        self.whitelistedNameKeywords = Self.sanitizeKeywords(rawKeywords)
        let rawBoundName = try? container.decodeIfPresent(String.self, forKey: .boundPeripheralName)
        self.boundPeripheralName = Self.sanitizeOptionalName(rawBoundName)
    }

    public static func decode(
        from profile: VehicleProfile,
        pluginID: String = DalyBMSDriver.pluginID
    ) -> DalyBMSConfig {
        guard let data = profile.pluginConfigs[pluginID],
              let decoded = decode(from: data) else {
            return DalyBMSConfig()
        }
        return decoded
    }

    public static func decode(from data: Data) -> DalyBMSConfig? {
        let bytes = [UInt8](data)
        guard !bytes.isEmpty else { return nil }
        return try? JSONDecoder().decode(DalyBMSConfig.self, from: Data(bytes))
    }

    public func encodedData() -> Data? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try? encoder.encode(self)
    }

    private static func sanitizeHostAddress(_ value: UInt8) -> UInt8 {
        (value == 0x40 || value == 0x80) ? value : 0x80
    }

    private static func clampPollInterval(_ value: Int) -> Int {
        max(250, min(10_000, value))
    }

    private static func sanitizeKeywords(_ keywords: [String]) -> [String] {
        var result: [String] = []
        var seen = Set<String>()
        for raw in keywords {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            guard !trimmed.isEmpty, !seen.contains(trimmed) else { continue }
            seen.insert(trimmed)
            result.append(String(trimmed.prefix(32)))
            if result.count >= 16 {
                break
            }
        }
        return result
    }

    private static func sanitizeOptionalName(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }
}
