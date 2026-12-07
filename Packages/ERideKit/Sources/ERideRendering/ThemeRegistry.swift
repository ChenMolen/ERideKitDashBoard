import CoreGraphics
import ERideDomain
import Foundation

/// Placement strategy for the compact turn-by-turn navigation overlay.
public enum NavOverlayPlacement: Sendable, Equatable {
    /// Theme integrates navigation directly inside its own canvas layout.
    case embedded
    /// Renderer draws the standard top-left compact navigation card when navigating.
    case topLeftCompact
}

/// Placement strategy for the TPMS tire pressure pill overlay.
public enum TPMSOverlayPlacement: Sendable, Equatable {
    /// Theme renders TPMS inside its own layout cards.
    case embedded
    /// Standard safe slot directly below the top-right keepout zone.
    case belowKeepout
    /// Adaptive left placement depending on active navigation state.
    case adaptiveLeft
}

/// Declarative registration entry pairing a `ThemeDescriptor` with its overlay placement and renderer.
struct RegisteredTheme: Sendable {
    let descriptor: ThemeDescriptor
    let navOverlayPlacement: NavOverlayPlacement
    let tpmsOverlayPlacement: TPMSOverlayPlacement
    let render: @Sendable (CGContext, DashRenderContext) -> Void
}

/// Declarative registry for all 11 built-in fixed-skeleton dashboard themes.
public enum ThemeRegistry {
    public static let defaultThemeID = "cockpit"

    private static let entries: [RegisteredTheme] = [
        RegisteredTheme(
            descriptor: ThemeDescriptor(
                id: "navhud",
                displayName: "战机导航",
                subtitle: "NAV HUD · 对称掠翼与导航视口",
                shortBadge: "NAV",
                supportsEmbeddedNav: true,
                supportsEmbeddedTPMS: false,
                hasAmbientAnimation: true,
                isLightAppearance: false
            ),
            navOverlayPlacement: .embedded,
            tpmsOverlayPlacement: .belowKeepout,
            render: { ctx, rc in NavHudThemeRenderer.render(in: ctx, rc: rc) }
        ),
        RegisteredTheme(
            descriptor: ThemeDescriptor(
                id: "cockpit",
                displayName: "超跑座舱",
                subtitle: "VIRTUAL COCKPIT · 金属双表红针",
                shortBadge: "GT",
                supportsEmbeddedNav: true,
                supportsEmbeddedTPMS: true,
                hasAmbientAnimation: false,
                isLightAppearance: false
            ),
            navOverlayPlacement: .embedded,
            tpmsOverlayPlacement: .embedded,
            render: { ctx, rc in CockpitThemeRenderer.render(in: ctx, rc: rc) }
        ),
        RegisteredTheme(
            descriptor: ThemeDescriptor(
                id: "kinetik",
                displayName: "动能竞速",
                subtitle: "KINETIK RACE · 红白中置功率弧环",
                shortBadge: "RACE",
                supportsEmbeddedNav: false,
                supportsEmbeddedTPMS: false,
                hasAmbientAnimation: false,
                isLightAppearance: false
            ),
            navOverlayPlacement: .topLeftCompact,
            tpmsOverlayPlacement: .belowKeepout,
            render: { ctx, rc in KinetikThemeRenderer.render(in: ctx, rc: rc) }
        ),
        RegisteredTheme(
            descriptor: ThemeDescriptor(
                id: "blade",
                displayName: "锋线竞速",
                subtitle: "BLADE SPORT · 橙黑折线能量条",
                shortBadge: "BLADE",
                supportsEmbeddedNav: false,
                supportsEmbeddedTPMS: false,
                hasAmbientAnimation: false,
                isLightAppearance: false
            ),
            navOverlayPlacement: .topLeftCompact,
            tpmsOverlayPlacement: .belowKeepout,
            render: { ctx, rc in BladeThemeRenderer.render(in: ctx, rc: rc) }
        ),
        RegisteredTheme(
            descriptor: ThemeDescriptor(
                id: "aurora",
                displayName: "极光机甲",
                subtitle: "AURORA MECH · 能量翼展动态座舱",
                shortBadge: "MECH",
                supportsEmbeddedNav: false,
                supportsEmbeddedTPMS: false,
                hasAmbientAnimation: true,
                isLightAppearance: false
            ),
            navOverlayPlacement: .topLeftCompact,
            tpmsOverlayPlacement: .belowKeepout,
            render: { ctx, rc in AuroraThemeRenderer.render(in: ctx, rc: rc) }
        ),
        RegisteredTheme(
            descriptor: ThemeDescriptor(
                id: "hyper",
                displayName: "超维引擎",
                subtitle: "HYPERDRIVE · 60段霓虹环与星流",
                shortBadge: "WARP",
                supportsEmbeddedNav: false,
                supportsEmbeddedTPMS: false,
                hasAmbientAnimation: true,
                isLightAppearance: false
            ),
            navOverlayPlacement: .topLeftCompact,
            tpmsOverlayPlacement: .belowKeepout,
            render: { ctx, rc in HyperThemeRenderer.render(in: ctx, rc: rc) }
        ),
        RegisteredTheme(
            descriptor: ThemeDescriptor(
                id: "motopro",
                displayName: "竞速机车",
                subtitle: "MOTO PRO · 爬坡推进带与 G 值阶梯",
                shortBadge: "PRO",
                supportsEmbeddedNav: false,
                supportsEmbeddedTPMS: false,
                hasAmbientAnimation: false,
                isLightAppearance: false
            ),
            navOverlayPlacement: .topLeftCompact,
            tpmsOverlayPlacement: .belowKeepout,
            render: { ctx, rc in MotoProThemeRenderer.render(in: ctx, rc: rc) }
        ),
        RegisteredTheme(
            descriptor: ThemeDescriptor(
                id: "cyber",
                displayName: "运动霓虹",
                subtitle: "CYBER NEON · 赛博三卡实时曲线",
                shortBadge: "NEON",
                supportsEmbeddedNav: false,
                supportsEmbeddedTPMS: false,
                hasAmbientAnimation: false,
                isLightAppearance: false
            ),
            navOverlayPlacement: .topLeftCompact,
            tpmsOverlayPlacement: .belowKeepout,
            render: { ctx, rc in CyberThemeRenderer.render(in: ctx, rc: rc) }
        ),
        RegisteredTheme(
            descriptor: ThemeDescriptor(
                id: "track",
                displayName: "赛道遥测",
                subtitle: "TRACK · 赛道转速条与十分位车速",
                shortBadge: "GP",
                supportsEmbeddedNav: false,
                supportsEmbeddedTPMS: false,
                hasAmbientAnimation: false,
                isLightAppearance: false
            ),
            navOverlayPlacement: .topLeftCompact,
            tpmsOverlayPlacement: .belowKeepout,
            render: { ctx, rc in TrackThemeRenderer.render(in: ctx, rc: rc) }
        ),
        RegisteredTheme(
            descriptor: ThemeDescriptor(
                id: "daylight",
                displayName: "极简高亮",
                subtitle: "DAYLIGHT · 白底黑字强光可读",
                shortBadge: "SUN",
                supportsEmbeddedNav: true,
                supportsEmbeddedTPMS: true,
                hasAmbientAnimation: false,
                isLightAppearance: true
            ),
            navOverlayPlacement: .embedded,
            tpmsOverlayPlacement: .embedded,
            render: { ctx, rc in DaylightThemeRenderer.render(in: ctx, rc: rc) }
        ),
        RegisteredTheme(
            descriptor: ThemeDescriptor(
                id: "purespeed",
                displayName: "纯净大字",
                subtitle: "PURE SPEED · 居中巨字真速与电控",
                shortBadge: "PURE",
                supportsEmbeddedNav: true,
                supportsEmbeddedTPMS: true,
                hasAmbientAnimation: false,
                isLightAppearance: false
            ),
            navOverlayPlacement: .embedded,
            tpmsOverlayPlacement: .adaptiveLeft,
            render: { ctx, rc in PureSpeedThemeRenderer.render(in: ctx, rc: rc) }
        )
    ]

    private static let entriesByID: [String: RegisteredTheme] = Dictionary(
        uniqueKeysWithValues: entries.map { ($0.descriptor.id, $0) }
    )

    /// Ordered metadata for all 11 registered themes.
    public static let allDescriptors: [ThemeDescriptor] = entries.map(\.descriptor)

    /// Normalizes a theme identifier (e.g., `"motoPro"` -> `"motopro"`).
    public static func canonicalID(_ rawID: String) -> String {
        rawID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    /// Looks up a theme descriptor case-insensitively, returning `nil` if unknown.
    public static func descriptor(forID id: String) -> ThemeDescriptor? {
        entriesByID[canonicalID(id)]?.descriptor
    }

    /// Looks up a theme descriptor case-insensitively, falling back to `defaultThemeID`.
    public static func resolvedDescriptor(forID id: String) -> ThemeDescriptor {
        resolvedEntry(forID: id).descriptor
    }

    /// Returns the overlay placement metadata for a theme ID (falling back to `defaultThemeID`).
    public static func overlayPlacement(forID id: String) -> (nav: NavOverlayPlacement, tpms: TPMSOverlayPlacement) {
        let entry = resolvedEntry(forID: id)
        return (entry.navOverlayPlacement, entry.tpmsOverlayPlacement)
    }

    static func resolvedEntry(forID id: String) -> RegisteredTheme {
        let key = canonicalID(id)
        if let hit = entriesByID[key] {
            return hit
        }
        return entriesByID[defaultThemeID] ?? entries[1]
    }
}
