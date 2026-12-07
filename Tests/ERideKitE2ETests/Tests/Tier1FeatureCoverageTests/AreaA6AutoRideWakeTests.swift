import Foundation
import XCTest
import ERideDomain
import ERideRadio
import ERideCore
import PluginControllerLingbo
import E2ETestSupport

final class AreaA6AutoRideWakeTests: XCTestCase {

    // MARK: - E2E_T1_A6_01 (F22)

    func test_E2E_T1_A6_01_FiveStateAutoRideFullHappyLifecycle() {
        var controller = AutoRideSessionController(stepArchiveGateSeparately: true)
        let policy = AutoRidePolicy(
            enabled: true,
            autoStartProjectionOnPowerOn: true,
            autoArchiveOnPowerOff: true,
            gracePeriodSeconds: 15,
            promotionMinSpeedKmh: 6.0,
            promotionSpeedDurationSec: 2.0,
            promotionMinDistanceMeters: 25.0,
            powerOffDebounceSeconds: 3.0,
            archiveMinDistanceKm: 0.05,
            archiveMinActiveSeconds: 10.0
        )
        let origin = TelemetryOrigin(domain: .vehicleHead, pluginID: "vehicle.ninebot", displayLabel: "车机")
        let onEvidence = [PowerEvidence(origin: origin, state: .on, tier: .ignitionSwitched, observedUptime: 10.0, reason: "unlocked")]
        let offEvidence = [PowerEvidence(origin: origin, state: .off, tier: .ignitionSwitched, observedUptime: 50.0, reason: "locked")]

        XCTAssertEqual(controller.phase, .idle)

        // 1. idle -> armed on eligible power ON
        let a1 = controller.evaluate(AutoRideSessionController.Input(
            nowUptime: 10.0,
            policy: policy,
            powerEvidences: onEvidence,
            displayReachable: false,
            displayWakeEnabled: true
        ))
        XCTAssertEqual(controller.phase, .armed)
        XCTAssertTrue(a1.contains(.ensureRideKeepAlive))
        XCTAssertTrue(a1.contains(.beginArmedPreBuffer))
        XCTAssertFalse(a1.contains(.requestDisplayWake)) // 2s boot delay not yet elapsed

        // 2. After 2.0s in armed, requestDisplayWake fires; once displayReachable=true, startDisplayProjection fires
        let a2 = controller.evaluate(AutoRideSessionController.Input(
            nowUptime: 12.1,
            policy: policy,
            powerEvidences: onEvidence,
            displayReachable: false,
            displayWakeEnabled: true
        ))
        XCTAssertTrue(a2.contains(.requestDisplayWake))

        let a3 = controller.evaluate(AutoRideSessionController.Input(
            nowUptime: 12.5,
            policy: policy,
            powerEvidences: onEvidence,
            displayReachable: true,
            displayWakeEnabled: true,
            displayWakeActive: true
        ))
        XCTAssertTrue(a3.contains(.startDisplayProjection))

        // 3. armed -> riding once armed distance >= 25m
        let a4 = controller.evaluate(AutoRideSessionController.Input(
            nowUptime: 15.0,
            policy: policy,
            powerEvidences: onEvidence,
            currentSpeedKmh: 18.0,
            currentPowerWatts: 450.0,
            armedDistanceMeters: 30.0,
            displayReachable: true,
            displayWakeEnabled: true,
            displayWakeActive: true,
            streamRunning: true
        ))
        XCTAssertEqual(controller.phase, .riding)
        XCTAssertTrue(a4.contains(.commitArmedPreBufferToRide))

        // 4. riding -> powerOffGrace after 3s stationary power-off debounce
        _ = controller.evaluate(AutoRideSessionController.Input(
            nowUptime: 50.0,
            policy: policy,
            powerEvidences: offEvidence,
            currentSpeedKmh: 0.0,
            currentPowerWatts: 0.0,
            tripDistanceKm: 1.2,
            tripActiveSeconds: 180.0,
            streamRunning: true
        ))
        XCTAssertEqual(controller.phase, .riding)

        _ = controller.evaluate(AutoRideSessionController.Input(
            nowUptime: 53.2,
            policy: policy,
            powerEvidences: offEvidence,
            currentSpeedKmh: 0.0,
            currentPowerWatts: 0.0,
            tripDistanceKm: 1.2,
            tripActiveSeconds: 180.0,
            streamRunning: true
        ))
        XCTAssertEqual(controller.phase, .powerOffGrace(remainingSec: 15))

        // Mid-grace countdown check
        _ = controller.evaluate(AutoRideSessionController.Input(
            nowUptime: 60.2,
            policy: policy,
            powerEvidences: offEvidence,
            tripDistanceKm: 1.2,
            tripActiveSeconds: 180.0,
            streamRunning: true
        ))
        XCTAssertEqual(controller.phase, .powerOffGrace(remainingSec: 8))

        // 5. Grace expires -> archiveGate (stepArchiveGateSeparately == true)
        let aGraceExpire = controller.evaluate(AutoRideSessionController.Input(
            nowUptime: 68.5,
            policy: policy,
            powerEvidences: offEvidence,
            tripDistanceKm: 1.2,
            tripActiveSeconds: 180.0,
            streamRunning: true
        ))
        XCTAssertEqual(controller.phase, .archiveGate)
        XCTAssertTrue(aGraceExpire.contains(.stopDisplayProjection))

        // 6. archiveGate -> idle with archiveTrip(notifyUser: true) + releaseRideKeepAlive
        let aArchive = controller.evaluate(AutoRideSessionController.Input(
            nowUptime: 68.6,
            policy: policy,
            powerEvidences: offEvidence,
            tripDistanceKm: 1.2,
            tripActiveSeconds: 180.0,
            archiveNotificationEnabled: true
        ))
        XCTAssertEqual(controller.phase, .idle)
        XCTAssertTrue(aArchive.contains(.archiveTrip(notifyUser: true)))
        XCTAssertTrue(aArchive.contains(.releaseRideKeepAlive))
        XCTAssertEqual(controller.archiveGateEvaluationsCount, 1)
    }

    // MARK: - E2E_T1_A6_02 (F21)

    func test_E2E_T1_A6_02_DisplayWakeCoordinatorEpochAndDelay() {
        let wakeCoordinator = DisplayWakeCoordinator(
            bootAnimationDelaySeconds: 2.0,
            cooldownSeconds: 4.0,
            maxAttemptsPerCycle: 5
        )
        let router = CapabilityRouter(wakeCoordinator: wakeCoordinator)
        let mockPlugin = MockDisplayWakePlugin(isDisplayWakeEnabled: true, initialState: .standby, autoAckWake: false)

        let wakeChanges = LockedBox<[DisplayWakeState]>([])
        let exitedCount = LockedBox<Int>(0)
        router.onDisplayWakeStateChanged = { state in
            wakeChanges.withValue { $0.append(state) }
        }
        router.onVehicleExitedDisplay = {
            exitedCount.withValue { $0 += 1 }
        }

        router.register(plugins: [mockPlugin])
        XCTAssertTrue(router.isDisplayWakeEnabled)

        // Note: beginPowerSession requires uptime > 0
        wakeCoordinator.beginPowerSession(at: 100.0)
        let epoch1 = wakeCoordinator.sessionEpoch

        // Before 2.0s boot animation delay -> blocked
        XCTAssertFalse(router.requestDisplayWake(modeID: "standard", reason: .autoRidePowerOn, nowUptime: 101.2))
        XCTAssertEqual(mockPlugin.wakeRequests.count, 0)

        // After 2.0s -> first wake attempt sent
        XCTAssertTrue(router.requestDisplayWake(modeID: "standard", reason: .autoRidePowerOn, nowUptime: 102.2))
        XCTAssertEqual(mockPlugin.wakeRequests.count, 1)
        XCTAssertEqual(wakeCoordinator.attemptsInCycle, 1)

        // Within 4.0s cooldown -> suppressed
        XCTAssertFalse(router.requestDisplayWake(modeID: "standard", reason: .autoRidePowerOn, nowUptime: 104.0))
        XCTAssertEqual(mockPlugin.wakeRequests.count, 1)

        // After 4.0s cooldown -> second attempt allowed
        XCTAssertTrue(router.requestDisplayWake(modeID: "standard", reason: .autoRidePowerOn, nowUptime: 106.5))
        XCTAssertEqual(mockPlugin.wakeRequests.count, 2)
        XCTAssertEqual(wakeCoordinator.attemptsInCycle, 2)

        // Vehicle exits display -> suppresses cycle + notifies router callback
        mockPlugin.simulateVehicleExitedDisplay()
        XCTAssertEqual(exitedCount.get(), 1)
        XCTAssertTrue(wakeCoordinator.isSuppressedForCycle)
        XCTAssertFalse(router.requestDisplayWake(modeID: "standard", reason: .autoRidePowerOn, nowUptime: 120.0))

        // New power session bumps sessionEpoch and clears suppression
        wakeCoordinator.endPowerSession()
        wakeCoordinator.beginPowerSession(at: 200.0)
        XCTAssertGreaterThan(wakeCoordinator.sessionEpoch, epoch1)
        XCTAssertFalse(wakeCoordinator.isSuppressedForCycle)
        XCTAssertTrue(router.requestDisplayWake(modeID: "compatNav", reason: .manualUser, nowUptime: 200.5))
        XCTAssertEqual(mockPlugin.wakeRequests.count, 3)

        router.requestDisplaySleep()
        XCTAssertEqual(mockPlugin.sleepRequestCount, 1)
    }

    // MARK: - E2E_T1_A6_03 (F23)

    func test_E2E_T1_A6_03_TripRecorderArmedPreBufferStitching() {
        let profile = VehicleProfile.template(
            name: "Stitch Rig",
            controllerPluginID: "controller.lingbo",
            batteryPack: BatteryPackSpec(platform: .v72, chemistry: .ncm, capacityAh: 40, baseWhPerKm: 28.0)
        )
        let ctrlOrigin = TelemetryOrigin(domain: .controller, pluginID: "controller.lingbo", displayLabel: "FOC")
        let ownership = FieldOwnershipMap(owners: [.speed: ctrlOrigin, .power: ctrlOrigin])

        let recorder = TripRecorder()
        recorder.beginArmedPreBuffer(profile: profile)

        let baseDate = Date(timeIntervalSince1970: 1_760_400_000)
        // Feed 4 seconds of armed riding at 36 km/h (10 m/s -> ~30m over 3 intervals)
        for idx in 0..<4 {
            let t = 10.0 + Double(idx)
            let snap = UnifiedRideSnapshot(
                uptime: t,
                primaryOrigin: ctrlOrigin,
                ownership: ownership,
                speedKmh: 36.0,
                powerWatts: 720.0,
                batteryPercent: 90.0,
                batteryVoltageVolts: 76.0,
                hasGPSFix: true,
                latitudeWGS84: 31.2300 + Double(idx) * 0.0001,
                longitudeWGS84: 121.4700
            )
            recorder.recordStep(
                snapshot: snap,
                profile: profile,
                phase: .armed,
                allowTripIntegration: true,
                allowGPSRecording: true,
                nowUptime: t,
                nowDate: baseDate.addingTimeInterval(Double(idx))
            )
        }

        XCTAssertEqual(recorder.armedSampleCount, 4)
        XCTAssertEqual(recorder.armedDistanceMeters, 30.0, accuracy: 0.5)
        XCTAssertEqual(recorder.currentTripDistanceKm, 0.0, accuracy: 0.0001)

        // Commit armed pre-buffer -> seamlessly stitches armed distance & samples into active trip
        recorder.commitArmedPreBuffer(profile: profile)
        XCTAssertEqual(recorder.armedSampleCount, 0)
        XCTAssertEqual(recorder.currentTripDistanceKm, 0.030, accuracy: 0.002)
        XCTAssertGreaterThan(recorder.currentSampleCount, 0)

        // Continue active riding for 2 more seconds at 36 km/h (+20m -> total ~50m)
        for idx in 4..<6 {
            let t = 10.0 + Double(idx)
            let snap = UnifiedRideSnapshot(
                uptime: t,
                primaryOrigin: ctrlOrigin,
                ownership: ownership,
                speedKmh: 36.0,
                powerWatts: 720.0,
                batteryPercent: 89.0,
                batteryVoltageVolts: 75.8,
                hasGPSFix: true,
                latitudeWGS84: 31.2300 + Double(idx) * 0.0001,
                longitudeWGS84: 121.4700
            )
            recorder.recordStep(
                snapshot: snap,
                profile: profile,
                phase: .riding,
                allowTripIntegration: true,
                allowGPSRecording: true,
                nowUptime: t,
                nowDate: baseDate.addingTimeInterval(Double(idx))
            )
        }

        XCTAssertEqual(recorder.currentTripDistanceKm, 0.050, accuracy: 0.002)

        // PowerOffGrace freezes GPS recording when allowGPSRecording == false
        let preGraceSamples = recorder.currentSampleCount
        let graceSnap = UnifiedRideSnapshot(
            uptime: 18.0,
            primaryOrigin: ctrlOrigin,
            ownership: ownership,
            speedKmh: 5.0, // walking away with phone
            powerWatts: 0.0,
            hasGPSFix: true,
            latitudeWGS84: 31.2350,
            longitudeWGS84: 121.4750
        )
        recorder.recordStep(
            snapshot: graceSnap,
            profile: profile,
            phase: .powerOffGrace(remainingSec: 30),
            allowTripIntegration: false,
            allowGPSRecording: false,
            nowUptime: 18.0,
            nowDate: baseDate.addingTimeInterval(8.0)
        )
        XCTAssertEqual(recorder.currentSampleCount, preGraceSamples)

        let archived = recorder.makeArchiveRecord(circumferenceMeters: profile.calibration.circumferenceMeters, profile: profile, now: baseDate.addingTimeInterval(8.0))
        XCTAssertEqual(archived.record.vehicleProfileID, profile.id)
        XCTAssertEqual(archived.record.distanceKm, 0.050, accuracy: 0.003)
        XCTAssertTrue(archived.detail.gpsSamples.allSatisfy { ($0.latitude ?? 0) < 31.2310 })
    }

    // MARK: - E2E_T1_A6_04 (F20)

    func test_E2E_T1_A6_04_GenericControllerClientAlwaysPoweredAndWatchdog() async throws {
        let broker = MockBLERadioBroker()
        let peripheralID = UUID()
        broker.simulateDiscover(BLEDiscoveredPeripheral(
            id: peripheralID,
            name: "LBMC_AlwaysOn",
            rssi: -48,
            advertisedServiceUUIDs: [LingboProtocol.serviceUUIDString]
        ))
        broker.setSimulatedCharacteristics(
            [LingboProtocol.serviceUUIDString: [LingboProtocol.notifyUUIDString, LingboProtocol.writeUUIDString]],
            supportsBothWriteModes: true,
            for: peripheralID
        )

        let responder = SimulatedLingboPeripheralResponder(
            broker: broker,
            focFrames: [SimulatedLingboPeripheralResponder.makeFOCMonitorFrame(rpm: 420, vdc: 72.0, idc: 10.0)]
        )
        responder.start(pollInterval: 0.01)
        defer { responder.stop() }

        let config = LingboVehicleConfig(adaptivePollingEnabled: false, manualPollIntervalMs: 100, isAlwaysPowered: true)
        let driver = LingboControllerDriver(config: config, circumferenceMeters: 0.90)
        let client = GenericControllerClient(
            driver: driver,
            broker: broker,
            watchdogTimeoutSeconds: 0.45,
            backoffBaseSeconds: 0.1,
            maxBackoffSeconds: 0.2
        )

        let cfgData = config.encodedData() ?? Data()
        let profile = VehicleProfile.template(
            name: "AlwaysPowered",
            controllerPluginID: LingboControllerDriver.pluginID,
            calibration: CalibrationSpec(circumferenceMeters: 0.90),
            pluginConfigs: [LingboControllerDriver.pluginID: cfgData]
        )
        client.configure(profile: profile)

        let observations = LockedBox<[TelemetryObservation]>([])
        let states = LockedBox<[BLELinkSessionState]>([])
        client.onObservation = { obs in
            observations.withValue { $0.append(obs) }
        }
        client.onStateChanged = { st in
            states.withValue { $0.append(st) }
        }

        client.start()
        defer { client.stop() }

        let gotObservation = await AsyncPoller.waitUntil(timeout: 3.0) {
            observations.get().contains(where: { ($0.speedKmh ?? 0) > 10.0 })
        }
        XCTAssertTrue(gotObservation, "Expected Lingbo FOC observation via GenericControllerClient")

        let firstObs = try XCTUnwrap(observations.get().last(where: { ($0.speedKmh ?? 0) > 10.0 }))
        XCTAssertEqual(firstObs.origin.domain, .controller)
        XCTAssertGreaterThan(firstObs.speedKmh ?? 0, 10.0)
        // Always-powered controller must emit .motionDerived (not .ignitionSwitched)
        XCTAssertEqual(firstObs.powerEvidence?.tier, .motionDerived)
        XCTAssertEqual(firstObs.powerEvidence?.state, .on)

        // Trigger watchdog drop by silencing responder, then verify watchdog reconnects & recovers
        let connectCountBefore = broker.session(for: .controller)?.connectCount ?? 0
        responder.respondToCommands = false

        let watchdogTriggered = await AsyncPoller.waitUntil(timeout: 3.0) {
            states.get().contains {
                if case .reconnecting = $0 { return true }
                if case .failed = $0 { return true }
                return false
            } || (broker.session(for: .controller)?.connectCount ?? 0) > connectCountBefore
        }
        XCTAssertTrue(watchdogTriggered, "Expected watchdog timeout drop & reconnect attempt")

        let countAfterDrop = observations.get().count
        responder.respondToCommands = true
        let recovered = await AsyncPoller.waitUntil(timeout: 3.0) {
            observations.get().count > countAfterDrop
        }
        XCTAssertTrue(recovered, "Expected controller client to recover telemetry after watchdog reconnect")
    }

    // MARK: - E2E_T1_A6_05 (F20)

    func test_E2E_T1_A6_05_GenericBatteryClientShellLifecycle() async throws {
        let broker = MockBLERadioBroker()
        let bmsID = UUID()
        let bmsDriver = MockSmartBMSDriver(
            batteryPercent: 78.0,
            batteryVoltageVolts: 73.2,
            estimatedRangeKm: 54.0,
            emittedPowerEvidenceState: .on,
            emittedPowerEvidenceTier: .ignitionSwitched // Client MUST downgrade to .ineligible!
        )

        let client = GenericBatteryClient(
            driver: bmsDriver,
            broker: broker,
            watchdogTimeoutSeconds: 5.0,
            backoffBaseSeconds: 0.2,
            maxBackoffSeconds: 0.5
        )
        let profile = VehicleProfile.template(name: "BMS Shell Test", batteryPluginID: bmsDriver.pluginID)
        client.configure(profile: profile)

        let observations = LockedBox<[TelemetryObservation]>([])
        client.onObservation = { obs in
            observations.withValue { $0.append(obs) }
        }

        // 1. Start scanning -> simulate discovery with manufacturerData -> passive advertisement & connection lifecycle
        let advPeripheral = BLEDiscoveredPeripheral(
            id: bmsID,
            name: "JBD-BMS-01",
            rssi: -60,
            advertisedServiceUUIDs: [MockSmartBMSDriver.serviceUUIDString],
            manufacturerData: Data([0x01, 0x02, 0x03])
        )
        broker.setSimulatedCharacteristics(
            [MockSmartBMSDriver.serviceUUIDString: [MockSmartBMSDriver.notifyUUIDString, MockSmartBMSDriver.writeUUIDString]],
            supportsBothWriteModes: true,
            for: bmsID
        )
        client.start()
        defer { client.stop() }
        broker.simulateDiscover(advPeripheral)

        let gotAdvObs = await AsyncPoller.waitUntil(timeout: 3.0) {
            !observations.get().isEmpty
        }
        XCTAssertTrue(gotAdvObs)
        XCTAssertEqual(observations.get().first?.powerEvidence?.tier, .ineligible)

        // 2. Full connection lifecycle (scan -> lease -> characteristics -> handshake -> notification)
        let connectedAndHandshaked = await AsyncPoller.waitUntil(timeout: 3.0) {
            (broker.session(for: .batteryBMS)?.state.isConnected ?? false) && bmsDriver.handshakeCount >= 1
        }
        XCTAssertTrue(connectedAndHandshaked)

        let session = try XCTUnwrap(broker.session(for: .batteryBMS))
        let preNotifyCount = observations.get().count
        session.simulateIncomingValue(
            characteristicUUID: MockSmartBMSDriver.notifyUUIDString,
            data: Data([0xDD, 0x03, 0x00, 0x04, 0x77])
        )

        let gotNotifyObs = await AsyncPoller.waitUntil(timeout: 2.0) {
            observations.get().count > preNotifyCount
        }
        XCTAssertTrue(gotNotifyObs)
        let latest = try XCTUnwrap(observations.get().last)
        XCTAssertEqual(latest.origin.domain, .batteryBMS)
        XCTAssertEqual(latest.batteryPercent ?? 0, 78.0, accuracy: 0.01)
        XCTAssertEqual(latest.batteryVoltageVolts ?? 0, 73.2, accuracy: 0.01)
        XCTAssertEqual(latest.powerEvidence?.tier, .ineligible)
    }
}
