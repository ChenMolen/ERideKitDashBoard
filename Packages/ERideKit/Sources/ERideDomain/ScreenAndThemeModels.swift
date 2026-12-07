import Foundation

/// Safe inset margins for an external or preview display surface.
public struct DashInsets: Codable, Equatable, Hashable, Sendable {
    public var top: Double
    public var left: Double
    public var bottom: Double
    public var right: Double

    public init(top: Double = 0, left: Double = 0, bottom: Double = 0, right: Double = 0) {
        self.top = top
        self.left = left
        self.bottom = bottom
        self.right = right
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.top = container.lossyDecodeFiniteDouble(forKey: .top) ?? 0
        self.left = container.lossyDecodeFiniteDouble(forKey: .left) ?? 0
        self.bottom = container.lossyDecodeFiniteDouble(forKey: .bottom) ?? 0
        self.right = container.lossyDecodeFiniteDouble(forKey: .right) ?? 0
    }
}

/// Anchor region for a reserved keepout overlay on the target display.
public enum KeepoutAnchor: String, Codable, Equatable, Hashable, Sendable {
    case topLeft
    case topRight
    case bottomLeft
    case bottomRight
    case topBar
    case bottomBar
    case leftEdge
    case rightEdge
    case unknown

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = (try? container.decode(String.self)) ?? ""
        self = KeepoutAnchor(rawValue: raw) ?? .unknown
    }
}

/// Rectangular keepout region reserved by native vehicle UI overlays.
public struct KeepoutZone: Identifiable, Codable, Equatable, Hashable, Sendable {
    public var id: String
    public var anchor: KeepoutAnchor
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double
    public var label: String

    public init(
        id: String,
        anchor: KeepoutAnchor,
        x: Double,
        y: Double,
        width: Double,
        height: Double,
        label: String = ""
    ) {
        self.id = id
        self.anchor = anchor
        self.x = x
        self.y = y
        self.width = width
        self.height = height
        self.label = label
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = container.lossyDecode(String.self, forKey: .id) ?? "keepout"
        self.anchor = container.lossyDecode(KeepoutAnchor.self, forKey: .anchor) ?? .unknown
        self.x = container.lossyDecodeFiniteDouble(forKey: .x) ?? 0
        self.y = container.lossyDecodeFiniteDouble(forKey: .y) ?? 0
        self.width = container.lossyDecodeFiniteDouble(forKey: .width) ?? 0
        self.height = container.lossyDecodeFiniteDouble(forKey: .height) ?? 0
        self.label = container.lossyDecode(String.self, forKey: .label) ?? ""
    }
}

/// Display resolution, keepout geometry, and encoding target profile for rendering.
public struct DashScreenProfile: Identifiable, Codable, Equatable, Hashable, Sendable {
    public var id: String
    public var displayName: String
    public var width: Int
    public var height: Int
    public var insets: DashInsets
    public var floatingKeepout: KeepoutZone?
    public var extraKeepouts: [KeepoutZone]
    public var maxFps: Int
    public var preferredBitrateBps: Int

    public init(
        id: String,
        displayName: String,
        width: Int,
        height: Int,
        insets: DashInsets = DashInsets(),
        floatingKeepout: KeepoutZone? = nil,
        extraKeepouts: [KeepoutZone] = [],
        maxFps: Int = 30,
        preferredBitrateBps: Int = 1_500_000
    ) {
        self.id = id
        self.displayName = displayName
        self.width = max(1, width)
        self.height = max(1, height)
        self.insets = insets
        self.floatingKeepout = floatingKeepout
        self.extraKeepouts = extraKeepouts
        self.maxFps = max(1, maxFps)
        self.preferredBitrateBps = max(100_000, preferredBitrateBps)
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = container.lossyDecode(String.self, forKey: .id) ?? "default_screen"
        self.displayName = container.lossyDecode(String.self, forKey: .displayName) ?? "标准屏"
        let decodedWidth = container.lossyDecode(Int.self, forKey: .width) ?? 848
        let decodedHeight = container.lossyDecode(Int.self, forKey: .height) ?? 480
        self.width = max(1, decodedWidth)
        self.height = max(1, decodedHeight)
        self.insets = container.lossyDecode(DashInsets.self, forKey: .insets) ?? DashInsets()
        self.floatingKeepout = container.lossyDecode(KeepoutZone.self, forKey: .floatingKeepout)
        self.extraKeepouts = container.lossyDecodeArray(KeepoutZone.self, forKey: .extraKeepouts) ?? []
        self.maxFps = max(1, container.lossyDecode(Int.self, forKey: .maxFps) ?? 30)
        self.preferredBitrateBps = max(100_000, container.lossyDecode(Int.self, forKey: .preferredBitrateBps) ?? 1_500_000)
    }

    /// Standard 848x480 widescreen display profile with top and top-right keepout zones.
    public static let standard848x480 = DashScreenProfile(
        id: "screen.848x480",
        displayName: "848×480 标准仪表屏",
        width: 848,
        height: 480,
        insets: DashInsets(top: 46, left: 0, bottom: 0, right: 0),
        floatingKeepout: KeepoutZone(
            id: "top_right_overlay",
            anchor: .topRight,
            x: 616,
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
                width: 848,
                height: 46,
                label: "顶部状态栏"
            )
        ],
        maxFps: 30,
        preferredBitrateBps: 1_500_000
    )
}

/// App appearance preference decoupled from UI frameworks.
public enum AppAppearanceMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case system
    case dark
    case light

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .system: return "跟随系统"
        case .dark: return "深色"
        case .light: return "浅色"
        }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = (try? container.decode(String.self)) ?? ""
        self = AppAppearanceMode(rawValue: raw) ?? .system
    }
}

/// Declarative metadata describing a registered dashboard theme.
public struct ThemeDescriptor: Identifiable, Codable, Equatable, Hashable, Sendable {
    public var id: String
    public var displayName: String
    public var subtitle: String
    public var shortBadge: String
    public var supportsEmbeddedNav: Bool
    public var supportsEmbeddedTPMS: Bool
    public var hasAmbientAnimation: Bool
    public var isLightAppearance: Bool

    public init(
        id: String,
        displayName: String,
        subtitle: String,
        shortBadge: String,
        supportsEmbeddedNav: Bool = true,
        supportsEmbeddedTPMS: Bool = true,
        hasAmbientAnimation: Bool = false,
        isLightAppearance: Bool = false
    ) {
        self.id = id
        self.displayName = displayName
        self.subtitle = subtitle
        self.shortBadge = shortBadge
        self.supportsEmbeddedNav = supportsEmbeddedNav
        self.supportsEmbeddedTPMS = supportsEmbeddedTPMS
        self.hasAmbientAnimation = hasAmbientAnimation
        self.isLightAppearance = isLightAppearance
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = container.lossyDecode(String.self, forKey: .id) ?? ""
        self.displayName = container.lossyDecode(String.self, forKey: .displayName) ?? ""
        self.subtitle = container.lossyDecode(String.self, forKey: .subtitle) ?? ""
        self.shortBadge = container.lossyDecode(String.self, forKey: .shortBadge) ?? ""
        self.supportsEmbeddedNav = container.lossyDecode(Bool.self, forKey: .supportsEmbeddedNav) ?? true
        self.supportsEmbeddedTPMS = container.lossyDecode(Bool.self, forKey: .supportsEmbeddedTPMS) ?? true
        self.hasAmbientAnimation = container.lossyDecode(Bool.self, forKey: .hasAmbientAnimation) ?? false
        self.isLightAppearance = container.lossyDecode(Bool.self, forKey: .isLightAppearance) ?? false
    }
}

/// Frame rendering inputs supplied to the rendering subsystem.
public struct RenderSignals: Equatable, Sendable {
    public var snapshot: UnifiedRideSnapshot
    public var maxSpeedScale: Int
    public var maxPowerWatts: Double
    public var keepoutDebug: Bool
    public var appearanceMode: AppAppearanceMode
    public var nowUptime: TimeInterval

    public init(
        snapshot: UnifiedRideSnapshot,
        maxSpeedScale: Int = 80,
        maxPowerWatts: Double = 3000.0,
        keepoutDebug: Bool = false,
        appearanceMode: AppAppearanceMode = .system,
        nowUptime: TimeInterval = 0
    ) {
        self.snapshot = snapshot
        self.maxSpeedScale = maxSpeedScale
        self.maxPowerWatts = maxPowerWatts
        self.keepoutDebug = keepoutDebug
        self.appearanceMode = appearanceMode
        self.nowUptime = nowUptime
    }
}

/// Two-wheel navigation travel mode.
public enum NavigationTravelMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case ebike = "ebike"
    case bike = "bike"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .ebike: return "电动车"
        case .bike: return "自行车"
        }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = (try? container.decode(String.self)) ?? ""
        self = NavigationTravelMode(rawValue: raw) ?? .ebike
    }
}

/// Navigation session lifecycle status.
public enum NavigationStatus: String, Codable, Equatable, Sendable {
    case idle
    case planning
    case navigating
    case rerouting
    case arrived
    case error

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = (try? container.decode(String.self)) ?? ""
        self = NavigationStatus(rawValue: raw) ?? .idle
    }
}

/// Normalized turn/maneuver classification for HUD arrow rendering.
public enum NavigationManeuverKind: String, Codable, Equatable, Sendable {
    case straight
    case slightLeft
    case slightRight
    case turnLeft
    case turnRight
    case sharpLeft
    case sharpRight
    case uTurn
    case destination

    public var title: String {
        switch self {
        case .straight: return "直行"
        case .slightLeft: return "向左前方"
        case .slightRight: return "向右前方"
        case .turnLeft: return "左转"
        case .turnRight: return "右转"
        case .sharpLeft: return "向左后转"
        case .sharpRight: return "向右后转"
        case .uTurn: return "掉头"
        case .destination: return "到达终点"
        }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = (try? container.decode(String.self)) ?? ""
        self = NavigationManeuverKind(rawValue: raw) ?? .straight
    }

    public static func parse(from action: String, instruction: String) -> NavigationManeuverKind {
        let text = action + " " + instruction
        if text.contains("到达") || text.contains("终点") { return .destination }
        if text.contains("掉头") { return .uTurn }
        if text.contains("左后") { return .sharpLeft }
        if text.contains("右后") { return .sharpRight }
        if text.contains("左前") || text.contains("靠左") { return .slightLeft }
        if text.contains("右前") || text.contains("靠右") { return .slightRight }
        if text.contains("左转") || text.contains("向左") { return .turnLeft }
        if text.contains("右转") || text.contains("向右") { return .turnRight }
        return .straight
    }
}

/// Geographic point with pure-Foundation Haversine distance and forward azimuth bearing.
public struct NavigationGeoPoint: Codable, Equatable, Hashable, Sendable {
    public var latitude: Double
    public var longitude: Double

    public init(latitude: Double, longitude: Double) {
        self.latitude = latitude
        self.longitude = longitude
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.latitude = container.lossyDecodeFiniteDouble(forKey: .latitude) ?? 0
        self.longitude = container.lossyDecodeFiniteDouble(forKey: .longitude) ?? 0
    }

    /// Great-circle distance in meters using the spherical Haversine formula (R = 6,371,000 m).
    public func distanceMeters(to other: NavigationGeoPoint) -> Double {
        guard latitude.isFinite, longitude.isFinite,
              other.latitude.isFinite, other.longitude.isFinite else {
            return .nan
        }
        let earthRadiusMeters = 6_371_000.0
        let lat1 = latitude * .pi / 180.0
        let lat2 = other.latitude * .pi / 180.0
        let dLat = (other.latitude - latitude) * .pi / 180.0
        let dLon = (other.longitude - longitude) * .pi / 180.0

        let sinHalfLat = sin(dLat / 2.0)
        let sinHalfLon = sin(dLon / 2.0)
        let a = sinHalfLat * sinHalfLat + cos(lat1) * cos(lat2) * sinHalfLon * sinHalfLon
        let clampedA = min(1.0, max(0.0, a))
        let c = 2.0 * atan2(sqrt(clampedA), sqrt(1.0 - clampedA))
        return earthRadiusMeters * c
    }

    /// Forward azimuth bearing from self to `other` in degrees [0, 360), clockwise from true north.
    public func bearingDegrees(to other: NavigationGeoPoint) -> Double {
        guard latitude.isFinite, longitude.isFinite,
              other.latitude.isFinite, other.longitude.isFinite else {
            return .nan
        }
        let lat1 = latitude * .pi / 180.0
        let lat2 = other.latitude * .pi / 180.0
        let dLon = (other.longitude - longitude) * .pi / 180.0
        let y = sin(dLon) * cos(lat2)
        let x = cos(lat1) * sin(lat2) - sin(lat1) * cos(lat2) * cos(dLon)
        let deg = atan2(y, x) * 180.0 / .pi
        return (deg + 360.0).truncatingRemainder(dividingBy: 360.0)
    }
}

/// Point of interest / saved destination.
public struct NavigationPOI: Identifiable, Codable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var address: String
    public var location: NavigationGeoPoint
    public var distanceMeters: Double?

    public init(
        id: String,
        name: String,
        address: String,
        location: NavigationGeoPoint,
        distanceMeters: Double? = nil
    ) {
        self.id = id
        self.name = name
        self.address = address
        self.location = location
        self.distanceMeters = distanceMeters
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = container.lossyDecode(String.self, forKey: .id) ?? UUID().uuidString
        self.name = container.lossyDecode(String.self, forKey: .name) ?? ""
        self.address = container.lossyDecode(String.self, forKey: .address) ?? ""
        self.location = container.lossyDecode(NavigationGeoPoint.self, forKey: .location)
            ?? NavigationGeoPoint(latitude: 0, longitude: 0)
        self.distanceMeters = container.lossyDecodeFiniteDouble(forKey: .distanceMeters)
    }
}

/// Single step in a cycling navigation route.
public struct NavigationRouteStep: Codable, Equatable, Sendable {
    public var instruction: String
    public var roadName: String
    public var action: String
    public var maneuver: NavigationManeuverKind
    public var distanceMeters: Double
    public var durationSeconds: Double
    public var polyline: [NavigationGeoPoint]

    public init(
        instruction: String,
        roadName: String,
        action: String,
        maneuver: NavigationManeuverKind,
        distanceMeters: Double,
        durationSeconds: Double,
        polyline: [NavigationGeoPoint]
    ) {
        self.instruction = instruction
        self.roadName = roadName
        self.action = action
        self.maneuver = maneuver
        self.distanceMeters = distanceMeters
        self.durationSeconds = durationSeconds
        self.polyline = polyline
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.instruction = container.lossyDecode(String.self, forKey: .instruction) ?? ""
        self.roadName = container.lossyDecode(String.self, forKey: .roadName) ?? ""
        self.action = container.lossyDecode(String.self, forKey: .action) ?? ""
        self.maneuver = container.lossyDecode(NavigationManeuverKind.self, forKey: .maneuver) ?? .straight
        self.distanceMeters = container.lossyDecodeFiniteDouble(forKey: .distanceMeters) ?? 0
        self.durationSeconds = container.lossyDecodeFiniteDouble(forKey: .durationSeconds) ?? 0
        self.polyline = container.lossyDecodeArray(NavigationGeoPoint.self, forKey: .polyline) ?? []
    }
}

/// Full cycling navigation route.
public struct NavigationRoute: Codable, Equatable, Sendable {
    public var destination: NavigationPOI
    public var travelMode: NavigationTravelMode
    public var totalDistanceMeters: Double
    public var totalDurationSeconds: Double
    public var steps: [NavigationRouteStep]

    public var allPoints: [NavigationGeoPoint] {
        steps.flatMap(\.polyline)
    }

    public init(
        destination: NavigationPOI,
        travelMode: NavigationTravelMode,
        totalDistanceMeters: Double,
        totalDurationSeconds: Double,
        steps: [NavigationRouteStep]
    ) {
        self.destination = destination
        self.travelMode = travelMode
        self.totalDistanceMeters = totalDistanceMeters
        self.totalDurationSeconds = totalDurationSeconds
        self.steps = steps
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.destination = container.lossyDecode(NavigationPOI.self, forKey: .destination)
            ?? NavigationPOI(id: "", name: "", address: "", location: NavigationGeoPoint(latitude: 0, longitude: 0))
        self.travelMode = container.lossyDecode(NavigationTravelMode.self, forKey: .travelMode) ?? .ebike
        self.totalDistanceMeters = container.lossyDecodeFiniteDouble(forKey: .totalDistanceMeters) ?? 0
        self.totalDurationSeconds = container.lossyDecodeFiniteDouble(forKey: .totalDurationSeconds) ?? 0
        self.steps = container.lossyDecodeArray(NavigationRouteStep.self, forKey: .steps) ?? []
    }
}

/// Heading-relative projected route point in normalized coordinates [-1, 1], with +y forward.
public struct ProjectedRoutePoint: Codable, Equatable, Sendable {
    public var x: Double
    public var y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.x = container.lossyDecodeFiniteDouble(forKey: .x) ?? 0
        self.y = container.lossyDecodeFiniteDouble(forKey: .y) ?? 0
    }
}

/// Navigation HUD projection state consumed by rendering themes.
public struct NavigationHUDState: Equatable, Sendable {
    public var status: NavigationStatus
    public var simpleMode: Bool
    public var destinationName: String
    public var maneuver: NavigationManeuverKind
    public var nextRoadName: String
    public var instruction: String
    public var distanceToManeuverMeters: Double
    public var remainingDistanceMeters: Double
    public var remainingDurationSeconds: Double
    public var headingDegrees: Double
    public var projectedRoutePoints: [ProjectedRoutePoint]
    public var isRerouting: Bool
    public var darkMapImageData: Data?

    public init(
        status: NavigationStatus = .idle,
        simpleMode: Bool = false,
        destinationName: String = "",
        maneuver: NavigationManeuverKind = .straight,
        nextRoadName: String = "",
        instruction: String = "",
        distanceToManeuverMeters: Double = 0,
        remainingDistanceMeters: Double = 0,
        remainingDurationSeconds: Double = 0,
        headingDegrees: Double = 0,
        projectedRoutePoints: [ProjectedRoutePoint] = [],
        isRerouting: Bool = false,
        darkMapImageData: Data? = nil
    ) {
        self.status = status
        self.simpleMode = simpleMode
        self.destinationName = destinationName
        self.maneuver = maneuver
        self.nextRoadName = nextRoadName
        self.instruction = instruction
        self.distanceToManeuverMeters = distanceToManeuverMeters
        self.remainingDistanceMeters = remainingDistanceMeters
        self.remainingDurationSeconds = remainingDurationSeconds
        self.headingDegrees = headingDegrees
        self.projectedRoutePoints = projectedRoutePoints
        self.isRerouting = isRerouting
        self.darkMapImageData = darkMapImageData
    }

    public var formattedManeuverDistance: String {
        guard distanceToManeuverMeters.isFinite, distanceToManeuverMeters >= 0 else { return "--" }
        if distanceToManeuverMeters >= 995.0 {
            return String(format: "%.1fkm", distanceToManeuverMeters / 1000.0)
        }
        let rounded = Int((distanceToManeuverMeters / 10.0).rounded()) * 10
        return "\(max(10, rounded))米"
    }

    public var formattedRemainingDistance: String {
        guard remainingDistanceMeters.isFinite, remainingDistanceMeters >= 0 else { return "--" }
        if remainingDistanceMeters >= 999.5 {
            return String(format: "%.1fkm", remainingDistanceMeters / 1000.0)
        }
        return "\(Int(remainingDistanceMeters.rounded()))m"
    }

    public var formattedRemainingTime: String {
        guard remainingDurationSeconds.isFinite, remainingDurationSeconds >= 0 else { return "--" }
        let clampedMinutes = min((remainingDurationSeconds / 60.0).rounded(), Double(Int.max / 2))
        let mins = max(1, Int(clampedMinutes))
        if mins >= 60 {
            return "\(mins / 60)时\(mins % 60)分"
        }
        return "约\(mins)分"
    }
}

/// Severity level for precipitation alerts shown on the dashboard.
public enum WeatherAlertLevel: Int, Codable, Equatable, Comparable, Sendable {
    case none = 0
    case rainLater = 1
    case rainingNow = 2

    public static func < (lhs: WeatherAlertLevel, rhs: WeatherAlertLevel) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = (try? container.decode(Int.self)) ?? 0
        self = WeatherAlertLevel(rawValue: raw) ?? .none
    }
}

/// Real-time weather and precipitation banner state.
public struct WeatherReading: Codable, Equatable, Sendable {
    public static let bannerShowSec: TimeInterval = 12.0
    public static let bannerRepeatSec: TimeInterval = 600.0

    public var conditionText: String
    public var temperatureC: Double?
    public var alertLevel: WeatherAlertLevel
    public var alertText: String
    public var alertSinceUptime: TimeInterval

    public init(
        conditionText: String = "",
        temperatureC: Double? = nil,
        alertLevel: WeatherAlertLevel = .none,
        alertText: String = "",
        alertSinceUptime: TimeInterval = 0
    ) {
        self.conditionText = conditionText
        self.temperatureC = temperatureC
        self.alertLevel = alertLevel
        self.alertText = alertText
        self.alertSinceUptime = alertSinceUptime
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.conditionText = container.lossyDecode(String.self, forKey: .conditionText) ?? ""
        self.temperatureC = container.lossyDecodeFiniteDouble(forKey: .temperatureC)
        self.alertLevel = container.lossyDecode(WeatherAlertLevel.self, forKey: .alertLevel) ?? .none
        self.alertText = container.lossyDecode(String.self, forKey: .alertText) ?? ""
        self.alertSinceUptime = container.lossyDecodeFiniteDouble(forKey: .alertSinceUptime) ?? 0
    }

    public var hasData: Bool {
        !conditionText.isEmpty || temperatureC != nil
    }

    /// Computes banner opacity at `nowUptime` using a 12s show window repeated every 600s.
    public func bannerAlpha(atUptime nowUptime: TimeInterval) -> Double {
        guard nowUptime.isFinite, alertSinceUptime.isFinite,
              alertLevel > .none, alertSinceUptime > 0, !alertText.isEmpty else { return 0 }
        let age = nowUptime - alertSinceUptime
        guard age >= 0 else { return 0 }
        let cycle = age.truncatingRemainder(dividingBy: Self.bannerRepeatSec)
        guard cycle < Self.bannerShowSec else { return 0 }
        let fadeIn = max(0.0, min(1.0, cycle / 0.35))
        let fadeOut = max(0.0, min(1.0, (Self.bannerShowSec - cycle) / 0.6))
        return min(fadeIn, fadeOut)
    }
}
