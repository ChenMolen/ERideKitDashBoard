// SPDX-License-Identifier: GPL-3.0-or-later
// Clean-room Zeeho PXC display configuration derived from publicly documented PXC wire specs.

import ERideDomain
import Foundation

/// Documented Zeeho / PXC hardware screen presets mapped to `DashScreenProfile`.
public enum ZeehoScreenProfiles {
    public static let compact480x272 = DashScreenProfile(
        id: "display.zeeho.480x272", displayName: "极核 4.3 寸屏 (480×272)",
        width: 480, height: 272, insets: DashInsets(), floatingKeepout: nil, extraKeepouts: [],
        maxFps: 15, preferredBitrateBps: 800_000
    )

    public static let standard848x480 = DashScreenProfile(
        id: "display.zeeho.848x480", displayName: "极核 5 寸屏 (848×480)",
        width: 848, height: 480, insets: DashInsets(), floatingKeepout: nil, extraKeepouts: [],
        maxFps: 30, preferredBitrateBps: 1_500_000
    )

    public static let variant800x400 = DashScreenProfile(
        id: "display.zeeho.800x400", displayName: "极核 5 寸宽屏 (800×400)",
        width: 800, height: 400, insets: DashInsets(), floatingKeepout: nil, extraKeepouts: [],
        maxFps: 30, preferredBitrateBps: 2_000_000
    )

    public static let ae6_1024x484 = DashScreenProfile(
        id: "display.zeeho.1024x484", displayName: "极核 AE6 6.2 寸屏 (1024×484)",
        width: 1024, height: 484, insets: DashInsets(top: 46, left: 0, bottom: 0, right: 0),
        floatingKeepout: nil,
        extraKeepouts: [KeepoutZone(id: "zeeho_top_status_bar", anchor: .topBar, x: 0, y: 0, width: 1024, height: 46, label: "顶部状态栏")],
        maxFps: 30, preferredBitrateBps: 2_500_000
    )

    public static let wide1024x600 = DashScreenProfile(
        id: "display.zeeho.1024x600", displayName: "极核 7 寸宽屏 (1024×600)",
        width: 1024, height: 600, insets: DashInsets(), floatingKeepout: nil, extraKeepouts: [],
        maxFps: 60, preferredBitrateBps: 3_000_000
    )

    public static let allPresets: [DashScreenProfile] = [compact480x272, standard848x480, variant800x400, ae6_1024x484, wide1024x600]

    public static func resolve(id: String?) -> DashScreenProfile {
        switch id?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? "" {
        case "display.zeeho.480x272", "screen.480x272", "480x272": return compact480x272
        case "display.zeeho.848x480", "screen.848x480", "848x480": return standard848x480
        case "display.zeeho.800x400", "screen.800x400", "800x400": return variant800x400
        case "display.zeeho.1024x600", "screen.1024x600", "1024x600": return wide1024x600
        default: return ae6_1024x484
        }
    }
}

/// Lossy `Codable` non-secret configuration persisted under `VehicleProfile.pluginConfigs["display.zeeho_pxc"]`.
public struct ZeehoDisplayConfig: Codable, Equatable, Sendable {
    public static let defaultProbePort: UInt16 = 10930
    public static let defaultStreamPort: UInt16 = 10922
    public static let defaultAuxControlPort: UInt16 = 10711
    public static let defaultAuxStatusPort: UInt16 = 10710
    public static let defaultScreenProfileID: String = "display.zeeho.1024x484"
    public static let minBitrateBps: Int = 200_000
    public static let maxBitrateBps: Int = 6_000_000

    public var probePort: UInt16
    public var streamPort: UInt16
    public var auxControlPort: UInt16
    public var auxStatusPort: UInt16
    public var targetIPOverride: String?
    public var screenProfileID: String
    public var targetFPS: Int
    public var preferredBitrateBps: Int
    public var idleFrameGateEnabled: Bool
    public var allowReusePort: Bool
    public var preferJPEG: Bool

    public init(
        probePort: UInt16 = ZeehoDisplayConfig.defaultProbePort,
        streamPort: UInt16 = ZeehoDisplayConfig.defaultStreamPort,
        auxControlPort: UInt16 = ZeehoDisplayConfig.defaultAuxControlPort,
        auxStatusPort: UInt16 = ZeehoDisplayConfig.defaultAuxStatusPort,
        targetIPOverride: String? = nil,
        screenProfileID: String = ZeehoDisplayConfig.defaultScreenProfileID,
        targetFPS: Int = 30,
        preferredBitrateBps: Int = 2_500_000,
        idleFrameGateEnabled: Bool = true,
        allowReusePort: Bool = false,
        preferJPEG: Bool = false
    ) {
        self.probePort = Self.sanitizePort(probePort, fallback: Self.defaultProbePort)
        self.streamPort = Self.sanitizePort(streamPort, fallback: Self.defaultStreamPort)
        self.auxControlPort = Self.sanitizePort(auxControlPort, fallback: Self.defaultAuxControlPort)
        self.auxStatusPort = Self.sanitizePort(auxStatusPort, fallback: Self.defaultAuxStatusPort)
        self.targetIPOverride = Self.sanitizeIP(targetIPOverride)
        let trimmedProfileID = screenProfileID.trimmingCharacters(in: .whitespacesAndNewlines)
        self.screenProfileID = trimmedProfileID.isEmpty ? Self.defaultScreenProfileID : trimmedProfileID
        self.targetFPS = max(1, min(60, targetFPS))
        self.preferredBitrateBps = max(Self.minBitrateBps, min(Self.maxBitrateBps, preferredBitrateBps))
        self.idleFrameGateEnabled = idleFrameGateEnabled
        self.allowReusePort = allowReusePort
        self.preferJPEG = preferJPEG
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let decodedProbe = try? container.decodeIfPresent(Int.self, forKey: .probePort)
        let decodedStream = try? container.decodeIfPresent(Int.self, forKey: .streamPort)
        let decodedAuxCtrl = try? container.decodeIfPresent(Int.self, forKey: .auxControlPort)
        let decodedAuxStatus = try? container.decodeIfPresent(Int.self, forKey: .auxStatusPort)
        self.probePort = Self.sanitizePortInt(decodedProbe, fallback: Self.defaultProbePort)
        self.streamPort = Self.sanitizePortInt(decodedStream, fallback: Self.defaultStreamPort)
        self.auxControlPort = Self.sanitizePortInt(decodedAuxCtrl, fallback: Self.defaultAuxControlPort)
        self.auxStatusPort = Self.sanitizePortInt(decodedAuxStatus, fallback: Self.defaultAuxStatusPort)
        self.targetIPOverride = Self.sanitizeIP(try? container.decodeIfPresent(String.self, forKey: .targetIPOverride))
        let rawProfileID = (try? container.decodeIfPresent(String.self, forKey: .screenProfileID))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        self.screenProfileID = (rawProfileID?.isEmpty == false) ? (rawProfileID ?? Self.defaultScreenProfileID) : Self.defaultScreenProfileID
        let fps = (try? container.decodeIfPresent(Int.self, forKey: .targetFPS)) ?? 30
        self.targetFPS = max(1, min(60, fps))
        let bitrate = (try? container.decodeIfPresent(Int.self, forKey: .preferredBitrateBps)) ?? 2_500_000
        self.preferredBitrateBps = max(Self.minBitrateBps, min(Self.maxBitrateBps, bitrate))
        self.idleFrameGateEnabled = (try? container.decodeIfPresent(Bool.self, forKey: .idleFrameGateEnabled)) ?? true
        self.allowReusePort = (try? container.decodeIfPresent(Bool.self, forKey: .allowReusePort)) ?? false
        self.preferJPEG = (try? container.decodeIfPresent(Bool.self, forKey: .preferJPEG)) ?? false
    }

    public var resolvedScreenProfile: DashScreenProfile {
        ZeehoScreenProfiles.resolve(id: screenProfileID)
    }

    public static func decode(from profile: VehicleProfile, pluginID: String = ZeehoDisplayPlugin.pluginID) -> ZeehoDisplayConfig {
        guard let data = profile.pluginConfigs[pluginID],
              let decoded = try? JSONDecoder().decode(ZeehoDisplayConfig.self, from: data) else {
            return ZeehoDisplayConfig()
        }
        return decoded
    }

    public func encodedData() -> Data? {
        try? JSONEncoder().encode(self)
    }

    public static func sanitizePort(_ port: UInt16, fallback: UInt16) -> UInt16 {
        if port == 0 || port >= 1024 {
            return port
        }
        return fallback
    }

    private static func sanitizePortInt(_ raw: Int?, fallback: UInt16) -> UInt16 {
        guard let raw else { return fallback }
        if raw == 0 { return 0 }
        guard (1024...65535).contains(raw) else { return fallback }
        return UInt16(raw)
    }

    public static func sanitizeIP(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty,
              LocalNetworkContext.isValidIPv4(trimmed) else {
            return nil
        }
        return trimmed
    }
}
