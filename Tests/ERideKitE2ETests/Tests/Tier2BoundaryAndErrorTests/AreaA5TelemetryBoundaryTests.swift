import Foundation
import XCTest
import ERideDomain
import ERideCore
import E2ETestSupport

final class AreaA5TelemetryBoundaryTests: XCTestCase {

    // MARK: - E2E_T2_A5_01 (F18)

    func test_E2E_T2_A5_01_FieldArbiterStaleObservationFallsBackAndTriggersYield() {
        let hub = TelemetryHub()
        let router = CapabilityRouter()
        let mockPlugin = MockDisplayWakePlugin()
        router.register(plugins: [mockPlugin])

        let ctrlOrigin = TelemetryOrigin(domain: .controller, pluginID: "controller.lingbo", displayLabel: "Lingbo")
        let headOrigin = TelemetryOrigin(domain: .vehicleHead, pluginID: "vehicle.ninebot", displayLabel: "Ninebot")
        let phoneOrigin = TelemetryOrigin(domain: .phoneSensor, pluginID: "core.gps", displayLabel: "Phone GPS")

        var profile = VehicleProfile.template(
            name: "Mixed Ride",
            vehiclePluginID: "vehicle.ninebot",
            controllerPluginID: "controller.lingbo"
        )
        profile.fieldAuthority.speedPriority = [.controller, .vehicleHead, .phoneSensor]
        profile.fieldAuthority.powerPriority = [.controller, .vehicleHead, .phoneSensor]

        // All 3 sources publish at t = 100.0
        hub.publish(TelemetryObservation(
            origin: ctrlOrigin,
            observedUptime: 100.0,
            speedKmh: 38.0,
            busVoltageVolts: 72.5,
            powerWatts: 1200.0
        ))
        hub.publish(TelemetryObservation(
            origin: headOrigin,
            observedUptime: 100.0,
            speedKmh: 36.5,
            powerWatts: 1150.0,
            batteryPercent: 80.0
        ))
        hub.publish(TelemetryObservation(
            origin: phoneOrigin,
            observedUptime: 100.0,
            speedKmh: 37.2,
            hasGPSFix: true,
            latitudeWGS84: 31.23,
            longitudeWGS84: 121.47
        ))

        // At t = 102.4 (age = 2.4 <= 2.5s controller maxAge): controller owns speed & power
        let freshRes = hub.produceSnapshot(profile: profile, capabilityRouter: router, nowUptime: 102.4)
        XCTAssertEqual(freshRes.ownership[.speed], ctrlOrigin)
        XCTAssertEqual(freshRes.ownership[.power], ctrlOrigin)
        XCTAssertEqual(freshRes.snapshot.speedKmh ?? -1, 38.0, accuracy: 0.01)

        // At t = 102.6 (age = 2.6 > 2.5s controller maxAge, <= 12.0s head maxAge): controller is stale -> falls back to vehicleHead & triggers yield
        let staleCtrlRes = hub.produceSnapshot(profile: profile, capabilityRouter: router, nowUptime: 102.6)
        XCTAssertEqual(staleCtrlRes.ownership[.speed], headOrigin)
        XCTAssertEqual(staleCtrlRes.ownership[.power], headOrigin)
        XCTAssertEqual(staleCtrlRes.snapshot.speedKmh ?? -1, 36.5, accuracy: 0.01)
        XCTAssertEqual(staleCtrlRes.snapshot.powerWatts ?? -1, 1150.0, accuracy: 0.01)
        XCTAssertFalse(staleCtrlRes.snapshot.controllerConnected)
        XCTAssertTrue(staleCtrlRes.snapshot.vehicleHeadConnected)

        let waterfall = hub.buildWaterfall(profile: profile, nowUptime: 102.6)
        XCTAssertEqual(waterfall.rows.first(where: { $0.field == .speed })?.activeDomain, .vehicleHead)
        XCTAssertEqual(waterfall.rows.first(where: { $0.field == .power })?.activeDomain, .vehicleHead)

        // Verify yield notification history reflects takeover then fallback
        XCTAssertEqual(mockPlugin.yieldedOwnershipHistory.count, 2)
        XCTAssertEqual(mockPlugin.yieldedOwnershipHistory[0][.speed]?.domain, .controller)
        XCTAssertEqual(mockPlugin.yieldedOwnershipHistory[1][.speed]?.domain, .vehicleHead)

        // At t = 113.0 (age > 12.0s for vehicleHead too): all vehicle sources stale -> standby
        let allStale = hub.produceSnapshot(profile: profile, capabilityRouter: router, nowUptime: 113.0)
        XCTAssertNil(allStale.ownership[.speed])
        XCTAssertNil(allStale.ownership[.power])
        XCTAssertNil(allStale.snapshot.speedKmh)
    }

    // MARK: - E2E_T2_A5_02 (F18)

    func test_E2E_T2_A5_02_FieldArbiterSentinelNilDemotesToNextSource() {
        let ctrlOrigin = TelemetryOrigin(domain: .controller, pluginID: "controller.lingbo", displayLabel: "Lingbo")
        let headOrigin = TelemetryOrigin(domain: .vehicleHead, pluginID: "vehicle.ninebot", displayLabel: "Ninebot")
        let phoneOrigin = TelemetryOrigin(domain: .phoneSensor, pluginID: "core.gps", displayLabel: "Phone GPS")

        var profile = VehicleProfile.template(
            name: "Sentinel Demotion",
            vehiclePluginID: "vehicle.ninebot",
            controllerPluginID: "controller.lingbo"
        )
        profile.fieldAuthority.speedPriority = [.controller, .vehicleHead, .phoneSensor]
        profile.fieldAuthority.powerPriority = [.controller, .vehicleHead]
        profile.fieldAuthority.rangePriority = [.vehicleHead, .batteryBMS]

        // Controller emits non-finite / nil sentinel values while vehicleHead / phoneSensor have valid values
        let obs: [TelemetryObservation] = [
            TelemetryObservation(
                origin: ctrlOrigin,
                observedUptime: 50.0,
                speedKmh: .nan,
                busVoltageVolts: nil,
                powerWatts: .infinity,
                controllerTempC: .nan,
                motorTempC: nil
            ),
            TelemetryObservation(
                origin: headOrigin,
                observedUptime: 50.0,
                speedKmh: nil,
                powerWatts: 540.0,
                batteryPercent: 77.0,
                batteryVoltageVolts: 52.4,
                estimatedRangeKm: 0.0 // <= 0 sentinel must be rejected
            ),
            TelemetryObservation(
                origin: phoneOrigin,
                observedUptime: 50.0,
                speedKmh: 27.5,
                hasGPSFix: true,
                latitudeWGS84: 31.23,
                longitudeWGS84: 121.47
            )
        ]

        let arb = FieldArbiter.arbitrate(profile: profile, observations: obs, allowGPSFallback: true, nowUptime: 50.5)
        // Speed demotes controller(.nan) -> vehicleHead(nil) -> phoneSensor(27.5)
        XCTAssertEqual(arb.ownership[.speed], phoneOrigin)
        XCTAssertEqual(arb.speedKmh ?? -1, 27.5, accuracy: 0.01)
        // Power demotes controller(.infinity) -> vehicleHead(540.0)
        XCTAssertEqual(arb.ownership[.power], headOrigin)
        XCTAssertEqual(arb.powerWatts ?? -1, 540.0, accuracy: 0.01)
        // Range 0.0 sentinel is rejected
        XCTAssertNil(arb.ownership[.range])
        XCTAssertNil(arb.estimatedRangeKm)

        // When allowGPSFallback == false, phoneSensor is excluded and speed becomes nil
        let noGpsArb = FieldArbiter.arbitrate(profile: profile, observations: obs, allowGPSFallback: false, nowUptime: 50.5)
        XCTAssertNil(noGpsArb.ownership[.speed])
        XCTAssertNil(noGpsArb.speedKmh)
    }

    // MARK: - E2E_T2_A5_03 (F19)

    func test_E2E_T2_A5_03_VoltageEstimatorOutOfRange20VAnd120VBounds() {
        var estimator = VoltageBatteryEstimator()

        // Below minValidVoltage (20.0V) and at/above maxValidVoltage (135.0V) or non-finite -> isAvailable == false
        for invalidV in [-10.0, 0.0, 19.99, 20.0, 135.0, 150.0, Double.nan, Double.infinity, -Double.infinity] {
            let est = estimator.estimate(
                voltage: invalidV,
                currentAmps: 10.0,
                platform: .v72,
                chemistry: .ncm,
                capacityAh: 40.0,
                whPerKm: 28.0
            )
            XCTAssertFalse(est.isAvailable, "Expected \(invalidV)V to be unavailable")
            XCTAssertEqual(est.percent, 0)
            XCTAssertEqual(est.estimatedRangeKm, 0)
        }

        // Just inside minValidVoltage (20.01V) is accepted and clamps SOC to 0%
        let lowValid = estimator.estimate(
            voltage: 20.01,
            currentAmps: 0.0,
            platform: .v48,
            chemistry: .ncm,
            capacityAh: 30.0,
            whPerKm: 28.0
        )
        XCTAssertTrue(lowValid.isAvailable)
        XCTAssertEqual(lowValid.percent, 0.0, accuracy: 0.001)

        // 120.0V and 134.99V (just below 135.0V maxValidVoltage) are accepted on 96V platform and clamp SOC to 100%
        var highEstimator = VoltageBatteryEstimator()
        let v120 = highEstimator.estimate(
            voltage: 120.0,
            currentAmps: 0.0,
            platform: .v96,
            chemistry: .ncm,
            capacityAh: 40.0,
            whPerKm: 28.0
        )
        XCTAssertTrue(v120.isAvailable)
        XCTAssertEqual(v120.percent, 100.0, accuracy: 0.001)

        let v134 = highEstimator.estimate(
            voltage: 134.99,
            currentAmps: 0.0,
            platform: .v96,
            chemistry: .ncm,
            capacityAh: 40.0,
            whPerKm: 28.0
        )
        XCTAssertTrue(v134.isAvailable)
        XCTAssertEqual(v134.percent, 100.0, accuracy: 0.001)

        // BatteryResolver preserves nil SOC/range when voltage is out-of-bounds and no arbitrated % exists
        var resolver = BatteryResolver()
        let outOfRangeRes = resolver.resolve(
            arbitratedPercent: nil,
            arbitratedVoltage: 15.0,
            currentAmps: 5.0,
            arbitratedRangeKm: nil,
            packSpec: BatteryPackSpec(platform: .auto, chemistry: .ncm, capacityAh: 30.0, baseWhPerKm: 28.0),
            fieldAuthority: FieldAuthorityPolicy(allowVoltageEstimatedSOCFallback: true),
            rangePolicy: RangePolicy(mode: .dynamicMeasuredWhPerKm),
            effectiveWhPerKm: 28.0
        )
        XCTAssertNil(outOfRangeRes.percent)
        XCTAssertNil(outOfRangeRes.estimatedRangeKm)
        XCTAssertNil(outOfRangeRes.nominalVoltage)
    }

    // MARK: - E2E_T2_A5_04 (F19)

    func test_E2E_T2_A5_04_VoltageEstimatorPlatformJumpReunlock() {
        var estimator = VoltageBatteryEstimator()

        // 1. Initial 52.0V locks auto platform to 48V
        let first = estimator.estimate(
            voltage: 52.0,
            currentAmps: 0.0,
            platform: .auto,
            chemistry: .ncm,
            capacityAh: 30.0,
            whPerKm: 28.0
        )
        XCTAssertEqual(first.nominalVoltage, 48.0)

        // 2. Voltage shift inside 48V asymmetric hysteresis band (30.0 < V < 57.5) stays locked at 48V even above 55.5V
        let withinUpperHysteresis = estimator.estimate(
            voltage: 56.0,
            currentAmps: 0.0,
            platform: .auto,
            chemistry: .ncm,
            capacityAh: 30.0,
            whPerKm: 28.0
        )
        XCTAssertEqual(withinUpperHysteresis.nominalVoltage, 48.0)

        let withinLowerHysteresis = estimator.estimate(
            voltage: 35.0,
            currentAmps: 0.0,
            platform: .auto,
            chemistry: .ncm,
            capacityAh: 30.0,
            whPerKm: 28.0
        )
        XCTAssertEqual(withinLowerHysteresis.nominalVoltage, 48.0)

        // 3. Platform jump >= 57.5V (62.0V) unlocks and re-locks to 60V
        let jumped60 = estimator.estimate(
            voltage: 62.0,
            currentAmps: 0.0,
            platform: .auto,
            chemistry: .ncm,
            capacityAh: 30.0,
            whPerKm: 28.0
        )
        XCTAssertEqual(jumped60.nominalVoltage, 60.0)

        // 4. Platform jump >= 73.0V (82.0V) unlocks and re-locks to 72V
        let jumped72 = estimator.estimate(
            voltage: 82.0,
            currentAmps: 0.0,
            platform: .auto,
            chemistry: .ncm,
            capacityAh: 30.0,
            whPerKm: 28.0
        )
        XCTAssertEqual(jumped72.nominalVoltage, 72.0)

        // 5. Jump >= 85.5V to 96V pack (105.0V) -> re-locks to 96V
        let jumped96 = estimator.estimate(
            voltage: 105.0,
            currentAmps: 0.0,
            platform: .auto,
            chemistry: .ncm,
            capacityAh: 30.0,
            whPerKm: 28.0
        )
        XCTAssertEqual(jumped96.nominalVoltage, 96.0)

        // 5. Explicit reset clears hysteresis lock
        estimator.reset()
        XCTAssertEqual(estimator.resolveNominalVoltage(voltage: 52.0, platform: .auto), 48.0)
    }

    // MARK: - E2E_T2_A5_05 (F24)

    func test_E2E_T2_A5_05_CalibratorRejectsNoisyOrLowSpeedSamples() {
        let gpsCal = GPSSpeedCalibrator()
        let currentC = 1.36
        gpsCal.startRecording(nowUptime: 10.0)

        // 1. Stale controller RPM (> 1.2s old)
        gpsCal.recordControllerSample(rpm: 500, speedKmh: 40.0, uptime: 10.0)
        gpsCal.recordGPSSample(speedKmh: 40.0, speedAccuracyMs: 0.5, horizontalAccuracyM: 5.0, hasValidFix: true, coordinate: nil, uptime: 12.0, currentCircumferenceMeters: currentC)
        XCTAssertEqual(gpsCal.steadySampleCount, 0)

        // 2. Poor horizontal accuracy (> 15.0m) and invalid fix
        gpsCal.recordControllerSample(rpm: 500, speedKmh: 40.0, uptime: 13.0)
        gpsCal.recordGPSSample(speedKmh: 40.0, speedAccuracyMs: 0.4, horizontalAccuracyM: 25.0, hasValidFix: true, coordinate: nil, uptime: 13.2, currentCircumferenceMeters: currentC)
        gpsCal.recordGPSSample(speedKmh: 40.0, speedAccuracyMs: 0.4, horizontalAccuracyM: 4.0, hasValidFix: false, coordinate: nil, uptime: 13.4, currentCircumferenceMeters: currentC)
        XCTAssertEqual(gpsCal.steadySampleCount, 0)

        // 3. High speed jitter (speedAccuracyMs > 1.8)
        gpsCal.recordControllerSample(rpm: 500, speedKmh: 40.0, uptime: 14.0)
        gpsCal.recordGPSSample(speedKmh: 40.0, speedAccuracyMs: 2.5, horizontalAccuracyM: 4.0, hasValidFix: true, coordinate: nil, uptime: 14.2, currentCircumferenceMeters: currentC)
        XCTAssertEqual(gpsCal.steadySampleCount, 0)

        // 4. Low speed (< 12 km/h) and low RPM (< 100 rpm)
        gpsCal.recordControllerSample(rpm: 500, speedKmh: 10.0, uptime: 15.0)
        gpsCal.recordGPSSample(speedKmh: 10.0, speedAccuracyMs: 0.3, horizontalAccuracyM: 4.0, hasValidFix: true, coordinate: nil, uptime: 15.2, currentCircumferenceMeters: currentC)
        gpsCal.recordControllerSample(rpm: 80, speedKmh: 15.0, uptime: 16.0)
        gpsCal.recordGPSSample(speedKmh: 15.0, speedAccuracyMs: 0.3, horizontalAccuracyM: 4.0, hasValidFix: true, coordinate: nil, uptime: 16.2, currentCircumferenceMeters: currentC)
        XCTAssertEqual(gpsCal.steadySampleCount, 0)

        // 5. High RPM spread (> 8.5% acceleration)
        gpsCal.recordControllerSample(rpm: 300, speedKmh: 24.0, uptime: 18.0)
        gpsCal.recordControllerSample(rpm: 500, speedKmh: 40.0, uptime: 18.5)
        gpsCal.recordGPSSample(speedKmh: 35.0, speedAccuracyMs: 0.3, horizontalAccuracyM: 4.0, hasValidFix: true, coordinate: nil, uptime: 18.6, currentCircumferenceMeters: currentC)
        XCTAssertEqual(gpsCal.steadySampleCount, 0)

        // 6. Out-of-bounds implied circumference (> 3.50m)
        gpsCal.recordControllerSample(rpm: 120, speedKmh: 35.0, uptime: 22.0)
        gpsCal.recordGPSSample(speedKmh: 35.0, speedAccuracyMs: 0.3, horizontalAccuracyM: 4.0, hasValidFix: true, coordinate: nil, uptime: 22.2, currentCircumferenceMeters: currentC)
        XCTAssertEqual(gpsCal.steadySampleCount, 0)

        // 7. Only 4 steady samples (< 5 minimum) -> stopAndAnalyze returns nil
        for i in 0..<4 {
            let t = 30.0 + Double(i) * 3.0
            gpsCal.recordControllerSample(rpm: 400, speedKmh: 32.0, uptime: t)
            gpsCal.recordControllerSample(rpm: 400, speedKmh: 32.0, uptime: t + 0.5)
            gpsCal.recordGPSSample(speedKmh: 32.64, speedAccuracyMs: 0.3, horizontalAccuracyM: 4.0, hasValidFix: true, coordinate: nil, uptime: t + 0.6, currentCircumferenceMeters: currentC)
        }
        XCTAssertEqual(gpsCal.steadySampleCount, 4)
        XCTAssertNil(gpsCal.stopAndAnalyze(currentCircumferenceMeters: currentC))

        // 8. 100m manual CircumferenceCalibrator boundary rejections
        let distCal = CircumferenceCalibrator()
        distCal.startRecording()
        distCal.recordControllerSample(rpm: 0, uptime: 1.0)
        XCTAssertNil(distCal.stopRecording(knownDistanceMeters: 100.0)) // < 2 samples & <= 0.5 rev

        distCal.startRecording()
        distCal.recordControllerSample(rpm: 300, uptime: 2.0)
        distCal.recordControllerSample(rpm: 300, uptime: 4.0) // 10 revolutions
        XCTAssertNil(distCal.stopRecording(knownDistanceMeters: 1.0)) // <= 1.0m rejected

        distCal.startRecording()
        distCal.recordControllerSample(rpm: 300, uptime: 2.0)
        distCal.recordControllerSample(rpm: 300, uptime: 4.0)
        let validDistResult = distCal.stopRecording(knownDistanceMeters: 100.0)
        XCTAssertNotNil(validDistResult)
    }

    // MARK: - E2E_T2_A5_06 (F25)

    func test_E2E_T2_A5_06_DemoSimulatorAndPowerFXBoundaryClamping() {
        // 1. DemoRideSimulator cold-start (profile == nil) & extreme parameters
        let sim = DemoRideSimulator(startUptime: 10.0)
        let coldSnap = sim.nextSnapshot(nowUptime: 10.5, profile: nil)
        XCTAssertTrue(coldSnap.isSimulated)
        XCTAssertNotNil(coldSnap.speedKmh)
        XCTAssertGreaterThan(coldSnap.busVoltageVolts ?? 0, 0)

        for dt in stride(from: 0.0, through: 27.0, by: 1.5) {
            let snap = sim.nextSnapshot(
                nowUptime: 10.5 + dt,
                circumferenceMeters: 0.01,   // clamped >= 0.20
                maxSpeedScale: 0,            // clamped >= 40
                maxPowerWatts: -500.0,       // clamped >= 500
                batteryPlatform: .auto,
                dashboardConnected: true,
                dashboardStatusText: "Demo",
                navSimpleMode: true,
                activeNavigation: nil
            )
            XCTAssertTrue((snap.speedKmh ?? -1).isFinite)
            XCTAssertGreaterThanOrEqual(snap.speedKmh ?? -1, 0)
            XCTAssertGreaterThanOrEqual(snap.circumferenceMeters, 0.20)
            XCTAssertTrue((snap.powerWatts ?? Double.nan).isFinite)
            XCTAssertTrue((snap.busVoltageVolts ?? Double.nan).isFinite)
        }

        // 2. PowerFXState resilience to non-finite inputs and zero scales
        var fx = PowerFXState()
        let toxicSnapshot = UnifiedRideSnapshot(
            speedKmh: .nan,
            powerWatts: .infinity,
            leanAngleDeg: .nan,
            longitudinalG: -.infinity
        )
        fx.step(snapshot: toxicSnapshot, maxSpeedScale: 0, maxPowerWatts: 0, nowUptime: .nan)
        XCTAssertTrue(fx.displayedSpeed.isFinite)
        XCTAssertTrue(fx.displayedPowerW.isFinite)
        XCTAssertTrue(fx.displayedG.isFinite)
        XCTAssertTrue(fx.displayedLeanDeg.isFinite)
        XCTAssertGreaterThanOrEqual(fx.powerFraction, 0)
        XCTAssertLessThanOrEqual(fx.powerFraction, 1)
        XCTAssertGreaterThanOrEqual(fx.regenFraction, 0)
        XCTAssertLessThanOrEqual(fx.regenFraction, 1)
        XCTAssertGreaterThanOrEqual(fx.peakHoldFraction, 0)
        XCTAssertLessThanOrEqual(fx.peakHoldFraction, 1)
        XCTAssertGreaterThanOrEqual(fx.redlineGlow, 0)
        XCTAssertLessThanOrEqual(fx.redlineGlow, 1)

        // Power ramp RGBA clamps NaN, negative, and > 1.0
        for f in [-5.0, 0.0, 0.5, 1.0, 5.0, .nan] {
            let c = PowerFXState.powerRampRGBA(fraction: f)
            XCTAssertTrue((0.0...1.0).contains(c.r))
            XCTAssertTrue((0.0...1.0).contains(c.g))
            XCTAssertTrue((0.0...1.0).contains(c.b))
        }

        // Negative power -> .regen classification
        XCTAssertEqual(
            PowerFXState.classifyPowerLevel(powerW: -250, hasPowerData: true, powerFraction: 0, speedKmh: 20),
            .regen
        )

        fx.reset()
        XCTAssertEqual(fx.displayedSpeed, 0)
        XCTAssertEqual(fx.animTime, 0)
        XCTAssertEqual(fx.powerLevel, .idle)
    }
}
