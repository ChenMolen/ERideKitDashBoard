import Foundation

/// Battery pack nominal voltage platform (auto-detect or 48V–96V).
public enum BatteryVoltagePlatform: Int, CaseIterable, Identifiable, Codable, Sendable {
    case auto = 0
    case v48 = 48
    case v60 = 60
    case v72 = 72
    case v84 = 84
    case v96 = 96

    public var id: Int { rawValue }

    public var displayName: String {
        switch self {
        case .auto: return "自动识别 (48V–96V)"
        case .v48: return "48V 平台"
        case .v60: return "60V 平台"
        case .v72: return "72V 平台"
        case .v84: return "84V 平台"
        case .v96: return "96V 平台"
        }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = (try? container.decode(Int.self)) ?? 0
        self = BatteryVoltagePlatform(rawValue: raw) ?? .auto
    }
}

/// Battery cell chemistry used by OCV curves and voltage-based SOC estimation.
public enum BatteryChemistry: String, CaseIterable, Identifiable, Codable, Sendable {
    case ncm = "ncm"
    case lfp = "lfp"
    case leadAcid = "lead"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .ncm: return "三元锂 (NCM)"
        case .lfp: return "磷酸铁锂 (LFP)"
        case .leadAcid: return "铅酸 / 石墨烯"
        }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = (try? container.decode(String.self)) ?? ""
        self = BatteryChemistry(rawValue: raw) ?? .ncm
    }
}

/// Battery SOC resolution preference for Slot 4 (Battery & Range).
public enum BatteryPercentSourcePreference: String, CaseIterable, Identifiable, Codable, Sendable {
    case automatic = "automatic"
    case preferVehicleOrBMS = "prefer_vehicle_or_bms"
    case voltageEstimatedOnly = "voltage_estimated_only"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .automatic: return "自动组合（优先 BMS / 车机，缺省时电压估算）"
        case .preferVehicleOrBMS: return "优先原厂车机 / BMS 电量"
        case .voltageEstimatedOnly: return "仅根据电压压降估算"
        }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = (try? container.decode(String.self)) ?? ""
        self = BatteryPercentSourcePreference(rawValue: raw) ?? .automatic
    }
}

/// Remaining range calculation algorithm.
public enum RangeCalculationMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case dynamicMeasuredWhPerKm = "dynamic_measured"
    case fixedWhPerKm = "fixed_wh_per_km"
    case vehicleReported = "vehicle_reported"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .dynamicMeasuredWhPerKm: return "实测动态电耗（推荐改装车）"
        case .fixedWhPerKm: return "可用电量 ÷ 固定 Wh/km"
        case .vehicleReported: return "车机 / BMS 原生续航"
        }
    }

    public var shortName: String {
        switch self {
        case .dynamicMeasuredWhPerKm: return "动态电耗"
        case .fixedWhPerKm: return "固定电耗"
        case .vehicleReported: return "车机原厂"
        }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = (try? container.decode(String.self)) ?? ""
        self = RangeCalculationMode(rawValue: raw) ?? .dynamicMeasuredWhPerKm
    }
}

/// Physical battery pack parameters and SOC source preference for Slot 4.
public struct BatteryPackSpec: Codable, Equatable, Sendable {
    public var platform: BatteryVoltagePlatform
    public var chemistry: BatteryChemistry
    public var capacityAh: Double
    public var baseWhPerKm: Double
    public var autoLearnWhPerKm: Bool
    public var learnedWhPerKmSummary: String
    public var batteryPercentSourcePreference: BatteryPercentSourcePreference

    public init(
        platform: BatteryVoltagePlatform = .auto,
        chemistry: BatteryChemistry = .ncm,
        capacityAh: Double = 30.0,
        baseWhPerKm: Double = 28.0,
        autoLearnWhPerKm: Bool = true,
        learnedWhPerKmSummary: String = "尚无足够有效骑行（需 ≥1 km），暂用默认 28.0 Wh/km",
        batteryPercentSourcePreference: BatteryPercentSourcePreference = .automatic
    ) {
        self.platform = platform
        self.chemistry = chemistry
        self.capacityAh = Self.sanitizeCapacity(capacityAh)
        self.baseWhPerKm = Self.sanitizeBaseWhPerKm(baseWhPerKm)
        self.autoLearnWhPerKm = autoLearnWhPerKm
        self.learnedWhPerKmSummary = learnedWhPerKmSummary
        self.batteryPercentSourcePreference = batteryPercentSourcePreference
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.platform = container.lossyDecode(BatteryVoltagePlatform.self, forKey: .platform) ?? .auto
        self.chemistry = container.lossyDecode(BatteryChemistry.self, forKey: .chemistry) ?? .ncm
        let cap = container.lossyDecodeFiniteDouble(forKey: .capacityAh) ?? 30.0
        self.capacityAh = Self.sanitizeCapacity(cap)
        let base = container.lossyDecodeFiniteDouble(forKey: .baseWhPerKm) ?? 28.0
        self.baseWhPerKm = Self.sanitizeBaseWhPerKm(base)
        self.autoLearnWhPerKm = container.lossyDecode(Bool.self, forKey: .autoLearnWhPerKm) ?? true
        self.learnedWhPerKmSummary = container.lossyDecode(String.self, forKey: .learnedWhPerKmSummary)
            ?? "尚无足够有效骑行（需 ≥1 km），暂用默认 28.0 Wh/km"
        self.batteryPercentSourcePreference = container.lossyDecode(
            BatteryPercentSourcePreference.self,
            forKey: .batteryPercentSourcePreference
        ) ?? .automatic
    }

    private static func sanitizeCapacity(_ value: Double) -> Double {
        (value.isFinite && value > 1.0) ? value : 30.0
    }

    private static func sanitizeBaseWhPerKm(_ value: Double) -> Double {
        (value.isFinite && value > 5.0) ? value : 28.0
    }
}

/// Wheel circumference calibration parameters owned by a vehicle profile.
public struct CalibrationSpec: Codable, Equatable, Sendable {
    public static let defaultCircumferenceMeters: Double = 0.8286

    public var circumferenceMeters: Double
    public var previousCircumferenceMeters: Double
    public var lastCalibrationSummary: String

    public init(
        circumferenceMeters: Double = CalibrationSpec.defaultCircumferenceMeters,
        previousCircumferenceMeters: Double = CalibrationSpec.defaultCircumferenceMeters,
        lastCalibrationSummary: String = "默认等效周长 (0.8286 m)"
    ) {
        self.circumferenceMeters = Self.clampCircumference(circumferenceMeters)
        self.previousCircumferenceMeters = Self.clampCircumference(previousCircumferenceMeters)
        self.lastCalibrationSummary = lastCalibrationSummary
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let current = container.lossyDecodeFiniteDouble(forKey: .circumferenceMeters)
            ?? Self.defaultCircumferenceMeters
        let previous = container.lossyDecodeFiniteDouble(forKey: .previousCircumferenceMeters)
            ?? Self.defaultCircumferenceMeters
        self.circumferenceMeters = Self.clampCircumference(current)
        self.previousCircumferenceMeters = Self.clampCircumference(previous)
        self.lastCalibrationSummary = container.lossyDecode(String.self, forKey: .lastCalibrationSummary)
            ?? "默认等效周长 (0.8286 m)"
    }

    private static func clampCircumference(_ value: Double) -> Double {
        guard value.isFinite, value >= 0.20, value <= 3.50 else {
            return defaultCircumferenceMeters
        }
        return value
    }
}

/// Gauge scale limits for speedometer and power meter bars.
public struct ScaleSpec: Codable, Equatable, Sendable {
    public static let speedScaleOptions = [60, 80, 100, 120]

    public var maxSpeedScale: Int
    public var maxPowerWatts: Double

    public init(maxSpeedScale: Int = 80, maxPowerWatts: Double = 3000.0) {
        self.maxSpeedScale = Self.speedScaleOptions.contains(maxSpeedScale) ? maxSpeedScale : 80
        self.maxPowerWatts = (maxPowerWatts.isFinite && maxPowerWatts >= 500) ? maxPowerWatts : 3000.0
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let scale = container.lossyDecode(Int.self, forKey: .maxSpeedScale) ?? 80
        let power = container.lossyDecodeFiniteDouble(forKey: .maxPowerWatts) ?? 3000.0
        self.maxSpeedScale = Self.speedScaleOptions.contains(scale) ? scale : 80
        self.maxPowerWatts = (power.isFinite && power >= 500) ? power : 3000.0
    }
}

/// Per-field telemetry domain priority policy with decoupled battery `%` and `V` chains.
public struct FieldAuthorityPolicy: Codable, Equatable, Sendable {
    public var speedPriority: [TelemetryDomain]
    public var powerPriority: [TelemetryDomain]
    public var batteryPercentPriority: [TelemetryDomain]
    public var batteryVoltagePriority: [TelemetryDomain]
    public var rangePriority: [TelemetryDomain]
    public var tempPriority: [TelemetryDomain]
    public var tirePressurePriority: [TelemetryDomain]
    public var allowVoltageEstimatedSOCFallback: Bool

    public enum CodingKeys: String, CodingKey {
        case speedPriority
        case powerPriority
        case batteryPercentPriority
        case batteryVoltagePriority
        case rangePriority
        case tempPriority
        case tirePressurePriority
        case allowVoltageEstimatedSOCFallback
    }

    public init(
        speedPriority: [TelemetryDomain] = [.controller, .vehicleHead, .phoneSensor],
        powerPriority: [TelemetryDomain] = [.controller, .vehicleHead, .batteryBMS],
        batteryPercentPriority: [TelemetryDomain] = [.batteryBMS, .vehicleHead, .controller],
        batteryVoltagePriority: [TelemetryDomain] = [.batteryBMS, .controller, .vehicleHead],
        rangePriority: [TelemetryDomain] = [.controller, .vehicleHead, .batteryBMS],
        tempPriority: [TelemetryDomain] = [.controller, .batteryBMS, .vehicleHead],
        tirePressurePriority: [TelemetryDomain] = [.vehicleHead, .controller],
        allowVoltageEstimatedSOCFallback: Bool = true
    ) {
        self.speedPriority = speedPriority
        self.powerPriority = powerPriority
        self.batteryPercentPriority = batteryPercentPriority
        self.batteryVoltagePriority = batteryVoltagePriority
        self.rangePriority = rangePriority
        self.tempPriority = tempPriority
        self.tirePressurePriority = tirePressurePriority
        self.allowVoltageEstimatedSOCFallback = allowVoltageEstimatedSOCFallback
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.speedPriority = Self.decodeDomainList(container, forKey: .speedPriority)
            ?? [.controller, .vehicleHead, .phoneSensor]
        self.powerPriority = Self.decodeDomainList(container, forKey: .powerPriority)
            ?? [.controller, .vehicleHead, .batteryBMS]
        self.batteryPercentPriority = Self.decodeDomainList(container, forKey: .batteryPercentPriority)
            ?? [.batteryBMS, .vehicleHead, .controller]
        self.batteryVoltagePriority = Self.decodeDomainList(container, forKey: .batteryVoltagePriority)
            ?? [.batteryBMS, .controller, .vehicleHead]
        self.rangePriority = Self.decodeDomainList(container, forKey: .rangePriority)
            ?? [.controller, .vehicleHead, .batteryBMS]
        self.tempPriority = Self.decodeDomainList(container, forKey: .tempPriority)
            ?? [.controller, .batteryBMS, .vehicleHead]
        self.tirePressurePriority = Self.decodeDomainList(container, forKey: .tirePressurePriority)
            ?? [.vehicleHead, .controller]
        self.allowVoltageEstimatedSOCFallback = container.lossyDecode(
            Bool.self,
            forKey: .allowVoltageEstimatedSOCFallback
        ) ?? true
    }

    private static func decodeDomainList(
        _ container: KeyedDecodingContainer<CodingKeys>,
        forKey key: CodingKeys
    ) -> [TelemetryDomain]? {
        guard container.contains(key) else { return nil }
        if (try? container.decodeNil(forKey: key)) == true { return nil }
        guard var arrayContainer = try? container.nestedUnkeyedContainer(forKey: key) else {
            return nil
        }
        var domains: [TelemetryDomain] = []
        while !arrayContainer.isAtEnd {
            if let rawString = try? arrayContainer.decode(String.self) {
                domains.append(TelemetryDomain(rawValue: rawString) ?? .unknown)
            } else {
                _ = try? arrayContainer.decode(LossySkipElement.self)
            }
        }
        return domains
    }
}

/// 5-state anti-false-trigger auto-ride and auto-archive policy thresholds.
public struct AutoRidePolicy: Codable, Equatable, Sendable {
    public var enabled: Bool
    public var autoStartProjectionOnPowerOn: Bool
    public var autoArchiveOnPowerOff: Bool
    public var gracePeriodSeconds: Int
    public var promotionMinSpeedKmh: Double
    public var promotionSpeedDurationSec: TimeInterval
    public var promotionMinDistanceMeters: Double
    public var promotionMinPowerWatts: Double
    public var promotionPowerDurationSec: TimeInterval
    public var motionVetoSpeedKmh: Double
    public var motionVetoPowerWatts: Double
    public var powerOffDebounceSeconds: TimeInterval
    public var archiveMinDistanceKm: Double
    public var archiveMinActiveSeconds: TimeInterval
    public var allowDisplayLinkPowerEvidence: Bool
    public var allowMotionDerivedPowerEvidence: Bool

    public init(
        enabled: Bool = true,
        autoStartProjectionOnPowerOn: Bool = true,
        autoArchiveOnPowerOff: Bool = true,
        gracePeriodSeconds: Int = 30,
        promotionMinSpeedKmh: Double = 5.0,
        promotionSpeedDurationSec: TimeInterval = 5.0,
        promotionMinDistanceMeters: Double = 50.0,
        promotionMinPowerWatts: Double = 150.0,
        promotionPowerDurationSec: TimeInterval = 3.0,
        motionVetoSpeedKmh: Double = 3.0,
        motionVetoPowerWatts: Double = 100.0,
        powerOffDebounceSeconds: TimeInterval = 3.0,
        archiveMinDistanceKm: Double = 0.10,
        archiveMinActiveSeconds: TimeInterval = 30.0,
        allowDisplayLinkPowerEvidence: Bool = true,
        allowMotionDerivedPowerEvidence: Bool = true
    ) {
        self.enabled = enabled
        self.autoStartProjectionOnPowerOn = autoStartProjectionOnPowerOn
        self.autoArchiveOnPowerOff = autoArchiveOnPowerOff
        self.gracePeriodSeconds = max(10, min(300, gracePeriodSeconds))
        self.promotionMinSpeedKmh = Self.sanitizeNonNegative(promotionMinSpeedKmh, defaultValue: 5.0)
        self.promotionSpeedDurationSec = Self.sanitizeNonNegative(promotionSpeedDurationSec, defaultValue: 5.0)
        self.promotionMinDistanceMeters = Self.sanitizeNonNegative(promotionMinDistanceMeters, defaultValue: 50.0)
        self.promotionMinPowerWatts = Self.sanitizeNonNegative(promotionMinPowerWatts, defaultValue: 150.0)
        self.promotionPowerDurationSec = Self.sanitizeNonNegative(promotionPowerDurationSec, defaultValue: 3.0)
        self.motionVetoSpeedKmh = Self.sanitizeNonNegative(motionVetoSpeedKmh, defaultValue: 3.0)
        self.motionVetoPowerWatts = Self.sanitizeNonNegative(motionVetoPowerWatts, defaultValue: 100.0)
        self.powerOffDebounceSeconds = Self.sanitizeNonNegative(powerOffDebounceSeconds, defaultValue: 3.0)
        self.archiveMinDistanceKm = Self.sanitizeNonNegative(archiveMinDistanceKm, defaultValue: 0.10)
        self.archiveMinActiveSeconds = Self.sanitizeNonNegative(archiveMinActiveSeconds, defaultValue: 30.0)
        self.allowDisplayLinkPowerEvidence = allowDisplayLinkPowerEvidence
        self.allowMotionDerivedPowerEvidence = allowMotionDerivedPowerEvidence
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.enabled = container.lossyDecode(Bool.self, forKey: .enabled) ?? true
        self.autoStartProjectionOnPowerOn = container.lossyDecode(Bool.self, forKey: .autoStartProjectionOnPowerOn) ?? true
        self.autoArchiveOnPowerOff = container.lossyDecode(Bool.self, forKey: .autoArchiveOnPowerOff) ?? true
        let grace = container.lossyDecode(Int.self, forKey: .gracePeriodSeconds) ?? 30
        self.gracePeriodSeconds = max(10, min(300, grace))
        self.promotionMinSpeedKmh = Self.sanitizeNonNegative(
            container.lossyDecodeFiniteDouble(forKey: .promotionMinSpeedKmh) ?? 5.0,
            defaultValue: 5.0
        )
        self.promotionSpeedDurationSec = Self.sanitizeNonNegative(
            container.lossyDecodeFiniteDouble(forKey: .promotionSpeedDurationSec) ?? 5.0,
            defaultValue: 5.0
        )
        self.promotionMinDistanceMeters = Self.sanitizeNonNegative(
            container.lossyDecodeFiniteDouble(forKey: .promotionMinDistanceMeters) ?? 50.0,
            defaultValue: 50.0
        )
        self.promotionMinPowerWatts = Self.sanitizeNonNegative(
            container.lossyDecodeFiniteDouble(forKey: .promotionMinPowerWatts) ?? 150.0,
            defaultValue: 150.0
        )
        self.promotionPowerDurationSec = Self.sanitizeNonNegative(
            container.lossyDecodeFiniteDouble(forKey: .promotionPowerDurationSec) ?? 3.0,
            defaultValue: 3.0
        )
        self.motionVetoSpeedKmh = Self.sanitizeNonNegative(
            container.lossyDecodeFiniteDouble(forKey: .motionVetoSpeedKmh) ?? 3.0,
            defaultValue: 3.0
        )
        self.motionVetoPowerWatts = Self.sanitizeNonNegative(
            container.lossyDecodeFiniteDouble(forKey: .motionVetoPowerWatts) ?? 100.0,
            defaultValue: 100.0
        )
        self.powerOffDebounceSeconds = Self.sanitizeNonNegative(
            container.lossyDecodeFiniteDouble(forKey: .powerOffDebounceSeconds) ?? 3.0,
            defaultValue: 3.0
        )
        self.archiveMinDistanceKm = Self.sanitizeNonNegative(
            container.lossyDecodeFiniteDouble(forKey: .archiveMinDistanceKm) ?? 0.10,
            defaultValue: 0.10
        )
        self.archiveMinActiveSeconds = Self.sanitizeNonNegative(
            container.lossyDecodeFiniteDouble(forKey: .archiveMinActiveSeconds) ?? 30.0,
            defaultValue: 30.0
        )
        self.allowDisplayLinkPowerEvidence = container.lossyDecode(Bool.self, forKey: .allowDisplayLinkPowerEvidence) ?? true
        self.allowMotionDerivedPowerEvidence = container.lossyDecode(Bool.self, forKey: .allowMotionDerivedPowerEvidence) ?? true
    }

    private static func sanitizeNonNegative(_ value: Double, defaultValue: Double) -> Double {
        (value.isFinite && value >= 0) ? value : defaultValue
    }
}

/// Remaining-range calculation policy for a vehicle profile.
public struct RangePolicy: Codable, Equatable, Sendable {
    public var mode: RangeCalculationMode
    public var fallbackToCalculatedWhenVehicleUnavailable: Bool

    public init(
        mode: RangeCalculationMode = .dynamicMeasuredWhPerKm,
        fallbackToCalculatedWhenVehicleUnavailable: Bool = true
    ) {
        self.mode = mode
        self.fallbackToCalculatedWhenVehicleUnavailable = fallbackToCalculatedWhenVehicleUnavailable
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.mode = container.lossyDecode(RangeCalculationMode.self, forKey: .mode) ?? .dynamicMeasuredWhPerKm
        self.fallbackToCalculatedWhenVehicleUnavailable = container.lossyDecode(
            Bool.self,
            forKey: .fallbackToCalculatedWhenVehicleUnavailable
        ) ?? true
    }
}

private struct LossyPluginConfigKey: CodingKey {
    var stringValue: String
    var intValue: Int? { nil }

    init?(stringValue: String) {
        self.stringValue = stringValue
    }

    init?(intValue: Int) {
        nil
    }
}

/// Multi-vehicle configuration aggregating 4 hardware slots, policies, and per-plugin opaque JSON configs.
public struct VehicleProfile: Identifiable, Codable, Equatable, Sendable {
    public static let currentSchemaVersion = 1

    public var schemaVersion: Int
    public var id: UUID
    public var name: String
    public var vehiclePluginID: String?
    public var displayPluginID: String?
    public var controllerPluginID: String?
    public var batteryPluginID: String?
    public var batteryPack: BatteryPackSpec
    public var calibration: CalibrationSpec
    public var scale: ScaleSpec
    public var fieldAuthority: FieldAuthorityPolicy
    public var autoRide: AutoRidePolicy
    public var rangePolicy: RangePolicy
    public var pluginConfigs: [String: Data]
    public var createdAt: Date
    public var updatedAt: Date

    public init(
        schemaVersion: Int = VehicleProfile.currentSchemaVersion,
        id: UUID = UUID(),
        name: String,
        vehiclePluginID: String? = nil,
        displayPluginID: String? = nil,
        controllerPluginID: String? = nil,
        batteryPluginID: String? = nil,
        batteryPack: BatteryPackSpec = BatteryPackSpec(),
        calibration: CalibrationSpec = CalibrationSpec(),
        scale: ScaleSpec = ScaleSpec(),
        fieldAuthority: FieldAuthorityPolicy = FieldAuthorityPolicy(),
        autoRide: AutoRidePolicy = AutoRidePolicy(),
        rangePolicy: RangePolicy = RangePolicy(),
        pluginConfigs: [String: Data] = [:],
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.schemaVersion = schemaVersion
        self.id = id
        self.name = name
        self.vehiclePluginID = vehiclePluginID
        self.displayPluginID = displayPluginID
        self.controllerPluginID = controllerPluginID
        self.batteryPluginID = batteryPluginID
        self.batteryPack = batteryPack
        self.calibration = calibration
        self.scale = scale
        self.fieldAuthority = fieldAuthority
        self.autoRide = autoRide
        self.rangePolicy = rangePolicy
        self.pluginConfigs = pluginConfigs
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.schemaVersion = container.lossyDecode(Int.self, forKey: .schemaVersion) ?? 1
        self.id = container.lossyDecode(UUID.self, forKey: .id) ?? UUID()
        self.name = container.lossyDecode(String.self, forKey: .name) ?? "未命名车辆"
        self.vehiclePluginID = container.lossyDecode(String.self, forKey: .vehiclePluginID)
        self.displayPluginID = container.lossyDecode(String.self, forKey: .displayPluginID)
        self.controllerPluginID = container.lossyDecode(String.self, forKey: .controllerPluginID)
        self.batteryPluginID = container.lossyDecode(String.self, forKey: .batteryPluginID)
        self.batteryPack = container.lossyDecode(BatteryPackSpec.self, forKey: .batteryPack) ?? BatteryPackSpec()
        self.calibration = container.lossyDecode(CalibrationSpec.self, forKey: .calibration) ?? CalibrationSpec()
        self.scale = container.lossyDecode(ScaleSpec.self, forKey: .scale) ?? ScaleSpec()
        self.fieldAuthority = container.lossyDecode(FieldAuthorityPolicy.self, forKey: .fieldAuthority)
            ?? FieldAuthorityPolicy()
        self.autoRide = container.lossyDecode(AutoRidePolicy.self, forKey: .autoRide) ?? AutoRidePolicy()
        self.rangePolicy = container.lossyDecode(RangePolicy.self, forKey: .rangePolicy) ?? RangePolicy()

        var decodedConfigs: [String: Data] = [:]
        if let configContainer = try? container.nestedContainer(keyedBy: LossyPluginConfigKey.self, forKey: .pluginConfigs) {
            for key in configContainer.allKeys {
                if let data = try? configContainer.decode(Data.self, forKey: key) {
                    decodedConfigs[key.stringValue] = data
                } else if let base64 = try? configContainer.decode(String.self, forKey: key),
                          let data = Data(base64Encoded: base64) {
                    decodedConfigs[key.stringValue] = data
                }
            }
        }
        self.pluginConfigs = decodedConfigs

        let now = Date()
        self.createdAt = container.lossyDecodeDate(forKey: .createdAt) ?? now
        self.updatedAt = container.lossyDecodeDate(forKey: .updatedAt) ?? now
    }

    /// Vendor-neutral parameterized template factory.
    public static func template(
        id: UUID = UUID(),
        name: String,
        vehiclePluginID: String? = nil,
        displayPluginID: String? = nil,
        controllerPluginID: String? = nil,
        batteryPluginID: String? = nil,
        batteryPack: BatteryPackSpec = BatteryPackSpec(),
        calibration: CalibrationSpec = CalibrationSpec(),
        scale: ScaleSpec = ScaleSpec(),
        fieldAuthority: FieldAuthorityPolicy = FieldAuthorityPolicy(),
        autoRide: AutoRidePolicy = AutoRidePolicy(),
        rangePolicy: RangePolicy = RangePolicy(),
        pluginConfigs: [String: Data] = [:],
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) -> VehicleProfile {
        VehicleProfile(
            schemaVersion: currentSchemaVersion,
            id: id,
            name: name,
            vehiclePluginID: vehiclePluginID,
            displayPluginID: displayPluginID,
            controllerPluginID: controllerPluginID,
            batteryPluginID: batteryPluginID,
            batteryPack: batteryPack,
            calibration: calibration,
            scale: scale,
            fieldAuthority: fieldAuthority,
            autoRide: autoRide,
            rangePolicy: rangePolicy,
            pluginConfigs: pluginConfigs,
            createdAt: createdAt,
            updatedAt: updatedAt
        )
    }

    /// Built-in preset for phone-only GPS + IMU rides with no external BLE hardware.
    public static func phoneOnlyPreset(name: String = "纯手机传感骑行") -> VehicleProfile {
        template(
            name: name,
            fieldAuthority: FieldAuthorityPolicy(
                speedPriority: [.phoneSensor],
                powerPriority: [.phoneSensor],
                batteryPercentPriority: [],
                batteryVoltagePriority: [],
                rangePriority: [],
                tempPriority: [],
                tirePressurePriority: [],
                allowVoltageEstimatedSOCFallback: false
            ),
            autoRide: AutoRidePolicy(
                enabled: false,
                autoStartProjectionOnPowerOn: false,
                autoArchiveOnPowerOff: false
            )
        )
    }
}
