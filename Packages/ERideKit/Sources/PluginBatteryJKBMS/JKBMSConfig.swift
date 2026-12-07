// SPDX-License-Identifier: GPL-3.0-or-later
// Clean-room JK / Jikong Smart BMS configuration model for ERideKitDashBoard.

import ERideDomain
import Foundation

/// Per-vehicle configuration persisted under `VehicleProfile.pluginConfigs[JKBMSDriver.pluginID]`.
public struct JKBMSConfig: Codable, Equatable, Sendable {
    public var autoConnect: Bool
    public var protocolVariant: JKBMSProtocolVariant
    public var pollIntervalMs: Int
    public var pollCellInfoOnTimer: Bool
    public var whitelistedNameKeywords: [String]
    public var boundPeripheralName: String?

    public enum CodingKeys: String, CodingKey {
        case autoConnect
        case protocolVariant
        case pollIntervalMs
        case pollCellInfoOnTimer
        case whitelistedNameKeywords
        case boundPeripheralName
    }

    public init(
        autoConnect: Bool = true,
        protocolVariant: JKBMSProtocolVariant = .auto,
        pollIntervalMs: Int = 1000,
        pollCellInfoOnTimer: Bool = true,
        whitelistedNameKeywords: [String] = [],
        boundPeripheralName: String? = nil
    ) {
        self.autoConnect = autoConnect
        self.protocolVariant = protocolVariant
        self.pollIntervalMs = Self.clampPollInterval(pollIntervalMs)
        self.pollCellInfoOnTimer = pollCellInfoOnTimer
        self.whitelistedNameKeywords = Self.sanitizeKeywords(whitelistedNameKeywords)
        self.boundPeripheralName = Self.sanitizeOptionalName(boundPeripheralName)
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.autoConnect = (try? container.decodeIfPresent(Bool.self, forKey: .autoConnect)) ?? true
        self.protocolVariant = (try? container.decodeIfPresent(JKBMSProtocolVariant.self, forKey: .protocolVariant)) ?? .auto
        let rawPoll = (try? container.decodeIfPresent(Int.self, forKey: .pollIntervalMs)) ?? 1000
        self.pollIntervalMs = Self.clampPollInterval(rawPoll)
        self.pollCellInfoOnTimer = (try? container.decodeIfPresent(Bool.self, forKey: .pollCellInfoOnTimer)) ?? true
        let rawKeywords = (try? container.decodeIfPresent([String].self, forKey: .whitelistedNameKeywords)) ?? []
        self.whitelistedNameKeywords = Self.sanitizeKeywords(rawKeywords)
        let rawBoundName = try? container.decodeIfPresent(String.self, forKey: .boundPeripheralName)
        self.boundPeripheralName = Self.sanitizeOptionalName(rawBoundName)
    }

    public static func decode(
        from profile: VehicleProfile,
        pluginID: String = JKBMSDriver.pluginID
    ) -> JKBMSConfig {
        guard let data = profile.pluginConfigs[pluginID],
              let decoded = decode(from: data) else {
            return JKBMSConfig()
        }
        return decoded
    }

    public static func decode(from data: Data) -> JKBMSConfig? {
        let bytes = [UInt8](data)
        guard !bytes.isEmpty else { return nil }
        return try? JSONDecoder().decode(JKBMSConfig.self, from: Data(bytes))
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
