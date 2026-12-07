import Foundation
import XCTest
import ERideDomain
import ERideCore
import E2ETestSupport

final class AreaA6AutoRideBoundaryTests: XCTestCase {

    // MARK: - E2E_T2_A6_01 (F22)

    func test_E2E_T2_A6_01_AutoRideStandbyBLEIneligibleZeroTrigger() {
        var controller = AutoRideSessionController()
        let bmsOrigin = TelemetryOrigin(domain: .batteryBMS, pluginID: "battery.bms", displayLabel: "BMS")
        let unknownOrigin = TelemetryOrigin(domain: .unknown, pluginID: "unknown.plugin", displayLabel: "Unknown")
        let ctrlOrigin = TelemetryOrigin(domain: .controller, pluginID: "controller.lingbo", displayLabel: "Lingbo")
        let headOrigin = TelemetryOrigin(domain: .vehicleHead, pluginID: "vehicle.ninebot", displayLabel: "Ninebot")

        var policy = AutoRidePolicy(
            enabled: true,
            allowDisplayLinkPowerEvidence: false,
            allowMotionDerivedPowerEvidence: false
        )

        // 1. Standby BMS .ineligible and .unknown with state == .on NEVER trigger armed
        let actions1 = controller.evaluate(AutoRideSessionController.Input(
            nowUptime: 10.0,
            policy: policy,
            hasEligibleHardwarePowerSource: true,
            powerEvidences: [
                PowerEvidence(origin: bmsOrigin, state: .on, tier: .ineligible, observedUptime: 10.0, reason: "Standby BMS"),
                PowerEvidence(origin: unknownOrigin, state: .on, tier: .unknown, observedUptime: 10.0, reason: "Unknown"),
                PowerEvidence(origin: ctrlOrigin, state: .on, tier: .motionDerived, observedUptime: 10.0, reason: "Disabled by policy"),
                PowerEvidence(origin: headOrigin, state: .on, tier: .displayLink, observedUptime: 10.0, reason: "Disabled by policy")
            ],
            currentSpeedKmh: 20.0,
            currentPowerWatts: 500.0
        ))
        XCTAssertEqual(controller.phase, .idle)
        XCTAssertTrue(actions1.isEmpty)
        XCTAssertFalse(controller.shouldAllowGPSFallbackAndTrip(
            autoRideEnabled: true,
            hasEligibleHardwarePowerSource: true,
            demoModeEnabled: false,
            isCalibrating: false
        ))

        // 2. Ignition off explicitly blocks even if motionDerived & displayLink are enabled
        policy.allowMotionDerivedPowerEvidence = true
        policy.allowDisplayLinkPowerEvidence = true
        let actions2 = controller.evaluate(AutoRideSessionController.Input(
            nowUptime: 12.0,
            policy: policy,
            hasEligibleHardwarePowerSource: true,
            powerEvidences: [
                PowerEvidence(origin: headOrigin, state: .off, tier: .ignitionSwitched, observedUptime: 12.0, reason: "Key OFF"),
                PowerEvidence(origin: ctrlOrigin, state: .on, tier: .motionDerived, observedUptime: 12.0, reason: "Walked bike")
            ],
            dashboardConnected: true
        ))
        XCTAssertEqual(controller.phase, .idle)
        XCTAssertTrue(actions2.isEmpty)
    }

    // MARK: - E2E_T2_A6_02 (F22, F23)

    func test_E2E_T2_A6_02_AutoRideArmedWashBikeSilentDiscardZeroNotifications() {
        var controller = AutoRideSessionController()
        let recorder = TripRecorder()
        let headOrigin = TelemetryOrigin(domain: .vehicleHead, pluginID: "vehicle.ninebot", displayLabel: "Ninebot")
        let profile = VehicleProfile.template(name: "Wash Bike", vehiclePluginID: "vehicle.ninebot")
        let policy = AutoRidePolicy(
            enabled: true,
            promotionMinSpeedKmh: 5.0,
            promotionSpeedDurationSec: 2.0,
            promotionMinDistanceMeters: 30.0,
            promotionMinPowerWatts: 80.0,
            promotionPowerDurationSec: 2.0
        )

        // 1. Power on -> .armed + begin pre-buffer
        let armActions = controller.evaluate(AutoRideSessionController.Input(
            nowUptime: 100.0,
            policy: policy,
            hasEligibleHardwarePowerSource: true,
            powerEvidences: [
                PowerEvidence(origin: headOrigin, state: .on, tier: .ignitionSwitched, observedUptime: 100.0, reason: "Power ON")
            ],
            archiveNotificationEnabled: true
        ))
        XCTAssertEqual(controller.phase, .armed)
        XCTAssertTrue(armActions.contains(.ensureRideKeepAlive))
        XCTAssertTrue(armActions.contains(.beginArmedPreBuffer))
        recorder.beginArmedPreBuffer(profile: profile)

        // 2. Stationary bike wash for 15s (tiny wheel nudge < 5 km/h, < 80W, < 30m)
        for step in 1...15 {
            let t = 100.0 + Double(step)
            let snap = UnifiedRideSnapshot(
                timestamp: Date(timeIntervalSince1970: 1_760_000_000 + Double(step)),
                uptime: t,
                speedKmh: 0.4,
                powerWatts: 12.0,
                batteryPercent: 88.0,
                batteryVoltageVolts: 54.0
            )
            let metrics = recorder.recordStep(
                snapshot: snap,
                profile: profile,
                phase: controller.phase,
                allowTripIntegration: true,
                allowGPSRecording: true,
                nowUptime: t
            )
            let holdActions = controller.evaluate(AutoRideSessionController.Input(
                nowUptime: t,
                policy: policy,
                hasEligibleHardwarePowerSource: true,
                powerEvidences: [
                    PowerEvidence(origin: headOrigin, state: .on, tier: .ignitionSwitched, observedUptime: t, reason: "Power ON")
                ],
                currentSpeedKmh: 0.4,
                currentPowerWatts: 12.0,
                armedDistanceMeters: recorder.armedDistanceMeters,
                tripDistanceKm: metrics.tripDistanceKm,
                tripActiveSeconds: metrics.tripDurationSec,
                archiveNotificationEnabled: true
            ))
            XCTAssertEqual(controller.phase, .armed)
            XCTAssertFalse(holdActions.contains(.commitArmedPreBufferToRide))
        }
        XCTAssertGreaterThan(recorder.armedSampleCount, 0)

        // 3. Power off while still .armed -> silent discard, zero archive, zero notifications
        let offActions = controller.evaluate(AutoRideSessionController.Input(
            nowUptime: 116.0,
            policy: policy,
            hasEligibleHardwarePowerSource: true,
            powerEvidences: [
                PowerEvidence(origin: headOrigin, state: .off, tier: .ignitionSwitched, observedUptime: 116.0, reason: "Power OFF")
            ],
            armedDistanceMeters: recorder.armedDistanceMeters,
            archiveNotificationEnabled: true
        ))
        XCTAssertEqual(controller.phase, .idle)
        XCTAssertTrue(offActions.contains(.discardArmedPreBufferSilently))
        XCTAssertTrue(offActions.contains(.stopDisplayProjection))
        XCTAssertTrue(offActions.contains(.releaseRideKeepAlive))
        XCTAssertFalse(offActions.contains(where: {
            if case .archiveTrip = $0 { return true }
            return false
        }))
        XCTAssertEqual(controller.archiveGateEvaluationsCount, 0)

        recorder.discardArmedPreBuffer()
        XCTAssertEqual(recorder.armedSampleCount, 0)
        XCTAssertFalse(recorder.hasActiveTripData)
    }

    // MARK: - E2E_T2_A6_03 (F20, F22)

    func test_E2E_T2_A6_03_AutoRideMotionVetoAnd3SecondPowerOffDebounce() {
        var controller = AutoRideSessionController()
        let headOrigin = TelemetryOrigin(domain: .vehicleHead, pluginID: "vehicle.ninebot", displayLabel: "Ninebot")
        let policy = AutoRidePolicy(
            enabled: true,
            gracePeriodSeconds: 30,
            promotionMinDistanceMeters: 20.0,
            motionVetoSpeedKmh: 3.0,
            motionVetoPowerWatts: 60.0,
            powerOffDebounceSeconds: 3.0
        )

        // Idle -> Armed -> Riding
        _ = controller.evaluate(AutoRideSessionController.Input(
            nowUptime: 10.0,
            policy: policy,
            powerEvidences: [PowerEvidence(origin: headOrigin, state: .on, tier: .ignitionSwitched, observedUptime: 10.0, reason: "ON")]
        ))
        let promoteActions = controller.evaluate(AutoRideSessionController.Input(
            nowUptime: 11.0,
            policy: policy,
            powerEvidences: [PowerEvidence(origin: headOrigin, state: .on, tier: .ignitionSwitched, observedUptime: 11.0, reason: "ON")],
            currentSpeedKmh: 22.0,
            currentPowerWatts: 600.0,
            armedDistanceMeters: 25.0
        ))
        XCTAssertEqual(controller.phase, .riding)
        XCTAssertTrue(promoteActions.contains(.commitArmedPreBufferToRide))

        // 1. Speed motion veto: ignition drops to .off while coasting at 14 km/h for 10s -> stays .riding
        for step in 0...10 {
            let t = 20.0 + Double(step)
            _ = controller.evaluate(AutoRideSessionController.Input(
                nowUptime: t,
                policy: policy,
                powerEvidences: [PowerEvidence(origin: headOrigin, state: .off, tier: .ignitionSwitched, observedUptime: t, reason: "Glitch OFF")],
                currentSpeedKmh: 14.0,
                currentPowerWatts: 0.0,
                tripDistanceKm: 0.5,
                tripActiveSeconds: 45.0
            ))
            XCTAssertEqual(controller.phase, .riding)
        }

        // 2. Power motion veto: speed=0 but power=-90W (regen) >= 60W -> stays .riding
        _ = controller.evaluate(AutoRideSessionController.Input(
            nowUptime: 35.0,
            policy: policy,
            powerEvidences: [PowerEvidence(origin: headOrigin, state: .off, tier: .ignitionSwitched, observedUptime: 35.0, reason: "OFF")],
            currentSpeedKmh: 0.0,
            currentPowerWatts: -90.0,
            tripDistanceKm: 0.5,
            tripActiveSeconds: 45.0
        ))
        XCTAssertEqual(controller.phase, .riding)

        // 3. 3-second debounce once speed < 3 km/h and |power| < 60W
        _ = controller.evaluate(AutoRideSessionController.Input(
            nowUptime: 50.0,
            policy: policy,
            powerEvidences: [PowerEvidence(origin: headOrigin, state: .off, tier: .ignitionSwitched, observedUptime: 50.0, reason: "OFF")],
            currentSpeedKmh: 0.0,
            currentPowerWatts: 0.0,
            tripDistanceKm: 0.5,
            tripActiveSeconds: 45.0
        ))
        XCTAssertEqual(controller.phase, .riding)

        // At 52.9s (2.9s < 3.0s) STILL .riding
        _ = controller.evaluate(AutoRideSessionController.Input(
            nowUptime: 52.9,
            policy: policy,
            powerEvidences: [PowerEvidence(origin: headOrigin, state: .off, tier: .ignitionSwitched, observedUptime: 52.9, reason: "OFF")],
            currentSpeedKmh: 0.0,
            currentPowerWatts: 0.0,
            tripDistanceKm: 0.5,
            tripActiveSeconds: 45.0
        ))
        XCTAssertEqual(controller.phase, .riding)

        // At 53.0s (3.0s >= 3.0s) transitions to .powerOffGrace
        _ = controller.evaluate(AutoRideSessionController.Input(
            nowUptime: 53.0,
            policy: policy,
            powerEvidences: [PowerEvidence(origin: headOrigin, state: .off, tier: .ignitionSwitched, observedUptime: 53.0, reason: "OFF")],
            currentSpeedKmh: 0.0,
            currentPowerWatts: 0.0,
            tripDistanceKm: 0.5,
            tripActiveSeconds: 45.0
        ))
        XCTAssertEqual(controller.phase, .powerOffGrace(remainingSec: 30))
    }

    // MARK: - E2E_T2_A6_04 (F22, F23)

    func test_E2E_T2_A6_04_AutoRideGraceFreezesGPSAndDiscardsShortFragment() {
        var controller = AutoRideSessionController(stepArchiveGateSeparately: true)
        let recorder = TripRecorder()
        let headOrigin = TelemetryOrigin(domain: .vehicleHead, pluginID: "vehicle.ninebot", displayLabel: "Ninebot")
        let profile = VehicleProfile.template(name: "Grace Freeze", vehiclePluginID: "vehicle.ninebot")
        let policy = AutoRidePolicy(
            enabled: true,
            gracePeriodSeconds: 10, // clamped minimum
            promotionMinDistanceMeters: 5.0,
            powerOffDebounceSeconds: 3.0,
            archiveMinDistanceKm: 0.15,
            archiveMinActiveSeconds: 30.0
        )

        // Enter .armed -> .riding with short fragment (< 0.15km and < 30s)
        _ = controller.evaluate(AutoRideSessionController.Input(
            nowUptime: 10.0,
            policy: policy,
            powerEvidences: [PowerEvidence(origin: headOrigin, state: .on, tier: .ignitionSwitched, observedUptime: 10.0, reason: "ON")]
        ))
        recorder.beginArmedPreBuffer(profile: profile)
        _ = controller.evaluate(AutoRideSessionController.Input(
            nowUptime: 12.0,
            policy: policy,
            powerEvidences: [PowerEvidence(origin: headOrigin, state: .on, tier: .ignitionSwitched, observedUptime: 12.0, reason: "ON")],
            currentSpeedKmh: 10.0,
            armedDistanceMeters: 10.0
        ))
        XCTAssertEqual(controller.phase, .riding)
        recorder.commitArmedPreBuffer(profile: profile)

        let rideSnap = UnifiedRideSnapshot(
            timestamp: Date(timeIntervalSince1970: 1_760_000_015),
            uptime: 15.0,
            speedKmh: 12.0,
            powerWatts: 300.0,
            batteryPercent: 80.0,
            batteryVoltageVolts: 52.0,
            hasGPSFix: true,
            latitudeWGS84: 31.2300,
            longitudeWGS84: 121.4700
        )
        let preGraceMetrics = recorder.recordStep(
            snapshot: rideSnap,
            profile: profile,
            phase: controller.phase,
            allowTripIntegration: true,
            allowGPSRecording: true,
            nowUptime: 15.0
        )
        let distanceBeforeGrace = preGraceMetrics.tripDistanceKm
        let samplesBeforeGrace = recorder.currentSampleCount

        // Power off -> debounce -> enter .powerOffGrace
        _ = controller.evaluate(AutoRideSessionController.Input(
            nowUptime: 20.0,
            policy: policy,
            powerEvidences: [PowerEvidence(origin: headOrigin, state: .off, tier: .ignitionSwitched, observedUptime: 20.0, reason: "OFF")],
            tripDistanceKm: distanceBeforeGrace,
            tripActiveSeconds: 5.0
        ))
        _ = controller.evaluate(AutoRideSessionController.Input(
            nowUptime: 23.0,
            policy: policy,
            powerEvidences: [PowerEvidence(origin: headOrigin, state: .off, tier: .ignitionSwitched, observedUptime: 23.0, reason: "OFF")],
            tripDistanceKm: distanceBeforeGrace,
            tripActiveSeconds: 5.0
        ))
        XCTAssertEqual(controller.phase, .powerOffGrace(remainingSec: 10))

        // During powerOffGrace, GPS fallback & trip integration MUST immediately return false
        let allowGPS = controller.shouldAllowGPSFallbackAndTrip(
            autoRideEnabled: true,
            hasEligibleHardwarePowerSource: true,
            demoModeEnabled: false,
            isCalibrating: false
        )
        XCTAssertFalse(allowGPS)

        // Simulate user walking 500m away with phone GPS while in powerOffGrace -> recorder freezes trip & GPS
        let walkAwaySnap = UnifiedRideSnapshot(
            timestamp: Date(timeIntervalSince1970: 1_760_000_028),
            uptime: 28.0,
            speedKmh: 5.0,
            hasGPSFix: true,
            latitudeWGS84: 31.2350,
            longitudeWGS84: 121.4750
        )
        let frozenMetrics = recorder.recordStep(
            snapshot: walkAwaySnap,
            profile: profile,
            phase: controller.phase,
            allowTripIntegration: allowGPS,
            allowGPSRecording: allowGPS,
            nowUptime: 28.0
        )
        XCTAssertEqual(frozenMetrics.tripDistanceKm, distanceBeforeGrace, accuracy: 1e-6)
        XCTAssertEqual(recorder.currentSampleCount, samplesBeforeGrace)

        // Advance past 10s grace -> .archiveGate -> .idle with .discardPendingTripSilently (no .archiveTrip)
        let gateActions = controller.evaluate(AutoRideSessionController.Input(
            nowUptime: 33.1,
            policy: policy,
            powerEvidences: [PowerEvidence(origin: headOrigin, state: .off, tier: .ignitionSwitched, observedUptime: 33.1, reason: "OFF")],
            tripDistanceKm: frozenMetrics.tripDistanceKm,
            tripActiveSeconds: 5.0
        ))
        XCTAssertEqual(controller.phase, .archiveGate)
        XCTAssertTrue(gateActions.contains(.stopDisplayProjection))

        let resolveActions = controller.evaluate(AutoRideSessionController.Input(
            nowUptime: 33.2,
            policy: policy,
            powerEvidences: [PowerEvidence(origin: headOrigin, state: .off, tier: .ignitionSwitched, observedUptime: 33.2, reason: "OFF")],
            tripDistanceKm: frozenMetrics.tripDistanceKm,
            tripActiveSeconds: 5.0
        ))
        XCTAssertEqual(controller.phase, .idle)
        XCTAssertTrue(resolveActions.contains(.discardPendingTripSilently))
        XCTAssertTrue(resolveActions.contains(.releaseRideKeepAlive))
        XCTAssertFalse(resolveActions.contains(where: {
            if case .archiveTrip = $0 { return true }
            return false
        }))
    }

    // MARK: - E2E_T2_A6_05 (F22)

    func test_E2E_T2_A6_05_AutoRideNoHardwareProfileManualOverride() {
        var controller = AutoRideSessionController()
        let policy = AutoRidePolicy(enabled: true, allowDisplayLinkPowerEvidence: true, allowMotionDerivedPowerEvidence: true)
        let ctrlOrigin = TelemetryOrigin(domain: .controller, pluginID: "controller.lingbo", displayLabel: "Lingbo")

        // 1. Phone-only profile (hasEligibleHardwarePowerSource = false): never auto-arms even with motion/display signals
        let evalActions = controller.evaluate(AutoRideSessionController.Input(
            nowUptime: 10.0,
            policy: policy,
            hasEligibleHardwarePowerSource: false,
            powerEvidences: [
                PowerEvidence(origin: ctrlOrigin, state: .on, tier: .motionDerived, observedUptime: 10.0, reason: "Motion")
            ],
            currentSpeedKmh: 25.0,
            dashboardConnected: true
        ))
        XCTAssertEqual(controller.phase, .idle)
        XCTAssertTrue(evalActions.isEmpty)
        XCTAssertTrue(controller.shouldAllowGPSFallbackAndTrip(
            autoRideEnabled: true,
            hasEligibleHardwarePowerSource: false,
            demoModeEnabled: false,
            isCalibrating: false
        ))

        // 2. Explicit manual start works cleanly and stays riding across periodic evaluate() ticks
        let startActions = controller.triggerManualRideStart(nowUptime: 20.0)
        XCTAssertEqual(controller.phase, .riding)
        XCTAssertTrue(controller.manualRideActive)
        XCTAssertEqual(startActions, [.ensureRideKeepAlive])

        let tickActions = controller.evaluate(AutoRideSessionController.Input(
            nowUptime: 30.0,
            policy: policy,
            hasEligibleHardwarePowerSource: false,
            tripDistanceKm: 1.5,
            tripActiveSeconds: 180.0
        ))
        XCTAssertEqual(controller.phase, .riding)
        XCTAssertTrue(controller.manualRideActive)
        XCTAssertTrue(tickActions.isEmpty)

        // 3. Explicit manual stop archives when passing archive gate
        let stopActions = controller.triggerManualRideStop(
            distanceKm: 1.5,
            activeSeconds: 180.0,
            policy: policy,
            archiveNotificationEnabled: true
        )
        XCTAssertEqual(controller.phase, .idle)
        XCTAssertFalse(controller.manualRideActive)
        XCTAssertTrue(stopActions.contains(.archiveTrip(notifyUser: true)))
        XCTAssertTrue(stopActions.contains(.releaseRideKeepAlive))
    }

    // MARK: - E2E_T2_A6_06 (F21)

    func test_E2E_T2_A6_06_DisplayWakeCoordinatorCooldownAndStaleEpoch() {
        let coordinator = DisplayWakeCoordinator(
            bootAnimationDelaySeconds: 2.0,
            cooldownSeconds: 4.0,
            maxAttemptsPerCycle: 5
        )
        let capability = MockDisplayWakePlugin(isDisplayWakeEnabled: true, initialState: .standby, autoAckWake: false)

        // 1. Before any power session (or with non-finite uptime), autoRidePowerOn is blocked
        XCTAssertFalse(coordinator.requestWakeIfEligible(
            capability: capability,
            modeID: "standard",
            reason: .autoRidePowerOn,
            nowUptime: 5.0
        ))
        XCTAssertEqual(capability.wakeRequests.count, 0)

        // 2. Zero-uptime boundary beginPowerSession(at: 0.0) succeeds after 2.0s boot delay, and endPowerSession() clears it
        coordinator.beginPowerSession(at: 0.0)
        XCTAssertFalse(coordinator.requestWakeIfEligible(
            capability: capability,
            modeID: "standard",
            reason: .autoRidePowerOn,
            nowUptime: 1.9
        ))
        XCTAssertTrue(coordinator.requestWakeIfEligible(
            capability: capability,
            modeID: "standard",
            reason: .autoRidePowerOn,
            nowUptime: 2.0
        ))
        XCTAssertEqual(capability.wakeRequests.count, 1)
        coordinator.endPowerSession()
        XCTAssertFalse(coordinator.requestWakeIfEligible(
            capability: capability,
            modeID: "standard",
            reason: .autoRidePowerOn,
            nowUptime: 10.0
        ))

        // 3. New power session (uptime = 100.0): resets cycle attempts and enforces 2s boot animation delay
        coordinator.beginPowerSession(at: 100.0)
        let epoch1 = coordinator.sessionEpoch
        XCTAssertGreaterThan(epoch1, 0)
        XCTAssertEqual(coordinator.attemptsInCycle, 0)

        XCTAssertFalse(coordinator.requestWakeIfEligible(
            capability: capability,
            modeID: "standard",
            reason: .autoRidePowerOn,
            nowUptime: 101.9
        ))

        // At 102.0 (>= 2.0s delay): attempt 1 succeeds
        XCTAssertTrue(coordinator.requestWakeIfEligible(
            capability: capability,
            modeID: "standard",
            reason: .autoRidePowerOn,
            nowUptime: 102.0
        ))
        XCTAssertEqual(coordinator.attemptsInCycle, 1)

        // 4. Within 4.0s cooldown (t = 105.9): deduplicated / rejected
        XCTAssertFalse(coordinator.requestWakeIfEligible(
            capability: capability,
            modeID: "standard",
            reason: .autoRidePowerOn,
            nowUptime: 105.9
        ))
        XCTAssertEqual(coordinator.attemptsInCycle, 1)

        // Attempts 2..5 succeed at 4.0s intervals; 6th attempt is capped
        for (idx, t) in [106.0, 110.0, 114.0, 118.0].enumerated() {
            XCTAssertTrue(coordinator.requestWakeIfEligible(
                capability: capability,
                modeID: "standard",
                reason: .autoRidePowerOn,
                nowUptime: t
            ), "Expected attempt \(idx + 2) at \(t) to succeed")
        }
        XCTAssertEqual(coordinator.attemptsInCycle, 5)
        XCTAssertFalse(coordinator.requestWakeIfEligible(
            capability: capability,
            modeID: "standard",
            reason: .autoRidePowerOn,
            nowUptime: 122.0
        ))
        XCTAssertEqual(capability.wakeRequests.count, 6)

        // 5. Vehicle exit display advances sessionEpoch and suppresses automatic wakes for the rest of the cycle
        coordinator.noteVehicleExitedDisplay()
        XCTAssertGreaterThan(coordinator.sessionEpoch, epoch1)
        XCTAssertTrue(coordinator.isSuppressedForCycle)
        XCTAssertFalse(coordinator.requestWakeIfEligible(
            capability: capability,
            modeID: "standard",
            reason: .streamRecovery,
            nowUptime: 130.0
        ))

        // Manual user force wake clears suppression and bypasses cooldown
        XCTAssertTrue(coordinator.requestWakeIfEligible(
            capability: capability,
            modeID: "compat_nav",
            reason: .manualUser,
            nowUptime: 130.5,
            forceIfAuthenticated: true
        ))
        XCTAssertFalse(coordinator.isSuppressedForCycle)
        XCTAssertEqual(capability.wakeRequests.last?.modeID, "compat_nav")
        XCTAssertEqual(capability.wakeRequests.last?.forceIfAuthenticated, true)
    }
}
