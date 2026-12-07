import Foundation
import XCTest
import ERideDomain
import ERideCore
import E2ETestSupport

final class AreaA5TelemetryBatteryTests: XCTestCase {

    // MARK: - E2E_T1_A5_01 (F18)

    func test_E2E_T1_A5_01_FieldArbiterMixedVehicleHeadAndController() {
        let profile = VehicleProfile.template(
            name: "Mixed Head + Ctrl",
            vehiclePluginID: "vehicle.ninebot",
            displayPluginID: "display.ninebot",
            controllerPluginID: "controller.lingbo",
            fieldAuthority: FieldAuthorityPolicy(
                speedPriority: [.controller, .vehicleHead, .phoneSensor],
                powerPriority: [.controller, .vehicleHead],
                batteryPercentPriority: [.vehicleHead, .batteryBMS],
                batteryVoltagePriority: [.controller, .batteryBMS, .vehicleHead],
                rangePriority: [.vehicleHead, .controller],
                tempPriority: [.controller, .vehicleHead],
                tirePressurePriority: [.vehicleHead],
                allowVoltageEstimatedSOCFallback: true
            )
        )

        let headOrigin = TelemetryOrigin(domain: .vehicleHead, pluginID: "vehicle.ninebot", displayLabel: "原厂车机")
        let ctrlOrigin = TelemetryOrigin(domain: .controller, pluginID: "controller.lingbo", displayLabel: "FOC控制器")
        let phoneOrigin = TelemetryOrigin(domain: .phoneSensor, pluginID: "phone.gps", displayLabel: "手机GPS")

        let headObs = TelemetryObservation(
            origin: headOrigin,
            observedUptime: 100.0,
            powerWatts: 580.0,
            batteryPercent: 86.0,
            batteryVoltageVolts: 54.2,
            estimatedRangeKm: 44.0,
            tirePressure: TirePressureReading(frontPressureBar: 2.4, frontTemperatureC: 27, rearPressureBar: 2.6, rearTemperatureC: 29),
            vehicleMainPowerOn: true,
            vehicleStatusRaw: 0x0001,
            referenceSpeedKmh: 31.0,
            powerEvidence: PowerEvidence(origin: headOrigin, state: .on, tier: .ignitionSwitched, observedUptime: 100.0, reason: "unlocked")
        )
        let ctrlObs = TelemetryObservation(
            origin: ctrlOrigin,
            observedUptime: 100.2,
            speedKmh: 33.8,
            motorRPM: 540,
            busVoltageVolts: 54.9,
            lineCurrentAmps: 12.5,
            phaseCurrentAmps: 28.0,
            powerWatts: 686.25,
            controllerTempC: 39.0,
            motorTempC: 45.0,
            controllerFaultFlags: 0,
            controllerGear: 3,
            frameRateHz: 20.0,
            batteryVoltageVolts: 54.9,
            powerEvidence: PowerEvidence(origin: ctrlOrigin, state: .on, tier: .ignitionSwitched, observedUptime: 100.2, reason: "foc_active")
        )
        let phoneObs = TelemetryObservation(
            origin: phoneOrigin,
            observedUptime: 100.3,
            speedKmh: 33.0,
            altitudeMeters: 18.0,
            headingDegrees: 90.0,
            gpsAccuracyMeters: 5.0,
            hasGPSFix: true,
            latitudeWGS84: 31.23,
            longitudeWGS84: 121.47
        )

        let result = FieldArbiter.arbitrate(
            profile: profile,
            observations: [headObs, ctrlObs, phoneObs],
            allowGPSFallback: true,
            nowUptime: 100.5
        )

        // Speed & power & voltage come from controller; % & TPMS & range come from vehicleHead
        XCTAssertEqual(result.speedKmh ?? 0, 33.8, accuracy: 0.001)
        XCTAssertEqual(result.powerWatts ?? 0, 686.25, accuracy: 0.001)
        XCTAssertEqual(result.batteryVoltageVolts ?? 0, 54.9, accuracy: 0.001)
        XCTAssertEqual(result.batteryPercent ?? 0, 86.0, accuracy: 0.001)
        XCTAssertEqual(result.estimatedRangeKm ?? 0, 44.0, accuracy: 0.001)
        XCTAssertEqual(result.tirePressure?.frontPressureBar ?? 0, 2.4, accuracy: 0.001)

        XCTAssertEqual(result.ownership[.speed], ctrlOrigin)
        XCTAssertEqual(result.ownership[.power], ctrlOrigin)
        XCTAssertEqual(result.ownership[.batteryVoltage], ctrlOrigin)
        XCTAssertEqual(result.ownership[.batteryPercent], headOrigin)
        XCTAssertEqual(result.ownership[.tirePressure], headOrigin)
        XCTAssertEqual(result.ownership[.range], headOrigin)
        XCTAssertEqual(result.ownership[.controllerTemp], ctrlOrigin)
        XCTAssertEqual(result.ownership[.motorTemp], ctrlOrigin)

        XCTAssertTrue(result.vehicleHeadConnected)
        XCTAssertTrue(result.controllerConnected)
        XCTAssertTrue(result.hasGPSFix)
    }

    // MARK: - E2E_T1_A5_02 (F18)

    func test_E2E_T1_A5_02_BuildWaterfallLivePreviewConsistency() {
        let profile = VehicleProfile.template(
            name: "Waterfall Check",
            vehiclePluginID: "vehicle.ninebot",
            controllerPluginID: "controller.lingbo",
            batteryPluginID: "battery.bms",
            fieldAuthority: FieldAuthorityPolicy(
                speedPriority: [.controller, .vehicleHead, .phoneSensor],
                powerPriority: [.controller, .vehicleHead],
                batteryPercentPriority: [.batteryBMS, .vehicleHead],
                batteryVoltagePriority: [.controller, .batteryBMS, .vehicleHead],
                rangePriority: [.vehicleHead, .controller],
                tempPriority: [.controller, .batteryBMS],
                tirePressurePriority: [.vehicleHead]
            )
        )

        let hub = TelemetryHub()
        let headOrigin = TelemetryOrigin(domain: .vehicleHead, pluginID: "vehicle.ninebot", displayLabel: "车机")
        let ctrlOrigin = TelemetryOrigin(domain: .controller, pluginID: "controller.lingbo", displayLabel: "控制器")

        hub.publish(TelemetryObservation(
            origin: headOrigin,
            observedUptime: 200.0,
            batteryPercent: 80.0,
            estimatedRangeKm: 42.0,
            tirePressure: TirePressureReading(frontPressureBar: 2.3, frontTemperatureC: 25, rearPressureBar: 2.5, rearTemperatureC: 27),
            referenceSpeedKmh: 28.0
        ))
        hub.publish(TelemetryObservation(
            origin: ctrlOrigin,
            observedUptime: 200.1,
            speedKmh: 30.5,
            busVoltageVolts: 64.0,
            powerWatts: 750.0,
            controllerTempC: 35.0,
            motorTempC: 42.0,
            batteryVoltageVolts: 64.0
        ))

        let waterfall = hub.buildWaterfall(profile: profile, nowUptime: 200.5)
        let produced = hub.produceSnapshot(profile: profile, nowUptime: 200.5)

        XCTAssertEqual(waterfall.rows.count, TelemetryField.allCases.count)
        for row in waterfall.rows {
            if row.field == .range {
                // Range uses dynamicMeasuredWhPerKm referencing battery% owner (vehicleHead)
                XCTAssertEqual(row.activeDomain, .vehicleHead)
                XCTAssertTrue(row.isLive)
                continue
            }
            let snapshotOwner = produced.ownership[row.field]
            if let snapshotOwner {
                XCTAssertEqual(row.activeDomain, snapshotOwner.domain, "Domain mismatch on field \(row.field)")
                XCTAssertEqual(row.activePluginID, snapshotOwner.pluginID, "PluginID mismatch on field \(row.field)")
                XCTAssertTrue(row.isLive, "Expected live row on field \(row.field)")
            } else {
                XCTAssertFalse(row.isLive, "Expected standby row on field \(row.field)")
                XCTAssertNil(row.activePluginID)
            }
        }

        // Verify fallback chain starts with highest priority domain
        let speedRow = waterfall.rows.first(where: { $0.field == .speed })
        XCTAssertEqual(speedRow?.activeDomain, .controller)
        XCTAssertGreaterThanOrEqual(speedRow?.fallbackChain.count ?? 0, 2)
    }

    // MARK: - E2E_T1_A5_03 (F19)

    func test_E2E_T1_A5_03_BatteryResolverDecoupledAndVoltageEstimator() {
        var estimator = VoltageBatteryEstimator()
        // 72V NCM pack (~20S): resting 78.0V should resolve nominal 72V and estimate >50% SOC
        let highEstimate = estimator.estimate(
            voltage: 78.0,
            currentAmps: 0.0,
            platform: .auto,
            chemistry: .ncm,
            capacityAh: 40.0,
            whPerKm: 30.0
        )
        XCTAssertTrue(highEstimate.isAvailable)
        XCTAssertEqual(highEstimate.nominalVoltage, 72.0, accuracy: 0.01)
        XCTAssertGreaterThan(highEstimate.percent, 55.0)
        XCTAssertLessThanOrEqual(highEstimate.percent, 100.0)
        XCTAssertGreaterThan(highEstimate.estimatedRangeKm, 30.0)

        // Under 30A discharge load, compensated voltage > raw terminal voltage (internal resistance sag compensation)
        let sagEstimate = estimator.estimate(
            voltage: 72.0,
            currentAmps: 30.0,
            platform: .v72,
            chemistry: .ncm,
            capacityAh: 40.0,
            whPerKm: 30.0
        )
        XCTAssertGreaterThan(sagEstimate.compensatedVoltage, 72.0)

        // BatteryResolver: decoupled vehicleHead % (82%) + controller voltage (74.5V) -> keeps vehicle %, calculates dynamic Wh/km range
        var resolver = BatteryResolver()
        let pack = BatteryPackSpec(
            platform: .v72,
            chemistry: .ncm,
            capacityAh: 40.0,
            baseWhPerKm: 28.0,
            batteryPercentSourcePreference: .preferVehicleOrBMS
        )
        let authority = FieldAuthorityPolicy(allowVoltageEstimatedSOCFallback: true)
        let rangePolicy = RangePolicy(mode: .dynamicMeasuredWhPerKm, fallbackToCalculatedWhenVehicleUnavailable: true)

        let decoupled = resolver.resolve(
            arbitratedPercent: 82.0,
            arbitratedVoltage: 74.5,
            currentAmps: 10.0,
            arbitratedRangeKm: 40.0,
            packSpec: pack,
            fieldAuthority: authority,
            rangePolicy: rangePolicy,
            effectiveWhPerKm: 28.0
        )
        XCTAssertEqual(decoupled.percent ?? 0, 82.0, accuracy: 0.01)
        XCTAssertEqual(decoupled.voltageVolts ?? 0, 74.5, accuracy: 0.01)
        XCTAssertFalse(decoupled.batteryIsEstimated)
        XCTAssertEqual(decoupled.rangeMode, .dynamicMeasuredWhPerKm)
        XCTAssertNotNil(decoupled.estimatedRangeKm)

        // Fallback to voltage-estimated SOC when arbitratedPercent is nil
        let estimatedFallback = resolver.resolve(
            arbitratedPercent: nil,
            arbitratedVoltage: 76.0,
            currentAmps: 0.0,
            arbitratedRangeKm: nil,
            packSpec: pack,
            fieldAuthority: authority,
            rangePolicy: rangePolicy,
            effectiveWhPerKm: 28.0
        )
        XCTAssertTrue(estimatedFallback.batteryIsEstimated)
        XCTAssertNotNil(estimatedFallback.percent)
        XCTAssertNotNil(estimatedFallback.estimatedRangeKm)
    }

    // MARK: - E2E_T1_A5_04 (F24)

    func test_E2E_T1_A5_04_GenericCalibratorsGPSAnd100m() throws {
        // 1. 100m roll-out CircumferenceCalibrator
        let circCal = CircumferenceCalibrator()
        circCal.startRecording()
        XCTAssertTrue(circCal.isRecording)
        // 600 RPM == 10 rev/sec; over 10 seconds -> 100 revolutions -> for 100m distance -> 1.00 m/rev
        for t in 0...10 {
            circCal.recordControllerSample(rpm: 600, uptime: 100.0 + Double(t))
        }
        let rollResult = try XCTUnwrap(circCal.stopRecording(knownDistanceMeters: 100.0))
        XCTAssertEqual(rollResult.totalRevolutions, 100.0, accuracy: 0.5)
        XCTAssertEqual(rollResult.computedCircumferenceMeters, 1.0, accuracy: 0.02)

        // 2. GPSSpeedCalibrator with steady controller RPM & matching GPS samples
        let gpsCal = GPSSpeedCalibrator()
        let baseCircumference = 0.85
        let trueCircumference = 0.935 // 10% larger actual tire circumference
        let rpm = 500
        let trueSpeedKmh = (Double(rpm) * trueCircumference * 60.0) / 1000.0

        gpsCal.startRecording(nowUptime: 1000.0)
        var lat = 31.2300
        for step in 0..<10 {
            let t = 1000.0 + Double(step) * 0.6
            gpsCal.recordControllerSample(
                rpm: rpm,
                speedKmh: (Double(rpm) * baseCircumference * 60.0) / 1000.0,
                uptime: t
            )
            // Advance coordinate slightly northward proportional to speed
            lat += (trueSpeedKmh / 3.6 * 0.6) / 111_000.0
            gpsCal.recordGPSSample(
                speedKmh: trueSpeedKmh,
                speedAccuracyMs: 0.3,
                horizontalAccuracyM: 4.0,
                hasValidFix: true,
                coordinate: NavigationGeoPoint(latitude: lat, longitude: 121.4700),
                uptime: t + 0.05,
                currentCircumferenceMeters: baseCircumference,
                nowUnix: 1_760_300_000 + Double(step) * 0.6
            )
        }

        XCTAssertGreaterThanOrEqual(gpsCal.steadySampleCount, 5)
        let gpsResult = try XCTUnwrap(gpsCal.stopAndAnalyze(currentCircumferenceMeters: baseCircumference))
        XCTAssertEqual(gpsResult.recommendedCircumferenceM, trueCircumference, accuracy: 0.03)
        XCTAssertFalse(gpsCal.exportSamplesCSV().isEmpty)
    }

    // MARK: - E2E_T1_A5_05 (F25)

    func test_E2E_T1_A5_05_PowerFXAndDemoSimulatorColdStart() {
        let simulator = DemoRideSimulator(startUptime: 50.0)
        // Cold start: profile == nil must still produce valid finite non-empty telemetry
        let snap1 = simulator.nextSnapshot(
            nowUptime: 52.5,
            profile: nil,
            dashboardConnected: false,
            dashboardStatusText: "演示中"
        )
        let snap2 = simulator.nextSnapshot(
            nowUptime: 56.0,
            profile: nil,
            dashboardConnected: true,
            dashboardStatusText: "演示中"
        )

        XCTAssertNotNil(snap1.speedKmh)
        XCTAssertNotNil(snap1.powerWatts)
        XCTAssertNotNil(snap1.batteryPercent)
        XCTAssertNotNil(snap1.batteryVoltageVolts)
        XCTAssertEqual(snap1.primaryOrigin?.domain, .simulator)
        XCTAssertGreaterThanOrEqual(snap2.tripDistanceKm, snap1.tripDistanceKm)
        XCTAssertGreaterThan(snap2.tripDurationSec, snap1.tripDurationSec)

        // PowerFXState steps smoothly & classifies sport/redline/regen levels
        var fx = PowerFXState()
        fx.step(snapshot: snap1, maxSpeedScale: 80, maxPowerWatts: 3000, nowUptime: 52.5)
        XCTAssertTrue(fx.displayedSpeed.isFinite)
        XCTAssertEqual(PowerFXState.classifyPowerLevel(powerW: 0, hasPowerData: true, powerFraction: 0, speedKmh: 0), .idle)
        XCTAssertEqual(PowerFXState.classifyPowerLevel(powerW: -300, hasPowerData: true, powerFraction: 0, speedKmh: 20), .regen)
        XCTAssertEqual(PowerFXState.classifyPowerLevel(powerW: 2500, hasPowerData: true, powerFraction: 0.85, speedKmh: 50), .max)
        let ramp = PowerFXState.powerRampRGBA(fraction: 0.9)
        XCTAssertTrue(ramp.r > 0.5 && ramp.g >= 0 && ramp.b >= 0)
    }
}
