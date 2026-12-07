// SPDX-License-Identifier: GPL-3.0-or-later
// Clean-room ANT Smart BMS configuration model for ERideKitDashBoard.

import ERideDomain
import Foundation

/// Wire protocol family selection for ANT Smart BMS.
public enum ANTBMSProtocolVariant: String, Codable, CaseIterable, Equatable, Sendable {
    case auto = "auto"
    case new7EA1 = "new_7ea1"
    case legacyAA55 = "legacy_aa55"

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = (try? container.decode(String.self)) ?? ""
        self = ANTBMSProtocolVariant(rawValue: raw) ?? .auto
    }
}

/// FFE0 GATT characteristic preset mapping so `GenericBatteryClient.sendCommand`
/// (`linkProfile.writeCharacteristicUUIDs.first`) targets the hardware's exact write/notify pair.
public enum ANTBMSCharacteristicPreset: String, Codable, CaseIterable, Equatable, Sendable {
    case ffe1Shared = "ffe1_shared"
    case ffe1NotifyFfe2Write = "ffe1_notify_ffe2_write"
    case ffe4NotifyFfe2Write = "ffe4_notify_ffe2_write"
    case ffe4NotifyFfe1Write = "ffe4_notify_ffe1_write"
    case ffe2Shared = "ffe2_shared"
    case ffe4Shared = "ffe4_shared"

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = (try? container.decode(String.self)) ?? ""
        self = ANTBMSCharacteristicPreset(rawValue: raw) ?? .ffe1Shared
    }

    public var notifyCharacteristicUUID: String {
        switch self {
        case .ffe1Shared, .ffe1NotifyFfe2Write:
            return ANTBMSProtocol.ffe1UUIDString
        case .ffe2Shared:
            return ANTBMSProtocol.ffe2UUIDString
        case .ffe4NotifyFfe2Write, .ffe4NotifyFfe1Write, .ffe4Shared:
            return ANTBMSProtocol.ffe4UUIDString
        }
    }

    public var writeCharacteristicUUID: String {
        switch self {
        case .ffe1Shared, .ffe4NotifyFfe1Write:
            return ANTBMSProtocol.ffe1UUIDString
        case .ffe1NotifyFfe2Write, .ffe4NotifyFfe2Write, .ffe2Shared:
            return ANTBMSProtocol.ffe2UUIDString
        case .ffe4Shared:
            return ANTBMSProtocol.ffe4UUIDString
        }
    }
}

/// Per-vehicle configuration persisted under `VehicleProfile.pluginConfigs[ANTBMSDriver.pluginID]`.
public struct ANTBMSConfig: Codable, Equatable, Sendable {
    public var autoConnect: Bool
    public var protocolVariant: ANTBMSProtocolVariant
    public var characteristicPreset: ANTBMSCharacteristicPreset
    public var pollIntervalMs: Int
    public var invertCurrentPolarity: Bool
    public var whitelistedNameKeywords: [String]
    public var boundPeripheralName: String?

    public enum CodingKeys: String, CodingKey {
        case autoConnect
        case protocolVariant
        case characteristicPreset
        case pollIntervalMs
        case invertCurrentPolarity
        case whitelistedNameKeywords
        case boundPeripheralName
    }

    public init(
        autoConnect: Bool = true,
        protocolVariant: ANTBMSProtocolVariant = .auto,
        characteristicPreset: ANTBMSCharacteristicPreset = .ffe1Shared,
        pollIntervalMs: Int = 1000,
        invertCurrentPolarity: Bool = false,
        whitelistedNameKeywords: [String] = [],
        boundPeripheralName: String? = nil
    ) {
        self.autoConnect = autoConnect
        self.protocolVariant = protocolVariant
        self.characteristicPreset = characteristicPreset
        self.pollIntervalMs = Self.clampPollInterval(pollIntervalMs)
        self.invertCurrentPolarity = invertCurrentPolarity
        self.whitelistedNameKeywords = Self.sanitizeKeywords(whitelistedNameKeywords)
        self.boundPeripheralName = Self.sanitizeOptionalName(boundPeripheralName)
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.autoConnect = (try? container.decodeIfPresent(Bool.self, forKey: .autoConnect)) ?? true
        self.protocolVariant = (try? container.decodeIfPresent(ANTBMSProtocolVariant.self, forKey: .protocolVariant)) ?? .auto
        self.characteristicPreset = (try? container.decodeIfPresent(ANTBMSCharacteristicPreset.self, forKey: .characteristicPreset)) ?? .ffe1Shared
        let rawPoll = (try? container.decodeIfPresent(Int.self, forKey: .pollIntervalMs)) ?? 1000
        self.pollIntervalMs = Self.clampPollInterval(rawPoll)
        self.invertCurrentPolarity = (try? container.decodeIfPresent(Bool.self, forKey: .invertCurrentPolarity)) ?? false
        let rawKeywords = (try? container.decodeIfPresent([String].self, forKey: .whitelistedNameKeywords)) ?? []
        self.whitelistedNameKeywords = Self.sanitizeKeywords(rawKeywords)
        let rawBoundName = try? container.decodeIfPresent(String.self, forKey: .boundPeripheralName)
        self.boundPeripheralName = Self.sanitizeOptionalName(rawBoundName)
    }

    public static func decode(
        from profile: VehicleProfile,
        pluginID: String = ANTBMSDriver.pluginID
    ) -> ANTBMSConfig {
        guard let data = profile.pluginConfigs[pluginID],
              let decoded = decode(from: data) else {
            return ANTBMSConfig()
        }
        return decoded
    }

    public static func decode(from data: Data) -> ANTBMSConfig? {
        let bytes = [UInt8](data)
        guard !bytes.isEmpty else { return nil }
        return try? JSONDecoder().decode(ANTBMSConfig.self, from: Data(bytes))
    }

    public func encodedData() -> Data? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try? encoder.encode(self)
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
