import Foundation
import XCTest
@testable import ERideCore
import ERideDomain

final class BatteryEstimatorTests: XCTestCase {
    func testVoltageEstimatorAcross48VTo96VPlatformsChemistriesAndSag() {
        var est = VoltageBatteryEstimator()

        // 48V NCM full + sag compensation
        let full48 = est.estimate(voltage: 54.4, currentAmps: 0, platform: .auto, chemistry: .ncm, capacityAh: 30, whPerKm: 28)
        XCTAssertTrue(full48.isAvailable)
        XCTAssertEqual(full48.nominalVoltage, 48.0)
        XCTAssertGreaterThanOrEqual(full48.percent, 98.0)

        let underLoad48 = est.estimate(voltage: 52.6, currentAmps: 40.0, platform: .auto, chemistry: .ncm, capacityAh: 30, whPerKm: 28)
        XCTAssertGreaterThan(underLoad48.compensatedVoltage, 54.0)
        XCTAssertGreaterThan(underLoad48.percent, 95.0)

        // 60V LFP mid
        est.reset()
        let mid60LFP = est.estimate(voltage: 65.6, currentAmps: 0, platform: .v60, chemistry: .lfp, capacityAh: 35, whPerKm: 28)
        XCTAssertEqual(mid60LFP.nominalVoltage, 60.0)
        XCTAssertEqual(mid60LFP.percent, 60.0, accuracy: 2.0)

        // 72V NCM mid auto-detect
        est.reset()
        let mid72 = est.estimate(voltage: 74.0, currentAmps: 0, platform: .auto, chemistry: .ncm, capacityAh: 40, whPerKm: 32)
        XCTAssertEqual(mid72.nominalVoltage, 72.0)
        XCTAssertEqual(mid72.percent, 50.0, accuracy: 3.0)

        // 84V NCM & LeadAcid
        est.reset()
        let high84 = est.estimate(voltage: 92.7, currentAmps: 0, platform: .auto, chemistry: .ncm, capacityAh: 45, whPerKm: 35)
        XCTAssertEqual(high84.nominalVoltage, 84.0)
        XCTAssertEqual(high84.percent, 85.0, accuracy: 2.0)

        est.reset()
        let lead84 = est.estimate(voltage: 84.7, currentAmps: 0, platform: .v84, chemistry: .leadAcid, capacityAh: 32, whPerKm: 30)
        XCTAssertEqual(lead84.percent, 50.0, accuracy: 2.0)

        // 96V NCM & LFP (verifies raised < 135V guard)
        est.reset()
        let full96NCM = est.estimate(voltage: 111.5, currentAmps: 0, platform: .auto, chemistry: .ncm, capacityAh: 50, whPerKm: 40)
        XCTAssertTrue(full96NCM.isAvailable)
        XCTAssertEqual(full96NCM.nominalVoltage, 96.0)
        XCTAssertEqual(full96NCM.percent, 100.0, accuracy: 0.5)

        est.reset()
        let mid96LFP = est.estimate(voltage: 105.0, currentAmps: 0, platform: .v96, chemistry: .lfp, capacityAh: 50, whPerKm: 40)
        XCTAssertTrue(mid96LFP.isAvailable)
        XCTAssertEqual(mid96LFP.percent, 60.0, accuracy: 2.0)

        // Out-of-bounds guard (>= 135V)
        let invalidHigh = est.estimate(voltage: 140.0, currentAmps: 0, platform: .auto, chemistry: .ncm, capacityAh: 50, whPerKm: 40)
        XCTAssertFalse(invalidHigh.isAvailable)
    }

    func testBatteryPercentSourcePreferencesAndAllThreeRangeModes() {
        var resolver = BatteryResolver()
        let policy = FieldAuthorityPolicy()

        // 1. .automatic prefers BMS/vehicleHead when available (batteryIsEstimated == false)
        var pack = BatteryPackSpec(
            platform: .v48,
            chemistry: .ncm,
            capacityAh: 30.0,
            baseWhPerKm: 28.0,
            batteryPercentSourcePreference: .automatic
        )
        let autoReal = resolver.resolve(
            arbitratedPercent: 80.0,
            arbitratedVoltage: 50.0,
            currentAmps: 10.0,
            arbitratedRangeKm: 18.0,
            packSpec: pack,
            fieldAuthority: policy,
            rangePolicy: RangePolicy(mode: .dynamicMeasuredWhPerKm),
            effectiveWhPerKm: 40.0
        )
        XCTAssertEqual(autoReal.percent ?? -1, 80.0, accuracy: 0.01)
        XCTAssertFalse(autoReal.batteryIsEstimated)
        // 48 * 30 * 0.8 / 40 = 28.8 km
        XCTAssertEqual(autoReal.estimatedRangeKm ?? -1, 28.8, accuracy: 0.05)

        // 2. .fixedWhPerKm: 48 * 30 * 0.8 / 28 = 41.14 km
        let fixedRange = resolver.resolve(
            arbitratedPercent: 80.0,
            arbitratedVoltage: 50.0,
            currentAmps: 10.0,
            arbitratedRangeKm: 18.0,
            packSpec: pack,
            fieldAuthority: policy,
            rangePolicy: RangePolicy(mode: .fixedWhPerKm),
            effectiveWhPerKm: 40.0
        )
        XCTAssertEqual(fixedRange.estimatedRangeKm ?? -1, (48.0 * 30.0 * 0.8) / 28.0, accuracy: 0.05)

        // 3. .vehicleReported with fallback when nil
        let vehRange = resolver.resolve(
            arbitratedPercent: 80.0,
            arbitratedVoltage: 50.0,
            currentAmps: 10.0,
            arbitratedRangeKm: 18.0,
            packSpec: pack,
            fieldAuthority: policy,
            rangePolicy: RangePolicy(mode: .vehicleReported, fallbackToCalculatedWhenVehicleUnavailable: true),
            effectiveWhPerKm: 40.0
        )
        XCTAssertEqual(vehRange.estimatedRangeKm ?? -1, 18.0, accuracy: 0.01)

        let vehFallback = resolver.resolve(
            arbitratedPercent: 80.0,
            arbitratedVoltage: 50.0,
            currentAmps: 10.0,
            arbitratedRangeKm: nil,
            packSpec: pack,
            fieldAuthority: policy,
            rangePolicy: RangePolicy(mode: .vehicleReported, fallbackToCalculatedWhenVehicleUnavailable: true),
            effectiveWhPerKm: 40.0
        )
        XCTAssertEqual(vehFallback.estimatedRangeKm ?? -1, 28.8, accuracy: 0.05)

        // 4. .automatic falls back to voltage when vehicleHead % is nil
        resolver.reset()
        let autoEst = resolver.resolve(
            arbitratedPercent: nil,
            arbitratedVoltage: 54.4,
            currentAmps: 0.0,
            arbitratedRangeKm: nil,
            packSpec: pack,
            fieldAuthority: policy,
            rangePolicy: RangePolicy(mode: .fixedWhPerKm),
            effectiveWhPerKm: 28.0
        )
        XCTAssertTrue(autoEst.batteryIsEstimated)
        XCTAssertGreaterThanOrEqual(autoEst.percent ?? 0, 98.0)

        // 5. .voltageEstimatedOnly forces voltage estimation even when vehicleHead reports %
        resolver.reset()
        pack.batteryPercentSourcePreference = .voltageEstimatedOnly
        let forcedEst = resolver.resolve(
            arbitratedPercent: 25.0,
            arbitratedVoltage: 54.4,
            currentAmps: 0.0,
            arbitratedRangeKm: nil,
            packSpec: pack,
            fieldAuthority: policy,
            rangePolicy: RangePolicy(mode: .fixedWhPerKm),
            effectiveWhPerKm: 28.0
        )
        XCTAssertTrue(forcedEst.batteryIsEstimated)
        XCTAssertGreaterThanOrEqual(forcedEst.percent ?? 0, 98.0)

        // 6. .preferVehicleOrBMS without fallback returns nil if % missing
        pack.batteryPercentSourcePreference = .preferVehicleOrBMS
        let noFallbackPolicy = FieldAuthorityPolicy(allowVoltageEstimatedSOCFallback: false)
        let missing = resolver.resolve(
            arbitratedPercent: nil,
            arbitratedVoltage: 54.4,
            currentAmps: 0.0,
            arbitratedRangeKm: nil,
            packSpec: pack,
            fieldAuthority: noFallbackPolicy,
            rangePolicy: RangePolicy(mode: .fixedWhPerKm),
            effectiveWhPerKm: 28.0
        )
        XCTAssertNil(missing.percent)
        XCTAssertNil(missing.estimatedRangeKm)
    }

    func testAutoPlatformHotSwapUpwardAndTelemetryHubProfileSwitchReset() {
        // 1. Direct VoltageBatteryEstimator upward hot-swap (60V -> 72V) + EMA reset + downward sag protection
        var est = VoltageBatteryEstimator()
        let r60 = est.estimate(
            voltage: 62.5,
            currentAmps: 0,
            platform: .auto,
            chemistry: .ncm,
            capacityAh: 30,
            whPerKm: 28
        )
        XCTAssertEqual(r60.nominalVoltage, 60.0)
        XCTAssertEqual(r60.percent, 50.0, accuracy: 2.0)

        let r72 = est.estimate(
            voltage: 74.0,
            currentAmps: 0,
            platform: .auto,
            chemistry: .ncm,
            capacityAh: 30,
            whPerKm: 28
        )
        XCTAssertEqual(r72.nominalVoltage, 72.0)
        XCTAssertEqual(r72.percent, 50.0, accuracy: 3.0)

        // Downward sag under heavy load must stay locked on 72V
        let sag72 = est.estimate(
            voltage: 61.0,
            currentAmps: 0,
            platform: .auto,
            chemistry: .ncm,
            capacityAh: 30,
            whPerKm: 28
        )
        XCTAssertEqual(sag72.nominalVoltage, 72.0)

        // 2. TelemetryHub resets batteryResolver on source/profile switch (72V -> 60V downward hot-swap)
        let hub = TelemetryHub()
        let ctrl72 = TelemetryOrigin(domain: .controller, pluginID: "ctrl.72", displayLabel: "Ctrl72")
        let ctrl60 = TelemetryOrigin(domain: .controller, pluginID: "ctrl.60", displayLabel: "Ctrl60")
        var profile = VehicleProfile.template(name: "多平台测试")
        profile.batteryPack.platform = .auto
        profile.batteryPack.chemistry = .ncm
        profile.batteryPack.batteryPercentSourcePreference = .voltageEstimatedOnly

        hub.publish(TelemetryObservation(origin: ctrl72, observedUptime: 10.0, busVoltageVolts: 74.0))
        let res1 = hub.produceSnapshot(profile: profile, nowUptime: 10.5)
        XCTAssertEqual(res1.snapshot.batteryNominalVoltage, 72.0)

        hub.removeObservations(domain: .controller, pluginID: "ctrl.72")
        hub.publish(TelemetryObservation(origin: ctrl60, observedUptime: 11.0, busVoltageVolts: 62.5))
        let res2 = hub.produceSnapshot(profile: profile, nowUptime: 11.5)
        XCTAssertEqual(res2.snapshot.batteryNominalVoltage, 60.0)
        XCTAssertEqual(res2.snapshot.batteryPercent ?? -1, 50.0, accuracy: 3.0)
    }
}
