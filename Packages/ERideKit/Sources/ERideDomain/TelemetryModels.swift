import Foundation

/// Logical hardware/sensor domain producing telemetry observations.
public enum TelemetryDomain: String, CaseIterable, Codable, Hashable, Sendable {
    case vehicleHead
    case controller
    case batteryBMS
    case phoneSensor
    case simulator
    case unknown

    public var displayName: String {
        switch self {
        case .vehicleHead: return "原厂车机"
        case .controller: return "电机控制器"
        case .batteryBMS: return "智能 BMS"
        case .phoneSensor: return "手机传感"
        case .simulator: return "演示模拟"
        case .unknown: return "未知来源"
        }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = (try? container.decode(String.self)) ?? ""
        self = TelemetryDomain(rawValue: raw) ?? .unknown
    }
}

/// Identifies the concrete plugin instance and domain that produced an observation.
public struct TelemetryOrigin: Codable, Equatable, Hashable, Sendable {
    public var domain: TelemetryDomain
    public var pluginID: String
    public var displayLabel: String

    public init(domain: TelemetryDomain, pluginID: String, displayLabel: String) {
        self.domain = domain
        self.pluginID = pluginID
        self.displayLabel = displayLabel
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.domain = (try? container.decodeIfPresent(TelemetryDomain.self, forKey: .domain)) ?? .unknown
        self.pluginID = (try? container.decodeIfPresent(String.self, forKey: .pluginID)) ?? ""
        self.displayLabel = (try? container.decodeIfPresent(String.self, forKey: .displayLabel)) ?? self.domain.displayName
    }
}

/// Power load classification level used by themes and power feedback bars.
public enum PowerLevel: String, Codable, Equatable, Sendable {
    case regen = "REGEN"
    case idle = "READY"
    case eco = "ECO"
    case sport = "SPORT"
    case boost = "BOOST"
    case max = "MAX"

    public var chineseLabel: String {
        switch self {
        case .regen: return "动能回收"
        case .idle: return "待命"
        case .eco: return "节能"
        case .sport: return "运动"
        case .boost: return "增压"
        case .max: return "全速爆发"
        }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = (try? container.decode(String.self)) ?? ""
        self = PowerLevel(rawValue: raw) ?? .idle
    }
}

/// Authoritative power state evidence submitted by plugins for auto-ride gating.
public struct PowerEvidence: Codable, Equatable, Sendable {
    public enum State: String, Codable, Equatable, Sendable {
        case on
        case off
        case unknown

        public init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            let raw = (try? container.decode(String.self)) ?? ""
            self = State(rawValue: raw) ?? .unknown
        }
    }

    public enum EligibilityTier: String, Codable, Equatable, Sendable {
        /// Tier 1: ignition-switched controller telemetry or vehicle unlocked/ready state.
        case ignitionSwitched
        /// Tier 1B: always-powered controller active RPM/power motion evidence.
        case motionDerived
        /// Tier 2: active display projection heartbeat.
        case displayLink
        /// Non-triggering source (smart BMS, passive broadcast, phone GPS, standby BLE).
        case ineligible
        case unknown

        public init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            let raw = (try? container.decode(String.self)) ?? ""
            self = EligibilityTier(rawValue: raw) ?? .unknown
        }
    }

    public var origin: TelemetryOrigin
    public var state: State
    public var tier: EligibilityTier
    public var observedUptime: TimeInterval
    public var reason: String

    public init(
        origin: TelemetryOrigin,
        state: State,
        tier: EligibilityTier,
        observedUptime: TimeInterval,
        reason: String = ""
    ) {
        self.origin = origin
        self.state = state
        self.tier = tier
        self.observedUptime = observedUptime
        self.reason = reason
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.origin = (try? container.decodeIfPresent(TelemetryOrigin.self, forKey: .origin))
            ?? TelemetryOrigin(domain: .unknown, pluginID: "", displayLabel: "未知来源")
        self.state = (try? container.decodeIfPresent(State.self, forKey: .state)) ?? .unknown
        self.tier = (try? container.decodeIfPresent(EligibilityTier.self, forKey: .tier)) ?? .unknown
        let uptime = (try? container.decodeIfPresent(TimeInterval.self, forKey: .observedUptime)) ?? 0
        self.observedUptime = uptime.isFinite ? uptime : 0
        self.reason = (try? container.decodeIfPresent(String.self, forKey: .reason)) ?? ""
    }
}

/// Tire pressure and temperature reading with standard alert thresholds.
public struct TirePressureReading: Equatable, Codable, Sendable {
    public static let lowPressureBarThreshold: Double = 1.8
    public static let highPressureBarThreshold: Double = 3.2
    public static let highTempCThreshold: Double = 60.0

    public var frontPressureBar: Double?
    public var frontTemperatureC: Double?
    public var rearPressureBar: Double?
    public var rearTemperatureC: Double?

    public init(
        frontPressureBar: Double? = nil,
        frontTemperatureC: Double? = nil,
        rearPressureBar: Double? = nil,
        rearTemperatureC: Double? = nil
    ) {
        self.frontPressureBar = frontPressureBar
        self.frontTemperatureC = frontTemperatureC
        self.rearPressureBar = rearPressureBar
        self.rearTemperatureC = rearTemperatureC
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.frontPressureBar = (try? container.decodeIfPresent(Double.self, forKey: .frontPressureBar)) ?? nil
        self.frontTemperatureC = (try? container.decodeIfPresent(Double.self, forKey: .frontTemperatureC)) ?? nil
        self.rearPressureBar = (try? container.decodeIfPresent(Double.self, forKey: .rearPressureBar)) ?? nil
        self.rearTemperatureC = (try? container.decodeIfPresent(Double.self, forKey: .rearTemperatureC)) ?? nil
    }

    public var hasSamples: Bool {
        frontPressureBar != nil || frontTemperatureC != nil
            || rearPressureBar != nil || rearTemperatureC != nil
    }

    public var isFrontPressureAlert: Bool {
        guard let p = frontPressureBar else { return false }
        return p < Self.lowPressureBarThreshold || p > Self.highPressureBarThreshold
    }

    public var isRearPressureAlert: Bool {
        guard let p = rearPressureBar else { return false }
        return p < Self.lowPressureBarThreshold || p > Self.highPressureBarThreshold
    }

    public var isFrontTempAlert: Bool {
        guard let t = frontTemperatureC else { return false }
        return t >= Self.highTempCThreshold
    }

    public var isRearTempAlert: Bool {
        guard let t = rearTemperatureC else { return false }
        return t >= Self.highTempCThreshold
    }

    public var hasAnyAlert: Bool {
        isFrontPressureAlert || isRearPressureAlert || isFrontTempAlert || isRearTempAlert
    }

    public var compactBarSummary: String {
        let f = frontPressureBar.flatMap { $0.isFinite ? String(format: "%.1f", $0) : nil } ?? "--"
        let r = rearPressureBar.flatMap { $0.isFinite ? String(format: "%.1f", $0) : nil } ?? "--"
        return "前 \(f) · 后 \(r) bar"
    }

    public var detailedSummary: String {
        let fp = frontPressureBar.flatMap { $0.isFinite ? String(format: "%.1f bar", $0) : nil } ?? "--"
        let ft = frontTemperatureC.flatMap { $0.isFinite ? String(format: " %.0f°C", $0) : nil } ?? ""
        let rp = rearPressureBar.flatMap { $0.isFinite ? String(format: "%.1f bar", $0) : nil } ?? "--"
        let rt = rearTemperatureC.flatMap { $0.isFinite ? String(format: " %.0f°C", $0) : nil } ?? ""
        return "前 \(fp)\(ft)  |  后 \(rp)\(rt)"
    }
}

/// Sanitized telemetry observation produced by a single domain plugin or sensor adapter.
public struct TelemetryObservation: Equatable, Sendable {
    public var origin: TelemetryOrigin
    public var observedUptime: TimeInterval
    public var timestamp: Date

    // Motion / GPS
    public var speedKmh: Double?
    public var altitudeMeters: Double?
    public var headingDegrees: Double?
    public var gpsAccuracyMeters: Double?
    public var hasGPSFix: Bool?
    public var latitudeWGS84: Double?
    public var longitudeWGS84: Double?
    public var leanAngleDeg: Double?
    public var longitudinalG: Double?
    public var lateralG: Double?

    // Powertrain / Controller
    public var motorRPM: Int?
    public var busVoltageVolts: Double?
    public var lineCurrentAmps: Double?
    public var phaseCurrentAmps: Double?
    public var powerWatts: Double?
    public var controllerTempC: Double?
    public var motorTempC: Double?
    public var controllerFaultFlags: UInt32?
    public var controllerGear: Int?
    public var frameRateHz: Double?

    // Battery / Range
    public var batteryPercent: Double?
    public var batteryVoltageVolts: Double?
    public var estimatedRangeKm: Double?

    // Vehicle / Chassis
    public var tirePressure: TirePressureReading?
    public var vehicleMainPowerOn: Bool?
    public var vehicleStatusRaw: UInt16?
    public var referenceSpeedKmh: Double?

    // Evidence & Diagnostics
    public var powerEvidence: PowerEvidence?
    public var diagnostics: [String: String]

    public init(
        origin: TelemetryOrigin,
        observedUptime: TimeInterval,
        timestamp: Date = Date(),
        speedKmh: Double? = nil,
        altitudeMeters: Double? = nil,
        headingDegrees: Double? = nil,
        gpsAccuracyMeters: Double? = nil,
        hasGPSFix: Bool? = nil,
        latitudeWGS84: Double? = nil,
        longitudeWGS84: Double? = nil,
        leanAngleDeg: Double? = nil,
        longitudinalG: Double? = nil,
        lateralG: Double? = nil,
        motorRPM: Int? = nil,
        busVoltageVolts: Double? = nil,
        lineCurrentAmps: Double? = nil,
        phaseCurrentAmps: Double? = nil,
        powerWatts: Double? = nil,
        controllerTempC: Double? = nil,
        motorTempC: Double? = nil,
        controllerFaultFlags: UInt32? = nil,
        controllerGear: Int? = nil,
        frameRateHz: Double? = nil,
        batteryPercent: Double? = nil,
        batteryVoltageVolts: Double? = nil,
        estimatedRangeKm: Double? = nil,
        tirePressure: TirePressureReading? = nil,
        vehicleMainPowerOn: Bool? = nil,
        vehicleStatusRaw: UInt16? = nil,
        referenceSpeedKmh: Double? = nil,
        powerEvidence: PowerEvidence? = nil,
        diagnostics: [String: String] = [:]
    ) {
        self.origin = origin
        self.observedUptime = observedUptime
        self.timestamp = timestamp
        self.speedKmh = speedKmh
        self.altitudeMeters = altitudeMeters
        self.headingDegrees = headingDegrees
        self.gpsAccuracyMeters = gpsAccuracyMeters
        self.hasGPSFix = hasGPSFix
        self.latitudeWGS84 = latitudeWGS84
        self.longitudeWGS84 = longitudeWGS84
        self.leanAngleDeg = leanAngleDeg
        self.longitudinalG = longitudinalG
        self.lateralG = lateralG
        self.motorRPM = motorRPM
        self.busVoltageVolts = busVoltageVolts
        self.lineCurrentAmps = lineCurrentAmps
        self.phaseCurrentAmps = phaseCurrentAmps
        self.powerWatts = powerWatts
        self.controllerTempC = controllerTempC
        self.motorTempC = motorTempC
        self.controllerFaultFlags = controllerFaultFlags
        self.controllerGear = controllerGear
        self.frameRateHz = frameRateHz
        self.batteryPercent = batteryPercent
        self.batteryVoltageVolts = batteryVoltageVolts
        self.estimatedRangeKm = estimatedRangeKm
        self.tirePressure = tirePressure
        self.vehicleMainPowerOn = vehicleMainPowerOn
        self.vehicleStatusRaw = vehicleStatusRaw
        self.referenceSpeedKmh = referenceSpeedKmh
        self.powerEvidence = powerEvidence
        self.diagnostics = diagnostics
    }
}

/// Arbitrated telemetry field identifiers shown in ownership maps and waterfalls.
public enum TelemetryField: String, CaseIterable, Codable, Hashable, Sendable {
    case speed
    case power
    case batteryPercent
    case batteryVoltage
    case range
    case controllerTemp
    case motorTemp
    case tirePressure
    case powerEvidence

    public var title: String {
        switch self {
        case .speed: return "车速"
        case .power: return "功率"
        case .batteryPercent: return "电量 %"
        case .batteryVoltage: return "电压 V"
        case .range: return "续航"
        case .controllerTemp: return "控温"
        case .motorTemp: return "电机温"
        case .tirePressure: return "胎压"
        case .powerEvidence: return "启停触发"
        }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = (try? container.decode(String.self)) ?? ""
        self = TelemetryField(rawValue: raw) ?? .speed
    }
}

/// Records which plugin origin currently owns each arbitrated telemetry field.
public struct FieldOwnershipMap: Equatable, Sendable {
    public var owners: [TelemetryField: TelemetryOrigin]

    public init(owners: [TelemetryField: TelemetryOrigin] = [:]) {
        self.owners = owners
    }

    public subscript(field: TelemetryField) -> TelemetryOrigin? {
        owners[field]
    }
}

/// Single row in the live/preview data-source waterfall UI.
public struct FieldWaterfallRow: Identifiable, Codable, Equatable, Sendable {
    public var id: TelemetryField { field }
    public var field: TelemetryField
    public var activeSourceLabel: String
    public var activeDomain: TelemetryDomain?
    public var activePluginID: String?
    public var isLive: Bool
    public var fallbackChain: [String]

    public init(
        field: TelemetryField,
        activeSourceLabel: String,
        activeDomain: TelemetryDomain? = nil,
        activePluginID: String? = nil,
        isLive: Bool,
        fallbackChain: [String]
    ) {
        self.field = field
        self.activeSourceLabel = activeSourceLabel
        self.activeDomain = activeDomain
        self.activePluginID = activePluginID
        self.isLive = isLive
        self.fallbackChain = fallbackChain
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.field = container.lossyDecode(TelemetryField.self, forKey: .field) ?? .speed
        self.activeSourceLabel = container.lossyDecode(String.self, forKey: .activeSourceLabel) ?? ""
        self.activeDomain = container.lossyDecode(TelemetryDomain.self, forKey: .activeDomain)
        self.activePluginID = container.lossyDecode(String.self, forKey: .activePluginID)
        self.isLive = container.lossyDecode(Bool.self, forKey: .isLive) ?? false
        self.fallbackChain = container.lossyDecodeArray(String.self, forKey: .fallbackChain) ?? []
    }
}

/// Complete data-source waterfall snapshot generated by the field arbiter.
public struct DataSourceWaterfall: Codable, Equatable, Sendable {
    public var rows: [FieldWaterfallRow]
    public var generatedAtUptime: TimeInterval

    public init(rows: [FieldWaterfallRow] = [], generatedAtUptime: TimeInterval = 0) {
        self.rows = rows
        self.generatedAtUptime = generatedAtUptime
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.rows = container.lossyDecodeArray(FieldWaterfallRow.self, forKey: .rows) ?? []
        self.generatedAtUptime = container.lossyDecodeFiniteDouble(forKey: .generatedAtUptime) ?? 0
    }
}

/// Unified arbitrated ride telemetry snapshot with optional hardware fields for fixed-skeleton themes.
public struct UnifiedRideSnapshot: Equatable, Sendable {
    // Session & Computed Counters (non-optional)
    public var timestamp: Date
    public var uptime: TimeInterval
    public var isSimulated: Bool
    public var tripDistanceKm: Double
    public var tripDurationSec: TimeInterval
    public var maxSpeedKmh: Double
    public var avgSpeedKmh: Double
    public var peakPowerWatts: Double
    public var peakRegenWatts: Double
    public var tripEnergyWh: Double
    public var effectiveWhPerKm: Double
    public var circumferenceMeters: Double
    public var speedHistory: [Double]
    public var primaryOrigin: TelemetryOrigin?
    public var ownership: FieldOwnershipMap

    // Hardware & Sensor Fields (all Optional for fixed-skeleton `--` rendering)
    public var speedKmh: Double?
    public var powerWatts: Double?
    public var powerLevel: PowerLevel
    public var motorRPM: Int?
    public var busVoltageVolts: Double?
    public var lineCurrentAmps: Double?
    public var phaseCurrentAmps: Double?
    public var controllerTempC: Double?
    public var motorTempC: Double?
    public var controllerFaultFlags: UInt32?
    public var controllerGear: Int?

    public var batteryPercent: Double?
    public var batteryVoltageVolts: Double?
    public var batteryNominalVoltage: Double?
    public var batteryIsEstimated: Bool
    public var batteryOrigin: TelemetryOrigin?
    public var estimatedRangeKm: Double?
    public var rangeMode: RangeCalculationMode

    public var altitudeMeters: Double?
    public var headingDegrees: Double?
    public var gpsAccuracyMeters: Double?
    public var hasGPSFix: Bool
    public var latitudeWGS84: Double?
    public var longitudeWGS84: Double?
    public var leanAngleDeg: Double?
    public var longitudinalG: Double?
    public var lateralG: Double?

    public var vehicleHeadConnected: Bool
    public var controllerConnected: Bool
    public var controllerDeviceName: String?
    public var controllerFrameRateHz: Double?
    public var batteryBMSConnected: Bool
    public var displayConnected: Bool
    public var displayProjectionActive: Bool
    public var displayStatusText: String
    public var vehicleMainPowerOn: Bool?
    public var vehicleStatusRaw: UInt16?

    public var tirePressure: TirePressureReading?
    public var navigation: NavigationHUDState?
    public var weather: WeatherReading?

    public init(
        timestamp: Date = Date(),
        uptime: TimeInterval = 0,
        isSimulated: Bool = false,
        tripDistanceKm: Double = 0,
        tripDurationSec: TimeInterval = 0,
        maxSpeedKmh: Double = 0,
        avgSpeedKmh: Double = 0,
        peakPowerWatts: Double = 0,
        peakRegenWatts: Double = 0,
        tripEnergyWh: Double = 0,
        effectiveWhPerKm: Double = 28.0,
        circumferenceMeters: Double = 0.8286,
        speedHistory: [Double] = [],
        primaryOrigin: TelemetryOrigin? = nil,
        ownership: FieldOwnershipMap = FieldOwnershipMap(),
        speedKmh: Double? = nil,
        powerWatts: Double? = nil,
        powerLevel: PowerLevel = .idle,
        motorRPM: Int? = nil,
        busVoltageVolts: Double? = nil,
        lineCurrentAmps: Double? = nil,
        phaseCurrentAmps: Double? = nil,
        controllerTempC: Double? = nil,
        motorTempC: Double? = nil,
        controllerFaultFlags: UInt32? = nil,
        controllerGear: Int? = nil,
        batteryPercent: Double? = nil,
        batteryVoltageVolts: Double? = nil,
        batteryNominalVoltage: Double? = nil,
        batteryIsEstimated: Bool = true,
        batteryOrigin: TelemetryOrigin? = nil,
        estimatedRangeKm: Double? = nil,
        rangeMode: RangeCalculationMode = .dynamicMeasuredWhPerKm,
        altitudeMeters: Double? = nil,
        headingDegrees: Double? = nil,
        gpsAccuracyMeters: Double? = nil,
        hasGPSFix: Bool = false,
        latitudeWGS84: Double? = nil,
        longitudeWGS84: Double? = nil,
        leanAngleDeg: Double? = nil,
        longitudinalG: Double? = nil,
        lateralG: Double? = nil,
        vehicleHeadConnected: Bool = false,
        controllerConnected: Bool = false,
        controllerDeviceName: String? = nil,
        controllerFrameRateHz: Double? = nil,
        batteryBMSConnected: Bool = false,
        displayConnected: Bool = false,
        displayProjectionActive: Bool = false,
        displayStatusText: String = "未推流",
        vehicleMainPowerOn: Bool? = nil,
        vehicleStatusRaw: UInt16? = nil,
        tirePressure: TirePressureReading? = nil,
        navigation: NavigationHUDState? = nil,
        weather: WeatherReading? = nil
    ) {
        self.timestamp = timestamp
        self.uptime = uptime
        self.isSimulated = isSimulated
        self.tripDistanceKm = tripDistanceKm
        self.tripDurationSec = tripDurationSec
        self.maxSpeedKmh = maxSpeedKmh
        self.avgSpeedKmh = avgSpeedKmh
        self.peakPowerWatts = peakPowerWatts
        self.peakRegenWatts = peakRegenWatts
        self.tripEnergyWh = tripEnergyWh
        self.effectiveWhPerKm = effectiveWhPerKm
        self.circumferenceMeters = circumferenceMeters
        self.speedHistory = speedHistory
        self.primaryOrigin = primaryOrigin
        self.ownership = ownership
        self.speedKmh = speedKmh
        self.powerWatts = powerWatts
        self.powerLevel = powerLevel
        self.motorRPM = motorRPM
        self.busVoltageVolts = busVoltageVolts
        self.lineCurrentAmps = lineCurrentAmps
        self.phaseCurrentAmps = phaseCurrentAmps
        self.controllerTempC = controllerTempC
        self.motorTempC = motorTempC
        self.controllerFaultFlags = controllerFaultFlags
        self.controllerGear = controllerGear
        self.batteryPercent = batteryPercent
        self.batteryVoltageVolts = batteryVoltageVolts
        self.batteryNominalVoltage = batteryNominalVoltage
        self.batteryIsEstimated = batteryIsEstimated
        self.batteryOrigin = batteryOrigin
        self.estimatedRangeKm = estimatedRangeKm
        self.rangeMode = rangeMode
        self.altitudeMeters = altitudeMeters
        self.headingDegrees = headingDegrees
        self.gpsAccuracyMeters = gpsAccuracyMeters
        self.hasGPSFix = hasGPSFix
        self.latitudeWGS84 = latitudeWGS84
        self.longitudeWGS84 = longitudeWGS84
        self.leanAngleDeg = leanAngleDeg
        self.longitudinalG = longitudinalG
        self.lateralG = lateralG
        self.vehicleHeadConnected = vehicleHeadConnected
        self.controllerConnected = controllerConnected
        self.controllerDeviceName = controllerDeviceName
        self.controllerFrameRateHz = controllerFrameRateHz
        self.batteryBMSConnected = batteryBMSConnected
        self.displayConnected = displayConnected
        self.displayProjectionActive = displayProjectionActive
        self.displayStatusText = displayStatusText
        self.vehicleMainPowerOn = vehicleMainPowerOn
        self.vehicleStatusRaw = vehicleStatusRaw
        self.tirePressure = tirePressure
        self.navigation = navigation
        self.weather = weather
    }

    /// Cardinal direction shorthand (N / NE / E / SE / S / SW / W / NW) or `--` if heading is unavailable.
    public var cardinalHeading: String {
        guard let headingDegrees, headingDegrees.isFinite else { return "--" }
        let dirs = ["N", "NE", "E", "SE", "S", "SW", "W", "NW"]
        let normalized = ((headingDegrees.truncatingRemainder(dividingBy: 360)) + 360)
            .truncatingRemainder(dividingBy: 360)
        let index = Int((normalized + 22.5) / 45.0) % 8
        return dirs[index]
    }

    public var headingFormatted: String {
        guard let headingDegrees, headingDegrees.isFinite else { return "--" }
        let deg = Int(((headingDegrees.truncatingRemainder(dividingBy: 360)) + 360)
            .truncatingRemainder(dividingBy: 360).rounded()) % 360
        return "\(cardinalHeading) \(deg)°"
    }

    public var durationFormatted: String {
        guard tripDurationSec.isFinite, tripDurationSec >= 0 else { return "00:00" }
        let clamped = min(tripDurationSec, Double(Int.max / 2))
        let total = Int(clamped)
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if h > 0 {
            return String(format: "%d:%02d:%02d", h, m, s)
        }
        return String(format: "%02d:%02d", m, s)
    }

    public var batteryStatusWord: String {
        guard let pct = batteryPercent else { return "待读取" }
        if pct >= 60 { return "充足" }
        if pct >= 30 { return "正常" }
        if pct >= 15 { return "偏低" }
        return "低电"
    }
}
