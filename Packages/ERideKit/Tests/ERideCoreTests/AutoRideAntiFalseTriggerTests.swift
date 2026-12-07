import Foundation
import XCTest
@testable import ERideCore
import ERideDomain

final class AutoRideAntiFalseTriggerTests: XCTestCase {
    private let ctrlOrigin = TelemetryOrigin(domain: .controller, pluginID: "ctrl.a", displayLabel: "控制器")
    private let vehOrigin = TelemetryOrigin(domain: .vehicleHead, pluginID: "veh.a", displayLabel: "车机")
    private let bmsOrigin = TelemetryOrigin(domain: .batteryBMS, pluginID: "bms.a", displayLabel: "BMS")
    private let displayOrigin = TelemetryOrigin(domain: .unknown, pluginID: "disp.a", displayLabel: "投屏")

    func testWalkingPastStandbyOrIneligibleSourcesNeverTriggersAndFreezesGPS() {
        var ctrl = AutoRideSessionController()
        let recorder = TripRecorder()

        // 1. Ineligible BMS + standby vehicleHead (.off) + phone walking GPS
        let evidences = [
            PowerEvidence(origin: bmsOrigin, state: .on, tier: .ineligible, observedUptime: 10, reason: "bms"),
            PowerEvidence(origin: vehOrigin, state: .off, tier: .ignitionSwitched, observedUptime: 10, reason: "locked")
        ]
        let actions = ctrl.evaluate(AutoRideSessionController.Input(
            nowUptime: 10,
            hasEligibleHardwarePowerSource: true,
            powerEvidences: evidences,
            currentSpeedKmh: 5.5
        ))
        XCTAssertTrue(actions.isEmpty)
        XCTAssertEqual(ctrl.phase, .idle)
        XCTAssertFalse(ctrl.shouldAllowGPSFallbackAndTrip(
            autoRideEnabled: true,
            hasEligibleHardwarePowerSource: true,
            demoModeEnabled: false,
            isCalibrating: false
        ))

        let snap = UnifiedRideSnapshot(uptime: 10, speedKmh: 5.5, hasGPSFix: true)
        _ = recorder.recordStep(
            snapshot: snap,
            profile: nil,
            phase: ctrl.phase,
            allowTripIntegration: false,
            allowGPSRecording: false,
            nowUptime: 10
        )
        XCTAssertFalse(recorder.hasActiveTripData)
    }

    func testArmedIsolationSilentDiscardBeforePromotion() {
        var ctrl = AutoRideSessionController()
        let recorder = TripRecorder()
        let profile = VehicleProfile.template(name: "防误触测试车")

        // Ignition ON -> enters .armed (NOT .riding), starts pre-buffer
        let evOn = [PowerEvidence(origin: ctrlOrigin, state: .on, tier: .ignitionSwitched, observedUptime: 100)]
        let onActions = ctrl.evaluate(AutoRideSessionController.Input(
            nowUptime: 100,
            powerEvidences: evOn,
            currentSpeedKmh: 0
        ))
        XCTAssertEqual(ctrl.phase, .armed)
        XCTAssertTrue(onActions.contains(.ensureRideKeepAlive))
        XCTAssertTrue(onActions.contains(.beginArmedPreBuffer))
        recorder.beginArmedPreBuffer(profile: profile)

        // Wipe bike / slight roll (2 km/h for 3s) inside armed pre-buffer
        for t in 101...103 {
            let snap = UnifiedRideSnapshot(
                uptime: Double(t),
                ownership: FieldOwnershipMap(owners: [.speed: ctrlOrigin, .power: ctrlOrigin]),
                speedKmh: 2.0,
                powerWatts: 40.0
            )
            _ = recorder.recordStep(
                snapshot: snap,
                profile: profile,
                phase: ctrl.phase,
                allowTripIntegration: true,
                allowGPSRecording: true,
                nowUptime: Double(t)
            )
            _ = ctrl.evaluate(AutoRideSessionController.Input(
                nowUptime: Double(t),
                powerEvidences: evOn,
                currentSpeedKmh: 2.0,
                currentPowerWatts: 40.0,
                armedDistanceMeters: recorder.armedDistanceMeters
            ))
            XCTAssertEqual(ctrl.phase, .armed)
        }
        XCTAssertGreaterThan(recorder.armedSampleCount, 0)
        XCTAssertFalse(recorder.hasActiveTripData)

        // Power OFF before promotion -> returns to .idle with silent discard & 0 notifications
        let evOff = [PowerEvidence(origin: ctrlOrigin, state: .off, tier: .ignitionSwitched, observedUptime: 104)]
        let offActions = ctrl.evaluate(AutoRideSessionController.Input(
            nowUptime: 104,
            powerEvidences: evOff
        ))
        XCTAssertEqual(ctrl.phase, .idle)
        XCTAssertTrue(offActions.contains(.discardArmedPreBufferSilently))
        XCTAssertTrue(offActions.contains(.releaseRideKeepAlive))
        XCTAssertFalse(offActions.contains(.archiveTrip(notifyUser: true)))
        XCTAssertFalse(offActions.contains(.archiveTrip(notifyUser: false)))

        recorder.discardArmedPreBuffer()
        XCTAssertEqual(recorder.armedSampleCount, 0)
        XCTAssertFalse(recorder.hasActiveTripData)
    }

    func testArmedPromotionGatesAndPreBufferStitching() {
        let profile = VehicleProfile.template(name: "起步晋升测试")

        // Gate 1: speed >= 5 km/h sustained >= 5s stitches pre-buffer into TripRecorder
        var ctrl1 = AutoRideSessionController()
        let recorder = TripRecorder()
        let evOn = [PowerEvidence(origin: ctrlOrigin, state: .on, tier: .ignitionSwitched, observedUptime: 10)]

        _ = ctrl1.evaluate(AutoRideSessionController.Input(nowUptime: 10, powerEvidences: evOn))
        recorder.beginArmedPreBuffer(profile: profile)

        var promoted = false
        for sec in 11...17 {
            let snap = UnifiedRideSnapshot(
                uptime: Double(sec),
                ownership: FieldOwnershipMap(owners: [.speed: ctrlOrigin, .power: ctrlOrigin]),
                speedKmh: 8.0,
                powerWatts: 120.0
            )
            _ = recorder.recordStep(
                snapshot: snap,
                profile: profile,
                phase: ctrl1.phase,
                allowTripIntegration: true,
                allowGPSRecording: true,
                nowUptime: Double(sec)
            )
            let actions = ctrl1.evaluate(AutoRideSessionController.Input(
                nowUptime: Double(sec),
                powerEvidences: evOn,
                currentSpeedKmh: 8.0,
                currentPowerWatts: 120.0,
                armedDistanceMeters: recorder.armedDistanceMeters
            ))
            if actions.contains(.commitArmedPreBufferToRide) {
                promoted = true
                recorder.commitArmedPreBuffer(profile: profile)
                break
            }
        }
        XCTAssertTrue(promoted)
        XCTAssertEqual(ctrl1.phase, .riding)
        XCTAssertTrue(recorder.hasActiveTripData)
        XCTAssertGreaterThan(recorder.currentTripDistanceKm, 0.005)

        // Gate 2: armedDistanceMeters >= 50m promotes immediately
        var ctrl2 = AutoRideSessionController()
        _ = ctrl2.evaluate(AutoRideSessionController.Input(nowUptime: 10, powerEvidences: evOn))
        let distPromote = ctrl2.evaluate(AutoRideSessionController.Input(
            nowUptime: 11,
            powerEvidences: evOn,
            currentSpeedKmh: 3.0,
            armedDistanceMeters: 52.0
        ))
        XCTAssertEqual(ctrl2.phase, .riding)
        XCTAssertTrue(distPromote.contains(.commitArmedPreBufferToRide))

        // Gate 3: power >= 150W sustained >= 3s promotes
        var ctrl3 = AutoRideSessionController()
        _ = ctrl3.evaluate(AutoRideSessionController.Input(nowUptime: 10, powerEvidences: evOn))
        _ = ctrl3.evaluate(AutoRideSessionController.Input(nowUptime: 11, powerEvidences: evOn, currentPowerWatts: 200.0))
        XCTAssertEqual(ctrl3.phase, .armed)
        let pwrPromote = ctrl3.evaluate(AutoRideSessionController.Input(nowUptime: 14.1, powerEvidences: evOn, currentPowerWatts: 200.0))
        XCTAssertEqual(ctrl3.phase, .riding)
        XCTAssertTrue(pwrPromote.contains(.commitArmedPreBufferToRide))
    }

    func testMotionVeto3sDebounceGPSFreezeAndArchiveGate() {
        var ctrl = AutoRideSessionController(stepArchiveGateSeparately: true)
        let evOn = [PowerEvidence(origin: ctrlOrigin, state: .on, tier: .motionDerived, observedUptime: 10)]
        let evOff = [PowerEvidence(origin: ctrlOrigin, state: .off, tier: .motionDerived, observedUptime: 20)]

        _ = ctrl.evaluate(AutoRideSessionController.Input(nowUptime: 10, powerEvidences: evOn))
        _ = ctrl.evaluate(AutoRideSessionController.Input(nowUptime: 11, powerEvidences: evOn, armedDistanceMeters: 60))
        XCTAssertEqual(ctrl.phase, .riding)

        // Power evidence drops, but bike is coasting at 12 km/h -> Motion Veto keeps .riding!
        _ = ctrl.evaluate(AutoRideSessionController.Input(nowUptime: 20, powerEvidences: evOff, currentSpeedKmh: 12.0))
        _ = ctrl.evaluate(AutoRideSessionController.Input(nowUptime: 25, powerEvidences: evOff, currentSpeedKmh: 12.0))
        XCTAssertEqual(ctrl.phase, .riding)

        // Now stationary (speed < 3, power < 100) -> 3s debounce required before .powerOffGrace
        _ = ctrl.evaluate(AutoRideSessionController.Input(nowUptime: 30, powerEvidences: evOff, currentSpeedKmh: 0.5, currentPowerWatts: 10))
        _ = ctrl.evaluate(AutoRideSessionController.Input(nowUptime: 32.0, powerEvidences: evOff, currentSpeedKmh: 0.5, currentPowerWatts: 10))
        XCTAssertEqual(ctrl.phase, .riding)

        _ = ctrl.evaluate(AutoRideSessionController.Input(nowUptime: 33.1, powerEvidences: evOff, currentSpeedKmh: 0.5, currentPowerWatts: 10))
        XCTAssertEqual(ctrl.phase, .powerOffGrace(remainingSec: 30))
        // GPS fallback immediately frozen in powerOffGrace
        XCTAssertFalse(ctrl.shouldAllowGPSFallbackAndTrip(
            autoRideEnabled: true,
            hasEligibleHardwarePowerSource: true,
            demoModeEnabled: false,
            isCalibrating: false
        ))

        // Grace expires -> enters .archiveGate -> resolves valid ride with notifyUser: true
        let stopActions = ctrl.evaluate(AutoRideSessionController.Input(
            nowUptime: 64.0,
            powerEvidences: evOff,
            tripDistanceKm: 0.42,
            tripActiveSeconds: 50,
            archiveNotificationEnabled: true
        ))
        XCTAssertEqual(ctrl.phase, .archiveGate)
        XCTAssertTrue(stopActions.contains(.stopDisplayProjection))

        let gateActions = ctrl.evaluate(AutoRideSessionController.Input(
            nowUptime: 64.1,
            powerEvidences: evOff,
            tripDistanceKm: 0.42,
            tripActiveSeconds: 50,
            archiveNotificationEnabled: true
        ))
        XCTAssertEqual(ctrl.phase, .idle)
        XCTAssertTrue(gateActions.contains(.archiveTrip(notifyUser: true)))
        XCTAssertTrue(gateActions.contains(.releaseRideKeepAlive))
    }

    func testArchiveGateDiscardsShortFragmentSilentlyAndRespectsNotificationToggle() {
        // Short fragment (dist < 0.1 km && activeSec < 30s) -> silent discard, 0 notifications
        var ctrl1 = AutoRideSessionController()
        let evOn = [PowerEvidence(origin: vehOrigin, state: .on, tier: .ignitionSwitched, observedUptime: 10)]
        let evOff = [PowerEvidence(origin: vehOrigin, state: .off, tier: .ignitionSwitched, observedUptime: 20)]

        _ = ctrl1.evaluate(AutoRideSessionController.Input(nowUptime: 10, powerEvidences: evOn))
        _ = ctrl1.evaluate(AutoRideSessionController.Input(nowUptime: 11, powerEvidences: evOn, armedDistanceMeters: 55))
        _ = ctrl1.evaluate(AutoRideSessionController.Input(nowUptime: 20, powerEvidences: evOff))
        _ = ctrl1.evaluate(AutoRideSessionController.Input(nowUptime: 23.1, powerEvidences: evOff))
        let fragmentActions = ctrl1.evaluate(AutoRideSessionController.Input(
            nowUptime: 55.0,
            powerEvidences: evOff,
            tripDistanceKm: 0.06,
            tripActiveSeconds: 18,
            archiveNotificationEnabled: true
        ))
        XCTAssertEqual(ctrl1.phase, .idle)
        XCTAssertTrue(fragmentActions.contains(.discardPendingTripSilently))
        XCTAssertFalse(fragmentActions.contains(.archiveTrip(notifyUser: true)))

        // Valid ride with archiveNotificationEnabled == false -> .archiveTrip(notifyUser: false)
        var ctrl2 = AutoRideSessionController()
        _ = ctrl2.evaluate(AutoRideSessionController.Input(nowUptime: 10, powerEvidences: evOn))
        _ = ctrl2.evaluate(AutoRideSessionController.Input(nowUptime: 11, powerEvidences: evOn, armedDistanceMeters: 55))
        _ = ctrl2.evaluate(AutoRideSessionController.Input(nowUptime: 20, powerEvidences: evOff))
        _ = ctrl2.evaluate(AutoRideSessionController.Input(nowUptime: 23.1, powerEvidences: evOff))
        let quietActions = ctrl2.evaluate(AutoRideSessionController.Input(
            nowUptime: 55.0,
            powerEvidences: evOff,
            tripDistanceKm: 0.25,
            tripActiveSeconds: 45,
            archiveNotificationEnabled: false
        ))
        XCTAssertTrue(quietActions.contains(.archiveTrip(notifyUser: false)))
    }

    func testAllFiveHardwareTopologiesAndManualOverride() {
        // Topology 3: VehicleHead unlocked/ready + displayLink
        var ctrlVehDisp = AutoRideSessionController()
        let vehDispEv = [
            PowerEvidence(origin: vehOrigin, state: .on, tier: .ignitionSwitched, observedUptime: 10),
            PowerEvidence(origin: displayOrigin, state: .on, tier: .displayLink, observedUptime: 10)
        ]
        _ = ctrlVehDisp.evaluate(AutoRideSessionController.Input(nowUptime: 10, powerEvidences: vehDispEv))
        XCTAssertEqual(ctrlVehDisp.phase, .armed)

        // Topology 4: Controller-only (ignitionSwitched) with 2s wake & reachability gate
        var ctrlOnly = AutoRideSessionController()
        let ctrlEv = [PowerEvidence(origin: ctrlOrigin, state: .on, tier: .ignitionSwitched, observedUptime: 10)]
        let a0 = ctrlOnly.evaluate(AutoRideSessionController.Input(
            nowUptime: 10,
            powerEvidences: ctrlEv,
            displayReachable: false,
            displayWakeEnabled: true
        ))
        XCTAssertFalse(a0.contains(.requestDisplayWake))
        XCTAssertFalse(a0.contains(.startDisplayProjection))
        let a2 = ctrlOnly.evaluate(AutoRideSessionController.Input(
            nowUptime: 12.2,
            powerEvidences: ctrlEv,
            displayReachable: true,
            displayWakeEnabled: true
        ))
        XCTAssertTrue(a2.contains(.startDisplayProjection))

        // Topology 5: No eligible hardware trigger -> automatic manual-mode fallback
        var manualCtrl = AutoRideSessionController()
        let noHwActions = manualCtrl.evaluate(AutoRideSessionController.Input(
            nowUptime: 10,
            hasEligibleHardwarePowerSource: false,
            powerEvidences: [PowerEvidence(origin: bmsOrigin, state: .on, tier: .ineligible, observedUptime: 10)]
        ))
        XCTAssertTrue(noHwActions.isEmpty)
        XCTAssertEqual(manualCtrl.phase, .idle)
        XCTAssertTrue(manualCtrl.shouldAllowGPSFallbackAndTrip(
            autoRideEnabled: true,
            hasEligibleHardwarePowerSource: false,
            demoModeEnabled: false,
            isCalibrating: false
        ))

        // Explicit manual Start / End Trip override
        let startActions = manualCtrl.triggerManualRideStart(nowUptime: 20)
        XCTAssertEqual(manualCtrl.phase, .riding)
        XCTAssertTrue(manualCtrl.manualRideActive)
        XCTAssertTrue(startActions.contains(.ensureRideKeepAlive))

        // Periodic evaluate does not force powerOffGrace while manualRideActive
        _ = manualCtrl.evaluate(AutoRideSessionController.Input(nowUptime: 30, hasEligibleHardwarePowerSource: false))
        XCTAssertEqual(manualCtrl.phase, .riding)

        let stopActions = manualCtrl.triggerManualRideStop(
            distanceKm: 0.8,
            activeSeconds: 90,
            policy: AutoRidePolicy()
        )
        XCTAssertEqual(manualCtrl.phase, .idle)
        XCTAssertFalse(manualCtrl.manualRideActive)
        XCTAssertTrue(stopActions.contains(.archiveTrip(notifyUser: true)))
    }

    func testTriggerArchiveNowArchivesWhenAutoArchiveDisabledAndInfinityMotionVetoIgnored() {
        // Case A: explicit triggerArchiveNow archives valid trip even when autoArchiveOnPowerOff == false
        var ctrlA = AutoRideSessionController()
        let policyNoAutoArchive = AutoRidePolicy(autoArchiveOnPowerOff: false)
        let evOn = [PowerEvidence(origin: ctrlOrigin, state: .on, tier: .ignitionSwitched, observedUptime: 10)]
        let evOff = [PowerEvidence(origin: ctrlOrigin, state: .off, tier: .ignitionSwitched, observedUptime: 20)]

        _ = ctrlA.evaluate(AutoRideSessionController.Input(nowUptime: 10, policy: policyNoAutoArchive, powerEvidences: evOn))
        _ = ctrlA.evaluate(AutoRideSessionController.Input(nowUptime: 11, policy: policyNoAutoArchive, powerEvidences: evOn, armedDistanceMeters: 60))
        XCTAssertEqual(ctrlA.phase, .riding)

        _ = ctrlA.evaluate(AutoRideSessionController.Input(nowUptime: 20, policy: policyNoAutoArchive, powerEvidences: evOff))
        _ = ctrlA.evaluate(AutoRideSessionController.Input(nowUptime: 23.1, policy: policyNoAutoArchive, powerEvidences: evOff, tripDistanceKm: 5.0, tripActiveSeconds: 300))
        XCTAssertEqual(ctrlA.phase, .powerOffGrace(remainingSec: 30))

        let archiveActions = ctrlA.triggerArchiveNow(distanceKm: 5.0, activeSeconds: 300.0, policy: policyNoAutoArchive)
        XCTAssertEqual(ctrlA.phase, .idle)
        XCTAssertTrue(archiveActions.contains(.archiveTrip(notifyUser: true)))
        XCTAssertFalse(archiveActions.contains(.discardPendingTripSilently))

        // Case B: Double.infinity speed / power must NOT veto powerOffGrace, and non-finite nowUptime must be ignored safely
        var ctrlB = AutoRideSessionController()
        _ = ctrlB.evaluate(AutoRideSessionController.Input(nowUptime: 10, powerEvidences: evOn))
        _ = ctrlB.evaluate(AutoRideSessionController.Input(nowUptime: 11, powerEvidences: evOn, armedDistanceMeters: 60))
        XCTAssertEqual(ctrlB.phase, .riding)

        _ = ctrlB.evaluate(AutoRideSessionController.Input(nowUptime: 20, powerEvidences: evOff, currentSpeedKmh: .infinity, currentPowerWatts: .infinity))
        _ = ctrlB.evaluate(AutoRideSessionController.Input(nowUptime: 23.1, powerEvidences: evOff, currentSpeedKmh: .infinity, currentPowerWatts: .nan))
        XCTAssertEqual(ctrlB.phase, .powerOffGrace(remainingSec: 30))

        let nonFiniteUptimeActions = ctrlB.evaluate(AutoRideSessionController.Input(nowUptime: .infinity, powerEvidences: evOff))
        XCTAssertTrue(nonFiniteUptimeActions.isEmpty)
        XCTAssertEqual(ctrlB.phase, .powerOffGrace(remainingSec: 30))
    }

    func testDashboardConnectedRespectsAllowDisplayLinkPowerEvidence() {
        var ctrl = AutoRideSessionController()
        let policy = AutoRidePolicy(allowDisplayLinkPowerEvidence: false)
        let actions = ctrl.evaluate(AutoRideSessionController.Input(
            nowUptime: 10,
            policy: policy,
            powerEvidences: [],
            dashboardConnected: true
        ))
        XCTAssertEqual(ctrl.phase, .idle)
        XCTAssertTrue(actions.isEmpty)
    }

    func testMidRideAbortRoutesThroughArchiveGateAndResetsTripRecorder() {
        let profile = VehicleProfile.template(name: "中途中止测试车")
        let evOn = [PowerEvidence(origin: ctrlOrigin, state: .on, tier: .ignitionSwitched, observedUptime: 10)]
        let evOff = [PowerEvidence(origin: ctrlOrigin, state: .off, tier: .ignitionSwitched, observedUptime: 30)]

        // 1. Mid-ride demoModeEnabled = true from .riding with eligible distance -> emits .archiveTrip & resets TripRecorder before next ride
        var ctrlDemo = AutoRideSessionController()
        let recorder = TripRecorder()
        _ = ctrlDemo.evaluate(AutoRideSessionController.Input(nowUptime: 10, powerEvidences: evOn))
        recorder.beginArmedPreBuffer(profile: profile)
        _ = ctrlDemo.evaluate(AutoRideSessionController.Input(nowUptime: 11, powerEvidences: evOn, armedDistanceMeters: 60))
        XCTAssertEqual(ctrlDemo.phase, .riding)
        recorder.commitArmedPreBuffer(profile: profile)

        let ownership = FieldOwnershipMap(owners: [.speed: ctrlOrigin, .power: ctrlOrigin])
        for sec in 12...35 {
            let snap = UnifiedRideSnapshot(
                uptime: Double(sec),
                ownership: ownership,
                speedKmh: 25.0,
                powerWatts: 450.0
            )
            _ = recorder.recordStep(
                snapshot: snap,
                profile: profile,
                phase: ctrlDemo.phase,
                allowTripIntegration: true,
                allowGPSRecording: false,
                nowUptime: Double(sec)
            )
        }
        XCTAssertGreaterThan(recorder.currentTripDistanceKm, 0.1)
        XCTAssertGreaterThan(recorder.currentSampleCount, 0)

        let demoAbortActions = ctrlDemo.evaluate(AutoRideSessionController.Input(
            nowUptime: 36,
            powerEvidences: evOn,
            tripDistanceKm: recorder.currentTripDistanceKm,
            tripActiveSeconds: recorder.currentTripActiveSeconds,
            archiveNotificationEnabled: true,
            demoModeEnabled: true
        ))
        XCTAssertEqual(ctrlDemo.phase, .idle)
        XCTAssertTrue(demoAbortActions.contains(.stopDisplayProjection))
        XCTAssertTrue(demoAbortActions.contains(.archiveTrip(notifyUser: true)))
        XCTAssertTrue(demoAbortActions.contains(.releaseRideKeepAlive))

        // Even if caller missed resetting TripRecorder before starting a new armed phase, beginArmedPreBuffer must clear prior trip state
        recorder.beginArmedPreBuffer(profile: profile)
        XCTAssertEqual(recorder.currentTripDistanceKm, 0)
        XCTAssertEqual(recorder.currentSampleCount, 0)
        XCTAssertFalse(recorder.hasActiveTripData)

        // 2. Mid-ride policy.enabled = false with short distance -> emits .discardPendingTripSilently
        var ctrlPolicy = AutoRideSessionController()
        _ = ctrlPolicy.evaluate(AutoRideSessionController.Input(nowUptime: 10, powerEvidences: evOn))
        _ = ctrlPolicy.evaluate(AutoRideSessionController.Input(nowUptime: 11, powerEvidences: evOn, armedDistanceMeters: 55))
        XCTAssertEqual(ctrlPolicy.phase, .riding)
        let disabledPolicy = AutoRidePolicy(enabled: false)
        let policyAbortActions = ctrlPolicy.evaluate(AutoRideSessionController.Input(
            nowUptime: 15,
            policy: disabledPolicy,
            powerEvidences: evOn,
            tripDistanceKm: 0.03,
            tripActiveSeconds: 5
        ))
        XCTAssertEqual(ctrlPolicy.phase, .idle)
        XCTAssertTrue(policyAbortActions.contains(.stopDisplayProjection))
        XCTAssertTrue(policyAbortActions.contains(.discardPendingTripSilently))
        XCTAssertTrue(policyAbortActions.contains(.releaseRideKeepAlive))

        // 3. Mid-grace hasEligibleHardwarePowerSource = false with eligible distance -> emits .archiveTrip
        var ctrlGrace = AutoRideSessionController()
        _ = ctrlGrace.evaluate(AutoRideSessionController.Input(nowUptime: 10, powerEvidences: evOn))
        _ = ctrlGrace.evaluate(AutoRideSessionController.Input(nowUptime: 11, powerEvidences: evOn, armedDistanceMeters: 60))
        _ = ctrlGrace.evaluate(AutoRideSessionController.Input(nowUptime: 30, powerEvidences: evOff))
        _ = ctrlGrace.evaluate(AutoRideSessionController.Input(nowUptime: 33.1, powerEvidences: evOff, tripDistanceKm: 0.5, tripActiveSeconds: 45))
        XCTAssertEqual(ctrlGrace.phase, .powerOffGrace(remainingSec: 30))

        let hwLossActions = ctrlGrace.evaluate(AutoRideSessionController.Input(
            nowUptime: 35,
            hasEligibleHardwarePowerSource: false,
            powerEvidences: [],
            tripDistanceKm: 0.5,
            tripActiveSeconds: 45,
            archiveNotificationEnabled: false
        ))
        XCTAssertEqual(ctrlGrace.phase, .idle)
        XCTAssertTrue(hwLossActions.contains(.stopDisplayProjection))
        XCTAssertTrue(hwLossActions.contains(.archiveTrip(notifyUser: false)))
        XCTAssertTrue(hwLossActions.contains(.releaseRideKeepAlive))
    }
}
