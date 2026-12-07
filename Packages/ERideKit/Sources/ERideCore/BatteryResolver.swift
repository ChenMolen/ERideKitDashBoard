import Foundation
import ERideDomain

/// Result of voltage-based battery state-of-charge estimation.
public struct VoltageBatteryEstimate: Equatable, Sendable {
    public var percent: Double
    public var nominalVoltage: Double
    public var compensatedVoltage: Double
    public var estimatedRangeKm: Double
    public var isAvailable: Bool

    public init(
        percent: Double,
        nominalVoltage: Double,
        compensatedVoltage: Double,
        estimatedRangeKm: Double,
        isAvailable: Bool
    ) {
        self.percent = percent
        self.nominalVoltage = nominalVoltage
        self.compensatedVoltage = compensatedVoltage
        self.estimatedRangeKm = estimatedRangeKm
        self.isAvailable = isAvailable
    }
}

/// Bus-voltage SOC estimator supporting 48V–96V platforms × NCM / LFP / LeadAcid chemistries,
/// discharge sag compensation, low-pass EMA smoothing, and 18V hysteresis platform auto-lock.
public struct VoltageBatteryEstimator: Sendable {
    public static let minValidVoltage: Double = 20.0
    public static let maxValidVoltage: Double = 135.0

    private var lockedAutoNominalVoltage: Double?
    private var filteredPercent: Double?
    private var lastPlatform: BatteryVoltagePlatform?
    private var lastChemistry: BatteryChemistry?

    public init() {}

    public mutating func reset() {
        lockedAutoNominalVoltage = nil
        filteredPercent = nil
        lastPlatform = nil
        lastChemistry = nil
    }

    public mutating func estimate(
        voltage: Double,
        currentAmps: Double,
        platform: BatteryVoltagePlatform,
        chemistry: BatteryChemistry,
        capacityAh: Double,
        whPerKm: Double
    ) -> VoltageBatteryEstimate {
        guard voltage.isFinite,
              voltage > Self.minValidVoltage,
              voltage < Self.maxValidVoltage else {
            return VoltageBatteryEstimate(
                percent: 0,
                nominalVoltage: Double(platform == .auto ? 48 : platform.rawValue),
                compensatedVoltage: voltage.isFinite ? voltage : 0,
                estimatedRangeKm: 0,
                isAvailable: false
            )
        }

        if lastPlatform != platform || lastChemistry != chemistry {
            lockedAutoNominalVoltage = nil
            filteredPercent = nil
            lastPlatform = platform
            lastChemistry = chemistry
        }
        let prevLocked = lockedAutoNominalVoltage
        let nominal = resolveNominalVoltage(voltage: voltage, platform: platform)
        if platform == .auto, prevLocked != nil, prevLocked != nominal {
            filteredPercent = nil
        }
        let safeCurrent = currentAmps.isFinite ? currentAmps : 0

        let internalResistance: Double
        switch chemistry {
        case .ncm:
            internalResistance = nominal >= 84 ? 0.065 : (nominal >= 72 ? 0.055 : 0.045)
        case .lfp:
            internalResistance = nominal >= 84 ? 0.060 : (nominal >= 72 ? 0.050 : 0.040)
        case .leadAcid:
            internalResistance = nominal >= 84 ? 0.115 : (nominal >= 72 ? 0.100 : 0.085)
        }

        let sagCompensation = min(4.5, max(-1.5, safeCurrent * internalResistance))
        let restVoltage = voltage + sagCompensation

        let rawPercent = Self.lookupPercent(restVoltage: restVoltage, nominal: nominal, chemistry: chemistry)
        let smoothed: Double
        if let prev = filteredPercent {
            let alpha = abs(safeCurrent) > 5.0 ? 0.04 : 0.14
            smoothed = prev + (rawPercent - prev) * alpha
        } else {
            smoothed = rawPercent
        }
        filteredPercent = smoothed

        let totalWh = nominal * max(5.0, capacityAh.isFinite ? capacityAh : 30.0)
        let remainingWh = totalWh * (smoothed / 100.0)
        let rangeKm = remainingWh / max(8.0, whPerKm.isFinite ? whPerKm : 28.0)

        return VoltageBatteryEstimate(
            percent: smoothed,
            nominalVoltage: nominal,
            compensatedVoltage: restVoltage,
            estimatedRangeKm: max(0, rangeKm),
            isAvailable: true
        )
    }

    public mutating func resolveNominalVoltage(voltage: Double, platform: BatteryVoltagePlatform) -> Double {
        if platform != .auto {
            return Double(platform.rawValue)
        }
        if let locked = lockedAutoNominalVoltage {
            let upperUnlock: Double
            switch Int(locked) {
            case 48: upperUnlock = 57.5
            case 60: upperUnlock = 73.0
            case 72: upperUnlock = 85.5
            case 84: upperUnlock = 98.0
            default: upperUnlock = Self.maxValidVoltage
            }
            if voltage > (locked - 18.0) && voltage < upperUnlock {
                return locked
            }
        }
        let detected: Double
        if voltage >= 98.0 {
            detected = 96.0
        } else if voltage >= 85.5 {
            detected = 84.0
        } else if voltage >= 66.5 {
            detected = 72.0
        } else if voltage >= 55.5 {
            detected = 60.0
        } else {
            detected = 48.0
        }
        lockedAutoNominalVoltage = detected
        return detected
    }

    /// Piecewise-linear OCV lookup table mapping resting pack voltage (V) to SOC (%) across 48V–96V.
    public static func lookupPercent(
        restVoltage: Double,
        nominal: Double,
        chemistry: BatteryChemistry
    ) -> Double {
        let curve: [(v: Double, pct: Double)]
        switch (Int(nominal), chemistry) {
        // NCM (3.0V .. 4.2V/cell)
        case (48, .ncm):
            curve = [(39.0, 0), (42.9, 10), (45.2, 20), (46.8, 35), (48.1, 50), (49.7, 70), (51.5, 85), (53.2, 95), (54.4, 100)]
        case (60, .ncm):
            curve = [(51.0, 0), (55.0, 10), (58.0, 20), (60.5, 35), (62.5, 50), (64.8, 70), (67.2, 85), (69.5, 95), (71.0, 100)]
        case (72, .ncm):
            curve = [(60.0, 0), (66.0, 10), (69.5, 20), (72.0, 35), (74.0, 50), (76.8, 70), (79.5, 85), (82.0, 95), (83.6, 100)]
        case (84, .ncm):
            curve = [(70.0, 0), (77.0, 10), (81.1, 20), (84.0, 35), (86.3, 50), (89.6, 70), (92.7, 85), (95.7, 95), (97.5, 100)]
        case (96, .ncm):
            curve = [(80.0, 0), (88.0, 10), (92.7, 20), (96.0, 35), (98.7, 50), (102.4, 70), (106.0, 85), (109.3, 95), (111.5, 100)]

        // LFP (2.8V .. 3.55V/cell)
        case (48, .lfp):
            curve = [(44.8, 0), (48.8, 10), (51.0, 20), (51.8, 40), (52.4, 60), (53.1, 80), (54.0, 92), (55.5, 100)]
        case (60, .lfp):
            curve = [(56.0, 0), (61.0, 10), (63.8, 20), (64.8, 40), (65.6, 60), (66.4, 80), (67.5, 92), (69.5, 100)]
        case (72, .lfp):
            curve = [(67.2, 0), (73.2, 10), (76.5, 20), (77.8, 40), (78.8, 60), (79.8, 80), (81.2, 92), (83.5, 100)]
        case (84, .lfp):
            curve = [(78.4, 0), (85.4, 10), (89.2, 20), (90.7, 40), (91.9, 60), (93.1, 80), (94.7, 92), (97.4, 100)]
        case (96, .lfp):
            curve = [(89.6, 0), (97.6, 10), (102.0, 20), (103.6, 40), (105.0, 60), (106.4, 80), (108.2, 92), (111.0, 100)]

        // Lead-acid / Graphene (4/5/6/7/8 × 12V)
        case (48, .leadAcid):
            curve = [(42.5, 0), (45.6, 15), (47.2, 30), (48.4, 50), (49.6, 70), (50.8, 88), (52.0, 100)]
        case (60, .leadAcid):
            curve = [(53.0, 0), (57.0, 15), (59.0, 30), (60.5, 50), (62.0, 70), (63.5, 88), (65.0, 100)]
        case (72, .leadAcid):
            curve = [(63.5, 0), (68.4, 15), (70.8, 30), (72.6, 50), (74.4, 70), (76.2, 88), (78.0, 100)]
        case (84, .leadAcid):
            curve = [(74.2, 0), (79.8, 15), (82.6, 30), (84.7, 50), (86.8, 70), (88.9, 88), (91.0, 100)]
        default: // 96V LeadAcid
            curve = [(85.0, 0), (91.2, 15), (94.4, 30), (96.8, 50), (99.2, 70), (101.6, 88), (104.0, 100)]
        }

        guard let first = curve.first, let last = curve.last else { return 0 }
        if restVoltage <= first.v { return 0 }
        if restVoltage >= last.v { return 100 }
        for i in 0..<(curve.count - 1) {
            let a = curve[i]
            let b = curve[i + 1]
            if restVoltage >= a.v && restVoltage <= b.v {
                let ratio = (restVoltage - a.v) / max(0.001, b.v - a.v)
                return a.pct + (b.pct - a.pct) * ratio
            }
        }
        return 0
    }
}

/// Decoupled battery SOC + voltage + remaining-range output from `BatteryResolver`.
public struct BatteryResolution: Equatable, Sendable {
    public var percent: Double?
    public var voltageVolts: Double?
    public var nominalVoltage: Double?
    public var compensatedVoltage: Double?
    public var estimatedRangeKm: Double?
    public var batteryIsEstimated: Bool
    public var rangeMode: RangeCalculationMode

    public init(
        percent: Double? = nil,
        voltageVolts: Double? = nil,
        nominalVoltage: Double? = nil,
        compensatedVoltage: Double? = nil,
        estimatedRangeKm: Double? = nil,
        batteryIsEstimated: Bool = true,
        rangeMode: RangeCalculationMode = .dynamicMeasuredWhPerKm
    ) {
        self.percent = percent
        self.voltageVolts = voltageVolts
        self.nominalVoltage = nominalVoltage
        self.compensatedVoltage = compensatedVoltage
        self.estimatedRangeKm = estimatedRangeKm
        self.batteryIsEstimated = batteryIsEstimated
        self.rangeMode = rangeMode
    }
}

/// Resolves battery `%`, `V`, `batteryIsEstimated`, and remaining range across all 3 `RangeCalculationMode`s.
public struct BatteryResolver: Sendable {
    private var estimator = VoltageBatteryEstimator()

    public init() {}

    public mutating func reset() {
        estimator.reset()
    }

    public mutating func resolve(
        arbitratedPercent: Double?,
        arbitratedVoltage: Double?,
        currentAmps: Double?,
        arbitratedRangeKm: Double?,
        packSpec: BatteryPackSpec,
        fieldAuthority: FieldAuthorityPolicy,
        rangePolicy: RangePolicy,
        effectiveWhPerKm: Double
    ) -> BatteryResolution {
        let validVoltage: Double? = arbitratedVoltage.flatMap {
            ($0.isFinite && $0 > 0.1) ? $0 : nil
        }

        let voltageEstimate: VoltageBatteryEstimate? = validVoltage.flatMap { v in
            let est = estimator.estimate(
                voltage: v,
                currentAmps: currentAmps ?? 0,
                platform: packSpec.platform,
                chemistry: packSpec.chemistry,
                capacityAh: packSpec.capacityAh,
                whPerKm: effectiveWhPerKm
            )
            return est.isAvailable ? est : nil
        }

        let nominalVoltage: Double? = {
            if packSpec.platform != .auto {
                return Double(packSpec.platform.rawValue)
            }
            if let est = voltageEstimate {
                return est.nominalVoltage
            }
            return nil
        }()

        let validArbitratedPercent: Double? = arbitratedPercent.flatMap { pct in
            guard pct.isFinite else { return nil }
            return max(0.0, min(100.0, pct))
        }

        let resolvedPercent: Double?
        let isEstimated: Bool
        switch packSpec.batteryPercentSourcePreference {
        case .voltageEstimatedOnly:
            resolvedPercent = voltageEstimate?.percent
            isEstimated = true
        case .automatic, .preferVehicleOrBMS:
            if let pct = validArbitratedPercent {
                resolvedPercent = pct
                isEstimated = false
            } else if fieldAuthority.allowVoltageEstimatedSOCFallback, let est = voltageEstimate {
                resolvedPercent = est.percent
                isEstimated = true
            } else {
                resolvedPercent = nil
                isEstimated = true
            }
        }

        let calcNominal = nominalVoltage ?? 48.0
        let totalWh = calcNominal * max(5.0, packSpec.capacityAh)
        let remainingWh: Double? = resolvedPercent.map { totalWh * ($0 / 100.0) }
        let safeEffectiveWhPerKm = max(8.0, effectiveWhPerKm.isFinite ? effectiveWhPerKm : packSpec.baseWhPerKm)
        let safeFixedWhPerKm = max(8.0, packSpec.baseWhPerKm.isFinite ? packSpec.baseWhPerKm : 28.0)

        let validReportedRange: Double? = arbitratedRangeKm.flatMap { r in
            (r.isFinite && r > 0 && r < 500.0) ? r : nil
        }

        let resolvedRange: Double?
        switch rangePolicy.mode {
        case .dynamicMeasuredWhPerKm:
            resolvedRange = remainingWh.map { max(0.0, $0 / safeEffectiveWhPerKm) }
        case .fixedWhPerKm:
            resolvedRange = remainingWh.map { max(0.0, $0 / safeFixedWhPerKm) }
        case .vehicleReported:
            if let reported = validReportedRange {
                resolvedRange = reported
            } else if rangePolicy.fallbackToCalculatedWhenVehicleUnavailable {
                resolvedRange = remainingWh.map { max(0.0, $0 / safeEffectiveWhPerKm) }
            } else {
                resolvedRange = nil
            }
        }

        return BatteryResolution(
            percent: resolvedPercent,
            voltageVolts: validVoltage,
            nominalVoltage: nominalVoltage,
            compensatedVoltage: voltageEstimate?.compensatedVoltage,
            estimatedRangeKm: resolvedRange,
            batteryIsEstimated: isEstimated,
            rangeMode: rangePolicy.mode
        )
    }
}
