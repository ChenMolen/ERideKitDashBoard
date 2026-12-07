import Foundation
import ERideDomain

/// Global application preferences store (decoupled from per-vehicle hardware settings).
public final class AppPreferencesStore: @unchecked Sendable {
    public struct Snapshot: Equatable, Sendable {
        public var appearanceMode: AppAppearanceMode
        public var selectedThemeID: String
        public var demoModeEnabled: Bool
        public var keepoutDebugOverlay: Bool
        public var keepAliveEnabled: Bool
        public var gpsFallbackEnabled: Bool
        public var archiveNotificationEnabled: Bool
        public var httpPreviewEnabled: Bool
        public var httpPreviewPort: UInt16
        public var navSimpleMode: Bool
        public var navTravelMode: NavigationTravelMode
        public var weatherAlertEnabled: Bool
        public var recentDestinations: [NavigationPOI]

        public init(
            appearanceMode: AppAppearanceMode = .system,
            selectedThemeID: String = "cockpit",
            demoModeEnabled: Bool = false,
            keepoutDebugOverlay: Bool = false,
            keepAliveEnabled: Bool = true,
            gpsFallbackEnabled: Bool = true,
            archiveNotificationEnabled: Bool = true,
            httpPreviewEnabled: Bool = false,
            httpPreviewPort: UInt16 = 8080,
            navSimpleMode: Bool = false,
            navTravelMode: NavigationTravelMode = .ebike,
            weatherAlertEnabled: Bool = true,
            recentDestinations: [NavigationPOI] = []
        ) {
            self.appearanceMode = appearanceMode
            self.selectedThemeID = selectedThemeID
            self.demoModeEnabled = demoModeEnabled
            self.keepoutDebugOverlay = keepoutDebugOverlay
            self.keepAliveEnabled = keepAliveEnabled
            self.gpsFallbackEnabled = gpsFallbackEnabled
            self.archiveNotificationEnabled = archiveNotificationEnabled
            self.httpPreviewEnabled = httpPreviewEnabled
            self.httpPreviewPort = Self.clampPort(httpPreviewPort)
            self.navSimpleMode = navSimpleMode
            self.navTravelMode = navTravelMode
            self.weatherAlertEnabled = weatherAlertEnabled
            self.recentDestinations = recentDestinations
        }

        public static func clampPort(_ port: UInt16) -> UInt16 {
            max(1024, min(65535, port))
        }
    }

    public static let maxRecentDestinations = 12
    public static let defaultThemeID = "cockpit"

    private let lock = NSLock()
    private let defaults: UserDefaults
    private var _snapshot: Snapshot
    private var _onChange: (@Sendable (Snapshot) -> Void)?

    public var onChange: (@Sendable (Snapshot) -> Void)? {
        get { lock.withLock { _onChange } }
        set { lock.withLock { _onChange = newValue } }
    }

    public var snapshot: Snapshot {
        lock.withLock { _snapshot }
    }

    public var appearanceMode: AppAppearanceMode {
        get { lock.withLock { _snapshot.appearanceMode } }
        set { updateSnapshot { $0.appearanceMode = newValue; defaults.set(newValue.rawValue, forKey: Key.appearanceMode) } }
    }

    public var selectedThemeID: String {
        get { lock.withLock { _snapshot.selectedThemeID } }
        set {
            let normalized = Self.normalizeThemeID(newValue)
            updateSnapshot { $0.selectedThemeID = normalized; defaults.set(normalized, forKey: Key.selectedThemeID) }
        }
    }

    public var demoModeEnabled: Bool {
        get { lock.withLock { _snapshot.demoModeEnabled } }
        set { updateSnapshot { $0.demoModeEnabled = newValue; defaults.set(newValue, forKey: Key.demoModeEnabled) } }
    }

    public var keepoutDebugOverlay: Bool {
        get { lock.withLock { _snapshot.keepoutDebugOverlay } }
        set { updateSnapshot { $0.keepoutDebugOverlay = newValue; defaults.set(newValue, forKey: Key.keepoutDebugOverlay) } }
    }

    public var keepAliveEnabled: Bool {
        get { lock.withLock { _snapshot.keepAliveEnabled } }
        set { updateSnapshot { $0.keepAliveEnabled = newValue; defaults.set(newValue, forKey: Key.keepAliveEnabled) } }
    }

    public var gpsFallbackEnabled: Bool {
        get { lock.withLock { _snapshot.gpsFallbackEnabled } }
        set { updateSnapshot { $0.gpsFallbackEnabled = newValue; defaults.set(newValue, forKey: Key.gpsFallbackEnabled) } }
    }

    public var archiveNotificationEnabled: Bool {
        get { lock.withLock { _snapshot.archiveNotificationEnabled } }
        set { updateSnapshot { $0.archiveNotificationEnabled = newValue; defaults.set(newValue, forKey: Key.archiveNotificationEnabled) } }
    }

    public var httpPreviewEnabled: Bool {
        get { lock.withLock { _snapshot.httpPreviewEnabled } }
        set { updateSnapshot { $0.httpPreviewEnabled = newValue; defaults.set(newValue, forKey: Key.httpPreviewEnabled) } }
    }

    public var httpPreviewPort: UInt16 {
        get { lock.withLock { _snapshot.httpPreviewPort } }
        set {
            let clamped = Snapshot.clampPort(newValue)
            updateSnapshot { $0.httpPreviewPort = clamped; defaults.set(Int(clamped), forKey: Key.httpPreviewPort) }
        }
    }

    public var navSimpleMode: Bool {
        get { lock.withLock { _snapshot.navSimpleMode } }
        set { updateSnapshot { $0.navSimpleMode = newValue; defaults.set(newValue, forKey: Key.navSimpleMode) } }
    }

    public var navTravelMode: NavigationTravelMode {
        get { lock.withLock { _snapshot.navTravelMode } }
        set { updateSnapshot { $0.navTravelMode = newValue; defaults.set(newValue.rawValue, forKey: Key.navTravelMode) } }
    }

    public var weatherAlertEnabled: Bool {
        get { lock.withLock { _snapshot.weatherAlertEnabled } }
        set { updateSnapshot { $0.weatherAlertEnabled = newValue; defaults.set(newValue, forKey: Key.weatherAlertEnabled) } }
    }

    public var recentDestinations: [NavigationPOI] {
        get { lock.withLock { _snapshot.recentDestinations } }
        set {
            let capped = Array(newValue.prefix(Self.maxRecentDestinations))
            updateSnapshot {
                $0.recentDestinations = capped
                if let encoded = try? JSONEncoder().encode(capped) {
                    defaults.set(encoded, forKey: Key.recentDestinations)
                }
            }
        }
    }

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let appearance = AppAppearanceMode(rawValue: defaults.string(forKey: Key.appearanceMode) ?? "") ?? .system
        let themeID = Self.normalizeThemeID(defaults.string(forKey: Key.selectedThemeID) ?? Self.defaultThemeID)
        let demo = defaults.object(forKey: Key.demoModeEnabled) as? Bool ?? false
        let keepout = defaults.object(forKey: Key.keepoutDebugOverlay) as? Bool ?? false
        let keepAlive = defaults.object(forKey: Key.keepAliveEnabled) as? Bool ?? true
        let gpsFallback = defaults.object(forKey: Key.gpsFallbackEnabled) as? Bool ?? true
        let archiveNotif = defaults.object(forKey: Key.archiveNotificationEnabled) as? Bool ?? true
        let httpEnabled = defaults.object(forKey: Key.httpPreviewEnabled) as? Bool ?? false
        let rawPort = defaults.integer(forKey: Key.httpPreviewPort)
        let port = (1024...65535).contains(rawPort) ? UInt16(rawPort) : 8080
        let navSimple = defaults.object(forKey: Key.navSimpleMode) as? Bool ?? false
        let travelMode = NavigationTravelMode(rawValue: defaults.string(forKey: Key.navTravelMode) ?? "") ?? .ebike
        let weatherAlert = defaults.object(forKey: Key.weatherAlertEnabled) as? Bool ?? true
        let destinations: [NavigationPOI]
        if let data = defaults.data(forKey: Key.recentDestinations),
           let decoded = try? JSONDecoder().decode([NavigationPOI].self, from: data) {
            destinations = Array(decoded.prefix(Self.maxRecentDestinations))
        } else {
            destinations = []
        }

        self._snapshot = Snapshot(
            appearanceMode: appearance,
            selectedThemeID: themeID,
            demoModeEnabled: demo,
            keepoutDebugOverlay: keepout,
            keepAliveEnabled: keepAlive,
            gpsFallbackEnabled: gpsFallback,
            archiveNotificationEnabled: archiveNotif,
            httpPreviewEnabled: httpEnabled,
            httpPreviewPort: port,
            navSimpleMode: navSimple,
            navTravelMode: travelMode,
            weatherAlertEnabled: weatherAlert,
            recentDestinations: destinations
        )
    }

    public func addRecentDestination(_ poi: NavigationPOI) {
        updateSnapshot { state in
            var list = state.recentDestinations.filter { $0.id != poi.id && $0.name != poi.name }
            list.insert(poi, at: 0)
            if list.count > Self.maxRecentDestinations {
                list = Array(list.prefix(Self.maxRecentDestinations))
            }
            state.recentDestinations = list
            if let encoded = try? JSONEncoder().encode(list) {
                defaults.set(encoded, forKey: Key.recentDestinations)
            }
        }
    }

    /// Normalizes a theme identifier with caller-extensible alias mapping.
    public static func normalizeThemeID(
        _ raw: String,
        aliasMap: [String: String] = ["bmw": "motoPro"]
    ) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return defaultThemeID }
        let lowered = trimmed.lowercased()
        for (alias, target) in aliasMap where alias.lowercased() == lowered {
            return target
        }
        return trimmed
    }

    /// Vendor-neutral helper for migrating legacy UserDefaults keys supplied by the host shell.
    public func migrateLegacyPreferences(
        from legacyDefaults: UserDefaults,
        keyPrefix: String,
        themeAliasMap: [String: String] = ["bmw": "motoPro"]
    ) {
        let migrationFlag = "eride.didMigrateLegacy.\(keyPrefix)"
        guard !defaults.bool(forKey: migrationFlag) else { return }

        if let rawAppearance = legacyDefaults.string(forKey: "\(keyPrefix).appearanceMode"),
           let mode = AppAppearanceMode(rawValue: rawAppearance) {
            appearanceMode = mode
        }
        if let rawTheme = legacyDefaults.string(forKey: "\(keyPrefix).selectedTheme") {
            selectedThemeID = Self.normalizeThemeID(rawTheme, aliasMap: themeAliasMap)
        }
        if legacyDefaults.object(forKey: "\(keyPrefix).demoMode") != nil {
            demoModeEnabled = legacyDefaults.bool(forKey: "\(keyPrefix).demoMode")
        }
        if legacyDefaults.object(forKey: "\(keyPrefix).keepoutDebug") != nil {
            keepoutDebugOverlay = legacyDefaults.bool(forKey: "\(keyPrefix).keepoutDebug")
        }
        if legacyDefaults.object(forKey: "\(keyPrefix).keepAlive") != nil {
            keepAliveEnabled = legacyDefaults.bool(forKey: "\(keyPrefix).keepAlive")
        }
        if legacyDefaults.object(forKey: "\(keyPrefix).gpsFallback") != nil {
            gpsFallbackEnabled = legacyDefaults.bool(forKey: "\(keyPrefix).gpsFallback")
        }
        if legacyDefaults.object(forKey: "\(keyPrefix).httpPreviewEnabled") != nil {
            httpPreviewEnabled = legacyDefaults.bool(forKey: "\(keyPrefix).httpPreviewEnabled")
        }
        let legacyPort = legacyDefaults.integer(forKey: "\(keyPrefix).httpPreviewPort")
        if (1024...65535).contains(legacyPort) {
            httpPreviewPort = UInt16(legacyPort)
        }
        if legacyDefaults.object(forKey: "\(keyPrefix).navSimpleMode") != nil {
            navSimpleMode = legacyDefaults.bool(forKey: "\(keyPrefix).navSimpleMode")
        }
        if let rawTravel = legacyDefaults.string(forKey: "\(keyPrefix).navTravelMode"),
           let travel = NavigationTravelMode(rawValue: rawTravel) {
            navTravelMode = travel
        }
        if legacyDefaults.object(forKey: "\(keyPrefix).weatherAlertEnabled") != nil {
            weatherAlertEnabled = legacyDefaults.bool(forKey: "\(keyPrefix).weatherAlertEnabled")
        }
        if let data = legacyDefaults.data(forKey: "\(keyPrefix).recentDestinations"),
           let decoded = try? JSONDecoder().decode([NavigationPOI].self, from: data) {
            recentDestinations = decoded
        }

        defaults.set(true, forKey: migrationFlag)
    }

    private func updateSnapshot(_ mutate: (inout Snapshot) -> Void) {
        let (updated, callback): (Snapshot, (@Sendable (Snapshot) -> Void)?) = lock.withLock {
            mutate(&_snapshot)
            return (_snapshot, _onChange)
        }
        callback?(updated)
    }

    private enum Key {
        static let appearanceMode = "eride.appearanceMode"
        static let selectedThemeID = "eride.selectedThemeID"
        static let demoModeEnabled = "eride.demoModeEnabled"
        static let keepoutDebugOverlay = "eride.keepoutDebugOverlay"
        static let keepAliveEnabled = "eride.keepAliveEnabled"
        static let gpsFallbackEnabled = "eride.gpsFallbackEnabled"
        static let archiveNotificationEnabled = "eride.archiveNotificationEnabled"
        static let httpPreviewEnabled = "eride.httpPreviewEnabled"
        static let httpPreviewPort = "eride.httpPreviewPort"
        static let navSimpleMode = "eride.navSimpleMode"
        static let navTravelMode = "eride.navTravelMode"
        static let weatherAlertEnabled = "eride.weatherAlertEnabled"
        static let recentDestinations = "eride.recentDestinations"
    }
}
