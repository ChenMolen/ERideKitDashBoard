import ERideDomain
import Foundation

/// Built-in display topology presets for external and preview dashboards.
public enum DashScreenProfiles {
    /// Compact 4.3-inch widescreen display (480x272, 15 FPS).
    public static let compact480x272 = DashScreenProfile(
        id: "screen.480x272",
        displayName: "480×272 紧凑仪表屏",
        width: 480,
        height: 272,
        insets: DashInsets(top: 26, left: 0, bottom: 0, right: 0),
        floatingKeepout: KeepoutZone(
            id: "top_right_overlay",
            anchor: .topRight,
            x: 348,
            y: 26,
            width: 132,
            height: 122,
            label: "原生浮层"
        ),
        extraKeepouts: [
            KeepoutZone(
                id: "top_status_bar",
                anchor: .topBar,
                x: 0,
                y: 0,
                width: 480,
                height: 26,
                label: "顶部状态栏"
            )
        ],
        maxFps: 15,
        preferredBitrateBps: 800_000
    )

    /// Standard 5-inch widescreen display (848x480, 30 FPS).
    public static let standard848x480: DashScreenProfile = .standard848x480

    /// Wide 7-inch display (1024x600, 60 FPS).
    public static let wide1024x600 = DashScreenProfile(
        id: "screen.1024x600",
        displayName: "1024×600 宽幅仪表屏",
        width: 1024,
        height: 600,
        insets: DashInsets(top: 56, left: 0, bottom: 0, right: 0),
        floatingKeepout: KeepoutZone(
            id: "top_right_overlay",
            anchor: .topRight,
            x: 744,
            y: 56,
            width: 280,
            height: 268,
            label: "原生浮层"
        ),
        extraKeepouts: [
            KeepoutZone(
                id: "top_status_bar",
                anchor: .topBar,
                x: 0,
                y: 0,
                width: 1024,
                height: 56,
                label: "顶部状态栏"
            )
        ],
        maxFps: 60,
        preferredBitrateBps: 3_000_000
    )

    /// Ultra-wide bar display (1024x480, 60 FPS).
    public static let ultraWide1024x480 = DashScreenProfile(
        id: "screen.1024x480",
        displayName: "1024×480 超宽横屏",
        width: 1024,
        height: 480,
        insets: DashInsets(top: 46, left: 0, bottom: 0, right: 0),
        floatingKeepout: KeepoutZone(
            id: "top_right_overlay",
            anchor: .topRight,
            x: 792,
            y: 46,
            width: 232,
            height: 214,
            label: "原生浮层"
        ),
        extraKeepouts: [
            KeepoutZone(
                id: "top_status_bar",
                anchor: .topBar,
                x: 0,
                y: 0,
                width: 1024,
                height: 46,
                label: "顶部状态栏"
            )
        ],
        maxFps: 60,
        preferredBitrateBps: 2_500_000
    )

    /// All built-in display profiles in display order.
    public static let allPresets: [DashScreenProfile] = [
        compact480x272,
        standard848x480,
        wide1024x600,
        ultraWide1024x480
    ]

    /// Looks up a built-in screen profile by identifier (case-insensitive).
    public static func preset(forID id: String) -> DashScreenProfile? {
        let normalized = id.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return allPresets.first { $0.id.lowercased() == normalized }
    }
}
