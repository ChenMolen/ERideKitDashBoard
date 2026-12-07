// SPDX-License-Identifier: GPL-3.0-or-later
// Clean-room FarDriver configuration model for ERideKitDashBoard.

import ERideDomain
import Foundation

/// Per-vehicle configuration persisted under `VehicleProfile.pluginConfigs[FarDriverControllerDriver.pluginID]`.
public struct FarDriverVehicleConfig: Codable, Equatable, Sendable {
    public var autoConnect: Bool
    public var isAlwaysPowered: Bool
    public var sendStatusKeepalive: Bool
    public var pollIntervalMs: Int
    public var polePairsOverride: Int?
    public var wheelDiameterInchesOverride: Double?
    public var gearRatioOverride: Double?
    public var whitelistedNameKeywords: [String]
    public var boundPeripheralName: String?

    public enum CodingKeys: String, CodingKey {
        case autoConnect
        case isAlwaysPowered
        case sendStatusKeepalive
        case pollIntervalMs
        case polePairsOverride
        case wheelDiameterInchesOverride
        case gearRatioOverride
        case whitelistedNameKeywords
        case boundPeripheralName
    }

    public init(
        autoConnect: Bool = true,
        isAlwaysPowered: Bool = false,
        sendStatusKeepalive: Bool = false,
        pollIntervalMs: Int = 500,
        polePairsOverride: Int? = nil,
        wheelDiameterInchesOverride: Double? = nil,
        gearRatioOverride: Double? = nil,
        whitelistedNameKeywords: [String] = [],
        boundPeripheralName: String? = nil
    ) {
        self.autoConnect = autoConnect
        self.isAlwaysPowered = isAlwaysPowered
        self.sendStatusKeepalive = sendStatusKeepalive
        self.pollIntervalMs = Self.clampPollInterval(pollIntervalMs)
        self.polePairsOverride = Self.clampPolePairs(polePairsOverride)
        self.wheelDiameterInchesOverride = Self.clampWheelDiameterInches(wheelDiameterInchesOverride)
        self.gearRatioOverride = Self.clampGearRatio(gearRatioOverride)
        self.whitelistedNameKeywords = Self.sanitizeKeywords(whitelistedNameKeywords)
        self.boundPeripheralName = Self.sanitizeOptionalName(boundPeripheralName)
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.autoConnect = (try? container.decodeIfPresent(Bool.self, forKey: .autoConnect)) ?? true
        self.isAlwaysPowered = (try? container.decodeIfPresent(Bool.self, forKey: .isAlwaysPowered)) ?? false
        self.sendStatusKeepalive = (try? container.decodeIfPresent(Bool.self, forKey: .sendStatusKeepalive)) ?? false
        let rawPoll = (try? container.decodeIfPresent(Int.self, forKey: .pollIntervalMs)) ?? 500
        self.pollIntervalMs = Self.clampPollInterval(rawPoll)
        let rawPolePairs = try? container.decodeIfPresent(Int.self, forKey: .polePairsOverride)
        self.polePairsOverride = Self.clampPolePairs(rawPolePairs)
        let rawWheelDiameter = try? container.decodeIfPresent(Double.self, forKey: .wheelDiameterInchesOverride)
        self.wheelDiameterInchesOverride = Self.clampWheelDiameterInches(rawWheelDiameter)
        let rawGearRatio = try? container.decodeIfPresent(Double.self, forKey: .gearRatioOverride)
        self.gearRatioOverride = Self.clampGearRatio(rawGearRatio)
        let rawKeywords = (try? container.decodeIfPresent([String].self, forKey: .whitelistedNameKeywords)) ?? []
        self.whitelistedNameKeywords = Self.sanitizeKeywords(rawKeywords)
        let rawBoundName = try? container.decodeIfPresent(String.self, forKey: .boundPeripheralName)
        self.boundPeripheralName = Self.sanitizeOptionalName(rawBoundName)
    }

    public static func decode(
        from profile: VehicleProfile,
        pluginID: String = FarDriverControllerDriver.pluginID
    ) -> FarDriverVehicleConfig {
        guard let data = profile.pluginConfigs[pluginID],
              let decoded = decode(from: data) else {
            return FarDriverVehicleConfig()
        }
        return decoded
    }

    public static func decode(from data: Data) -> FarDriverVehicleConfig? {
        let bytes = [UInt8](data)
        guard !bytes.isEmpty else { return nil }
        return try? JSONDecoder().decode(FarDriverVehicleConfig.self, from: Data(bytes))
    }

    public func encodedData() -> Data? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try? encoder.encode(self)
    }

    private static func clampPollInterval(_ value: Int) -> Int {
        max(100, min(2000, value))
    }

    private static func clampPolePairs(_ value: Int?) -> Int? {
        guard let value else { return nil }
        return max(1, min(64, value))
    }

    private static func clampWheelDiameterInches(_ value: Double?) -> Double? {
        guard let value, value.isFinite else { return nil }
        return max(4.0, min(40.0, value))
    }

    private static func clampGearRatio(_ value: Double?) -> Double? {
        guard let value, value.isFinite else { return nil }
        return max(0.1, min(20.0, value))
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
