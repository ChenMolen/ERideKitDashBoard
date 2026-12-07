// SPDX-License-Identifier: GPL-3.0-or-later
// Clean-room OpenCast display configuration and screen profile presets.

import ERideDomain
import Foundation

/// Built-in screen presets matching `ERideRendering.DashScreenProfiles` plus custom dimensions.
public enum OpenCastScreenProfiles {
    public static let compact480x272 = DashScreenProfile(
        id: "screen.480x272", displayName: "480×272 紧凑仪表屏", width: 480, height: 272,
        insets: DashInsets(top: 26),
        floatingKeepout: KeepoutZone(id: "top_right_overlay", anchor: .topRight, x: 348, y: 26, width: 132, height: 122, label: "原生浮层"),
        extraKeepouts: [KeepoutZone(id: "top_status_bar", anchor: .topBar, x: 0, y: 0, width: 480, height: 26, label: "顶部状态栏")],
        maxFps: 15, preferredBitrateBps: 800_000
    )

    public static let standard848x480: DashScreenProfile = .standard848x480

    public static let wide1024x600 = DashScreenProfile(
        id: "screen.1024x600", displayName: "1024×600 宽幅仪表屏", width: 1024, height: 600,
        insets: DashInsets(top: 56),
        floatingKeepout: KeepoutZone(id: "top_right_overlay", anchor: .topRight, x: 744, y: 56, width: 280, height: 268, label: "原生浮层"),
        extraKeepouts: [KeepoutZone(id: "top_status_bar", anchor: .topBar, x: 0, y: 0, width: 1024, height: 56, label: "顶部状态栏")],
        maxFps: 60, preferredBitrateBps: 3_000_000
    )

    public static let ultraWide1024x480 = DashScreenProfile(
        id: "screen.1024x480", displayName: "1024×480 超宽横屏", width: 1024, height: 480,
        insets: DashInsets(top: 46),
        floatingKeepout: KeepoutZone(id: "top_right_overlay", anchor: .topRight, x: 792, y: 46, width: 232, height: 214, label: "原生浮层"),
        extraKeepouts: [KeepoutZone(id: "top_status_bar", anchor: .topBar, x: 0, y: 0, width: 1024, height: 46, label: "顶部状态栏")],
        maxFps: 60, preferredBitrateBps: 2_500_000
    )

    public static let allPresets: [DashScreenProfile] = [
        compact480x272, standard848x480, wide1024x600, ultraWide1024x480,
    ]

    public static func preset(forID id: String) -> DashScreenProfile? {
        switch id.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "screen.480x272", "480x272": return compact480x272
        case "screen.848x480", "848x480": return standard848x480
        case "screen.1024x600", "1024x600": return wide1024x600
        case "screen.1024x480", "1024x480": return ultraWide1024x480
        default: return nil
        }
    }

    public static func makeCustomProfile(width: Int, height: Int, maxFps: Int = 30) -> DashScreenProfile {
        let w = max(16, min(4096, width)), h = max(16, min(4096, height))
        return DashScreenProfile(
            id: "screen.custom.\(w)x\(h)", displayName: "\(w)×\(h) 自定义仪表屏",
            width: w, height: h, maxFps: max(1, min(60, maxFps)), preferredBitrateBps: 2_000_000
        )
    }

    public static func sanitized(_ profile: DashScreenProfile) -> DashScreenProfile {
        var copy = profile
        copy.width = max(16, min(4096, profile.width))
        copy.height = max(16, min(4096, profile.height))
        copy.maxFps = max(1, min(60, profile.maxFps))
        copy.preferredBitrateBps = max(100_000, min(12_000_000, profile.preferredBitrateBps))
        return copy
    }
}

/// Lossy `Codable` non-secret configuration persisted under `VehicleProfile.pluginConfigs["display.open_cast"]`.
public struct OpenCastDisplayConfig: Codable, Equatable, Sendable {
    public static let defaultPort: UInt16 = 8848
    public static let defaultScreenProfileID = "screen.848x480"
    public static let defaultFPS = 15
    public static let defaultJPEGQuality = 0.78
    public static let minJPEGQuality = 0.2
    public static let maxJPEGQuality = 0.95

    public var port: UInt16
    public var screenProfileID: String
    public var customWidth: Int?
    public var customHeight: Int?
    public var customScreenProfile: DashScreenProfile?
    public var targetFPS: Int
    public var jpegQuality: Double
    public var idleFrameGateEnabled: Bool
    public var allowReusePort: Bool
    public var targetIPOverride: String?

    public init(
        port: UInt16 = OpenCastDisplayConfig.defaultPort,
        screenProfileID: String = OpenCastDisplayConfig.defaultScreenProfileID,
        customWidth: Int? = nil,
        customHeight: Int? = nil,
        customScreenProfile: DashScreenProfile? = nil,
        targetFPS: Int = OpenCastDisplayConfig.defaultFPS,
        jpegQuality: Double = OpenCastDisplayConfig.defaultJPEGQuality,
        idleFrameGateEnabled: Bool = true,
        allowReusePort: Bool = false,
        targetIPOverride: String? = nil
    ) {
        self.port = Self.sanitizePort(port)
        let trimmed = screenProfileID.trimmingCharacters(in: .whitespacesAndNewlines)
        self.screenProfileID = trimmed.isEmpty ? Self.defaultScreenProfileID : trimmed
        self.customWidth = customWidth.map { max(16, min(4096, $0)) }
        self.customHeight = customHeight.map { max(16, min(4096, $0)) }
        self.customScreenProfile = customScreenProfile.map { OpenCastScreenProfiles.sanitized($0) }
        self.targetFPS = max(1, min(60, targetFPS))
        self.jpegQuality = Self.sanitizeQuality(jpegQuality)
        self.idleFrameGateEnabled = idleFrameGateEnabled
        self.allowReusePort = allowReusePort
        self.targetIPOverride = Self.sanitizeIP(targetIPOverride)
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.port = Self.sanitizePortInt(try? c.decodeIfPresent(Int.self, forKey: .port))
        let rawID = (try? c.decodeIfPresent(String.self, forKey: .screenProfileID))?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.screenProfileID = (rawID?.isEmpty == false) ? (rawID ?? Self.defaultScreenProfileID) : Self.defaultScreenProfileID
        self.customWidth = (try? c.decodeIfPresent(Int.self, forKey: .customWidth)).map { max(16, min(4096, $0)) }
        self.customHeight = (try? c.decodeIfPresent(Int.self, forKey: .customHeight)).map { max(16, min(4096, $0)) }
        self.customScreenProfile = (try? c.decodeIfPresent(DashScreenProfile.self, forKey: .customScreenProfile)).map { OpenCastScreenProfiles.sanitized($0) }
        self.targetFPS = max(1, min(60, (try? c.decodeIfPresent(Int.self, forKey: .targetFPS)) ?? Self.defaultFPS))
        self.jpegQuality = Self.sanitizeQuality((try? c.decodeIfPresent(Double.self, forKey: .jpegQuality)) ?? Self.defaultJPEGQuality)
        self.idleFrameGateEnabled = (try? c.decodeIfPresent(Bool.self, forKey: .idleFrameGateEnabled)) ?? true
        self.allowReusePort = (try? c.decodeIfPresent(Bool.self, forKey: .allowReusePort)) ?? false
        self.targetIPOverride = Self.sanitizeIP(try? c.decodeIfPresent(String.self, forKey: .targetIPOverride))
    }

    public var resolvedScreenProfile: DashScreenProfile {
        if let customScreenProfile { return OpenCastScreenProfiles.sanitized(customScreenProfile) }
        if let customWidth, let customHeight { return OpenCastScreenProfiles.makeCustomProfile(width: customWidth, height: customHeight) }
        return OpenCastScreenProfiles.preset(forID: screenProfileID) ?? .standard848x480
    }

    public static func decode(from profile: VehicleProfile, pluginID: String = OpenCastDisplayPlugin.pluginID) -> OpenCastDisplayConfig {
        guard let data = profile.pluginConfigs[pluginID], let decoded = decode(from: data) else { return OpenCastDisplayConfig() }
        return decoded
    }

    public static func decode(from data: Data) -> OpenCastDisplayConfig? {
        try? JSONDecoder().decode(OpenCastDisplayConfig.self, from: Data([UInt8](data)))
    }

    public func encodedData() -> Data? { try? JSONEncoder().encode(self) }

    public static func sanitizePort(_ port: UInt16) -> UInt16 { (port == 0 || port >= 1024) ? port : defaultPort }

    public static func sanitizePortInt(_ raw: Int?) -> UInt16 {
        guard let raw else { return defaultPort }
        if raw == 0 { return 0 }
        return (1024...65535).contains(raw) ? UInt16(raw) : defaultPort
    }

    public static func sanitizeQuality(_ raw: Double) -> Double {
        raw.isFinite ? max(minJPEGQuality, min(maxJPEGQuality, raw)) : defaultJPEGQuality
    }

    public static func sanitizeIP(_ raw: String?) -> String? {
        guard let t = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty, LocalNetworkContext.isValidIPv4(t) else { return nil }
        return t
    }
}
