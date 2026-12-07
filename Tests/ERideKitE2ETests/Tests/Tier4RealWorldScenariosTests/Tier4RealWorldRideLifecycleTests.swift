import E2ETestSupport
import ERideCore
import ERideDomain
import ERideRadio
import Foundation
import PluginControllerLingbo
import PluginDisplayNinebot
import PluginVehicleNinebot
import XCTest

final class Tier4RealWorldRideLifecycleTests: XCTestCase {

    private func makeTempDir(prefix: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func configureNinebotMockPeripheral(
        on broker: MockBLERadioBroker,
        peripheralID: UUID,
        btName: String = "Ninebot_E2E"
    ) {
        let services = [NinebotTelemetrySession.nordicServiceUUID]
        let chars: [String: [String]] = [
            NinebotTelemetrySession.nordicServiceUUID: [
                NinebotTelemetrySession.nordicWriteUUID,
                NinebotTelemetrySession.nordicNotifyUUID,
            ],
            "00001800-0000-1000-8000-00805F9B34FB": [
                NinebotTelemetrySession.deviceNameUUID,
            ],
        ]
        broker.simulateDiscover(BLEDiscoveredPeripheral(id: peripheralID, name: btName, rssi: -48, advertisedServiceUUIDs: services, localName: btName))
        broker.setDiscoveredServices(services, for: peripheralID)
        broker.setSimulatedCharacteristics(chars, supportsBothWriteModes: true, for: peripheralID)
    }

    private func configureLingboMockPeripheral(
        on broker: MockBLERadioBroker,
        peripheralID: UUID,
        name: String = "LBMC_72182"
    ) {
        let services = [LingboProtocol.serviceUUIDString]
        let chars: [String: [String]] = [
            LingboProtocol.serviceUUIDString: [
                LingboProtocol.notifyUUIDString,
                LingboProtocol.writeUUIDString,
                LingboProtocol.authCharacteristicUUIDString,
            ]
        ]
        broker.simulateDiscover(BLEDiscoveredPeripheral(id: peripheralID, name: name, rssi: -45, advertisedServiceUUIDs: services, localName: name))
        broker.setDiscoveredServices(services, for: peripheralID)
        broker.setSimulatedCharacteristics(chars, supportsBothWriteModes: true, for: peripheralID)
    }

    private func makeCredential(
        sn: Data = Data("N2GTC2401A0001".utf8),
        pwd: Data = Data((0xA0..<0xB0)),
        authParam: Data = Data((0x10..<0x20)),
        btName: String = "Ninebot_E2E",
        peripheralID: UUID
    ) -> NinebotCredential {
        NinebotCredential(
            snHex: NinebotHex.encode(sn),
            pwdHex: NinebotHex.encode(pwd),
            btName: btName,
            authParamHex: NinebotHex.encode(authParam),
            ident: "nb_t4",
            advVersion: 3,
            model: 2,
            peripheralUUID: peripheralID.uuidString,
            nusChannel: .nordic,
            bleBoardAddr: 0x04,
            createdAt: Date()
        )
    }

    // MARK: - E2E_T4_01 (F6..F13, F18..F25, F31..F32)

    func test_E2E_T4_01_ColdStartToFirstMixedVehicleRide() async throws {
        let tempDir = try makeTempDir(prefix: "e2e-t4-01")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let suiteName = "e2e.t4.01.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        // 1. Cold start: 0 vehicles + demo preview
        let profileStore = ProfileStore(baseDirectory: tempDir)
        let historyStore = RideHistoryStore(baseDirectory: tempDir)
        let prefsStore = AppPreferencesStore(defaults: defaults)
        let secretStore = E2EFaultSecretStore()
        let logger = AppLogger(maxCount: 300)

        XCTAssertTrue(profileStore.profiles.isEmpty)
        XCTAssertNil(profileStore.activeProfile)

        prefsStore.demoModeEnabled = true
        let demoSim = DemoRideSimulator(startUptime: 10.0)
        let demoSnap = demoSim.nextSnapshot(nowUptime: 16.0, profile: nil)
        XCTAssertTrue(demoSnap.isSimulated)
        prefsStore.demoModeEnabled = false

        // 2. Build mixed Ninebot + Lingbo vehicle profile & inspect live waterfall
        let broker = MockBLERadioBroker()
        let nbID = UUID()
        let lbID = UUID()
        configureNinebotMockPeripheral(on: broker, peripheralID: nbID)
        configureLingboMockPeripheral(on: broker, peripheralID: lbID)

        var nbConfig = NinebotVehicleConfig.preset(.twoWheeler)
        nbConfig.boundPeripheralID = nbID
        nbConfig.tftWakeEnabled = true
        // Keep essential registers active so full mixed ride converges quickly & deterministically
        nbConfig.registerTable.voltageReg.enabled = false
        nbConfig.registerTable.estimatedRangeReg.enabled = false
        nbConfig.registerTable.remainingRangeReg.enabled = false
        nbConfig.registerTable.referenceSpeedReg.enabled = false
        nbConfig.registerTable.powerReg.enabled = false

        let lbConfig = LingboVehicleConfig(adaptivePollingEnabled: true, manualPollIntervalMs: 100, isAlwaysPowered: false)
        var pluginConfigs: [String: Data] = [:]
        if let d = nbConfig.encodedData() { pluginConfigs[NinebotTelemetrySession.pluginID] = d }
        if let d = lbConfig.encodedData() { pluginConfigs[LingboControllerDriver.pluginID] = d }

        let profile = VehicleProfile.template(
            name: "Mixed 72V Flagship",
            vehiclePluginID: NinebotTelemetrySession.pluginID,
            displayPluginID: NinebotDisplayPlugin.pluginID,
            controllerPluginID: LingboControllerDriver.pluginID,
            batteryPack: BatteryPackSpec(platform: .v72, chemistry: .ncm, capacityAh: 40.0, baseWhPerKm: 28.0),
            fieldAuthority: FieldAuthorityPolicy(
                speedPriority: [.controller, .vehicleHead, .phoneSensor],
                powerPriority: [.controller, .vehicleHead],
                batteryPercentPriority: [.vehicleHead, .batteryBMS, .controller],
                batteryVoltagePriority: [.controller, .vehicleHead],
                tirePressurePriority: [.vehicleHead]
            ),
            autoRide: AutoRidePolicy(
                enabled: true,
                gracePeriodSeconds: 10,
                promotionMinSpeedKmh: 5.0,
                promotionSpeedDurationSec: 2.0,
                promotionMinDistanceMeters: 10.0,
                promotionMinPowerWatts: 150.0,
                promotionPowerDurationSec: 2.0,
                motionVetoSpeedKmh: 3.0,
                motionVetoPowerWatts: 100.0,
                powerOffDebounceSeconds: 1.5,
                archiveMinDistanceKm: 0.02,
                archiveMinActiveSeconds: 4.0
            ),
            pluginConfigs: pluginConfigs
        )
        profileStore.add(profile, activate: true)
        XCTAssertEqual(profileStore.activeProfileID, profile.id)

        let cred = makeCredential(peripheralID: nbID)
        try NinebotCredentialStorage.save(cred, profileID: profile.id, secretStore: secretStore)

        let hub = TelemetryHub()
        let hubBox = LockedBox(hub)

        let nbResponder = SimulatedNinebotVehicleResponder(broker: broker)
        nbResponder.batteryPercent = 88
        nbResponder.setTirePressure(frontBar: 2.4, rearBar: 2.6)
        nbResponder.setVehicleUnlockedReady(true)
        nbResponder.start(pollInterval: 0.005)
        defer { nbResponder.stop() }

        let lbCruiseFrame = SimulatedLingboPeripheralResponder.makeFOCMonitorFrame(rpm: 720, vdc: 78.2, idc: 18.0, gear: 3)
        let lbResponder = SimulatedLingboPeripheralResponder(broker: broker, focFrames: [lbCruiseFrame])
        lbResponder.start(pollInterval: 0.005)
        defer { lbResponder.stop() }

        let nbSession = NinebotTelemetrySession(config: nbConfig)
        let router = CapabilityRouter(wakeCoordinator: DisplayWakeCoordinator(bootAnimationDelaySeconds: 2.0))
        router.register(plugins: [nbSession])
        nbSession.onObservation = { obs in hubBox.value.publish(obs) }
        nbSession.start(profile: profile, broker: broker, secretStore: secretStore, logger: logger)
        defer { nbSession.stop() }

        let lbDriver = LingboControllerDriver(config: lbConfig, circumferenceMeters: profile.calibration.circumferenceMeters)
        let lbClient = GenericControllerClient(driver: lbDriver, broker: broker, logger: logger, bindBrokerDiscovery: false)
        lbClient.boundPeripheralID = lbID
        lbClient.configure(profile: profile)
        lbClient.onObservation = { obs in hubBox.value.publish(obs) }
        lbClient.start()
        defer { lbClient.stop() }

        let gotMixedLive = await AsyncPoller.waitUntil(timeout: 8.0, pollInterval: 0.02) {
            let u = ProcessInfo.processInfo.systemUptime
            let out = hub.produceSnapshot(profile: profile, nowUptime: u)
            return out.snapshot.batteryPercent == 88.0
                && out.snapshot.tirePressure?.frontPressureBar != nil
                && (out.snapshot.batteryVoltageVolts ?? 0) > 78.0
                && (out.snapshot.speedKmh ?? 0) > 20.0
                && out.snapshot.vehicleMainPowerOn == true
        }
        XCTAssertTrue(gotMixedLive)

        let waterfall = hub.buildWaterfall(profile: profile, nowUptime: ProcessInfo.processInfo.systemUptime)
        XCTAssertEqual(waterfall.rows.first(where: { $0.field == .batteryPercent })?.activeDomain, .vehicleHead)
        XCTAssertEqual(waterfall.rows.first(where: { $0.field == .batteryVoltage })?.activeDomain, .controller)

        // 3. Unlock -> armed (2s delay -> 0x23:0x71 wake) -> riding
        var autoRide = AutoRideSessionController()
        let recorder = TripRecorder()
        let t0 = ProcessInfo.processInfo.systemUptime
        let phoneOrigin = TelemetryOrigin(domain: .phoneSensor, pluginID: "platform.location", displayLabel: "手机GPS")

        let step0 = hub.produceSnapshot(profile: profile, nowUptime: t0)
        _ = autoRide.evaluate(AutoRideSessionController.Input(
            nowUptime: t0,
            policy: profile.autoRide,
            powerEvidences: step0.powerEvidences,
            currentSpeedKmh: step0.snapshot.speedKmh,
            currentPowerWatts: step0.snapshot.powerWatts,
            displayReachable: false,
            displayWakeEnabled: true
        ))
        XCTAssertEqual(autoRide.phase, .armed)
        recorder.beginArmedPreBuffer(profile: profile)
        router.wakeCoordinator.beginPowerSession(at: t0)
        XCTAssertFalse(router.requestDisplayWake(modeID: "standard", reason: .autoRidePowerOn, nowUptime: t0 + 0.5))

        // Tick while in .armed starts promotion timer; subsequent tick >= promotionSpeedDurationSec promotes to .riding
        _ = autoRide.evaluate(AutoRideSessionController.Input(
            nowUptime: t0 + 0.2,
            policy: profile.autoRide,
            powerEvidences: step0.powerEvidences,
            currentSpeedKmh: step0.snapshot.speedKmh,
            currentPowerWatts: step0.snapshot.powerWatts,
            displayReachable: false,
            displayWakeEnabled: true
        ))
        XCTAssertEqual(autoRide.phase, .armed)

        // After >= 2s: wake succeeds + armed promotes to riding
        let tWake = t0 + 2.3
        let actionsWake = autoRide.evaluate(AutoRideSessionController.Input(
            nowUptime: tWake,
            policy: profile.autoRide,
            powerEvidences: step0.powerEvidences,
            currentSpeedKmh: step0.snapshot.speedKmh,
            currentPowerWatts: step0.snapshot.powerWatts,
            displayReachable: false,
            displayWakeEnabled: true
        ))
        XCTAssertEqual(autoRide.phase, .riding)
        XCTAssertTrue(actionsWake.contains(.requestDisplayWake))
        XCTAssertTrue(router.requestDisplayWake(modeID: "standard", reason: .autoRidePowerOn, nowUptime: tWake))
        let woke = await AsyncPoller.waitUntil(timeout: 3.0) { nbSession.displayWakeState.isActive }
        XCTAssertTrue(woke)

        recorder.commitArmedPreBuffer(profile: profile)
        let ctrlOrigin = TelemetryOrigin(domain: .controller, pluginID: LingboControllerDriver.pluginID, displayLabel: "凌博 FOC")
        for sec in 1...130 {
            let u = tWake + Double(sec)
            let lat = 31.2300 + Double(sec) * 0.0001
            let lon = 121.4700 + Double(sec) * 0.0001
            hub.publish(TelemetryObservation(
                origin: ctrlOrigin,
                observedUptime: u,
                speedKmh: 36.0,
                motorRPM: 720,
                busVoltageVolts: 78.2,
                lineCurrentAmps: 18.0,
                powerWatts: 1407.6,
                batteryVoltageVolts: 78.2
            ))
            hub.publish(TelemetryObservation(
                origin: phoneOrigin,
                observedUptime: u,
                speedKmh: 35.5,
                hasGPSFix: true,
                latitudeWGS84: lat,
                longitudeWGS84: lon
            ))
            let s = hub.produceSnapshot(profile: profile, nowUptime: u)
            recorder.recordStep(
                snapshot: s.snapshot,
                profile: profile,
                phase: autoRide.phase,
                allowTripIntegration: true,
                allowGPSRecording: autoRide.shouldAllowGPSFallbackAndTrip(autoRideEnabled: true, demoModeEnabled: false, isCalibrating: false),
                nowUptime: u
            )
        }

        // 4. Motion veto prevents premature power-off while still moving (>= motionVetoSpeedKmh)
        let tVeto = tWake + 131.0
        let offEvidence = [PowerEvidence(origin: TelemetryOrigin(domain: .vehicleHead, pluginID: NinebotTelemetrySession.pluginID, displayLabel: "九号车机"), state: .off, tier: .ignitionSwitched, observedUptime: tVeto)]
        _ = autoRide.evaluate(AutoRideSessionController.Input(
            nowUptime: tVeto,
            policy: profile.autoRide,
            powerEvidences: offEvidence,
            currentSpeedKmh: 25.0,
            currentPowerWatts: 0.0,
            tripDistanceKm: recorder.currentTripDistanceKm,
            tripActiveSeconds: recorder.currentTripActiveSeconds
        ))
        XCTAssertEqual(autoRide.phase, .riding, "Motion veto must hold .riding while moving")

        // 5. Stop moving + power off -> debounce -> powerOffGrace (GPS frozen!) -> archive + 1 notif
        let tGraceStart = tVeto + 2.0
        let off2 = [PowerEvidence(origin: TelemetryOrigin(domain: .vehicleHead, pluginID: NinebotTelemetrySession.pluginID, displayLabel: "九号车机"), state: .off, tier: .ignitionSwitched, observedUptime: tGraceStart)]
        _ = autoRide.evaluate(AutoRideSessionController.Input(
            nowUptime: tGraceStart,
            policy: profile.autoRide,
            powerEvidences: off2,
            currentSpeedKmh: 0.0,
            currentPowerWatts: 0.0,
            tripDistanceKm: recorder.currentTripDistanceKm,
            tripActiveSeconds: recorder.currentTripActiveSeconds
        ))
        _ = autoRide.evaluate(AutoRideSessionController.Input(
            nowUptime: tGraceStart + 1.6,
            policy: profile.autoRide,
            powerEvidences: off2,
            currentSpeedKmh: 0.0,
            currentPowerWatts: 0.0,
            tripDistanceKm: recorder.currentTripDistanceKm,
            tripActiveSeconds: recorder.currentTripActiveSeconds
        ))
        guard case .powerOffGrace = autoRide.phase else {
            return XCTFail("Expected .powerOffGrace, got \(autoRide.phase)")
        }
        XCTAssertFalse(autoRide.shouldAllowGPSFallbackAndTrip(autoRideEnabled: true, demoModeEnabled: false, isCalibrating: false))

        let sampleCountBeforeGrace = recorder.currentSampleCount
        let tArchive = tGraceStart + 12.0
        let archiveActions = autoRide.evaluate(AutoRideSessionController.Input(
            nowUptime: tArchive,
            policy: profile.autoRide,
            powerEvidences: off2,
            currentSpeedKmh: 0.0,
            currentPowerWatts: 0.0,
            tripDistanceKm: recorder.currentTripDistanceKm,
            tripActiveSeconds: recorder.currentTripActiveSeconds,
            archiveNotificationEnabled: prefsStore.archiveNotificationEnabled
        ))
        XCTAssertEqual(autoRide.phase, .idle)
        let notifActions = archiveActions.filter { if case .archiveTrip(notifyUser: true) = $0 { return true }; return false }
        XCTAssertEqual(notifActions.count, 1)

        let archived = recorder.makeArchiveRecord(circumferenceMeters: profile.calibration.circumferenceMeters, profile: profile)
        historyStore.append(archived.record, detail: archived.detail)
        XCTAssertEqual(historyStore.records.count, 1)
        XCTAssertEqual(recorder.currentSampleCount, sampleCountBeforeGrace)

        let learned = RideHistoryStore.computeLearnedWhPerKm(from: historyStore.records, forProfileID: profile.id, fallbackPrior: profile.batteryPack.baseWhPerKm)
        XCTAssertNotNil(learned)

        // Verify logger redacted secrets
        let exportedLog = logger.exportText()
        XCTAssertFalse(exportedLog.contains(cred.pwdHex))
    }

    // MARK: - E2E_T4_02 (F22, F23, F32)

    func test_E2E_T4_02_GarageWalkByAndBikeWashNoFalseRecording() async throws {
        let tempDir = try makeTempDir(prefix: "e2e-t4-02")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let historyStore = RideHistoryStore(baseDirectory: tempDir)
        var autoRide = AutoRideSessionController()
        let recorder = TripRecorder()
        let profile = VehicleProfile.template(name: "Garage Wash Bike", vehiclePluginID: NinebotTelemetrySession.pluginID)
        let nbOrigin = TelemetryOrigin(domain: .vehicleHead, pluginID: NinebotTelemetrySession.pluginID, displayLabel: "九号车机")

        // Phase A: Garage walk-by (standby BLE, unlocked=false -> .ineligible / .off)
        let t0 = 1000.0
        let standbyActions = autoRide.evaluate(AutoRideSessionController.Input(
            nowUptime: t0,
            policy: profile.autoRide,
            powerEvidences: [
                PowerEvidence(origin: nbOrigin, state: .off, tier: .ignitionSwitched, observedUptime: t0, reason: "Standby locked"),
                PowerEvidence(origin: nbOrigin, state: .unknown, tier: .ineligible, observedUptime: t0, reason: "Walk-by RSSI"),
            ],
            currentSpeedKmh: 0.0
        ))
        XCTAssertEqual(autoRide.phase, .idle)
        XCTAssertTrue(standbyActions.isEmpty)

        // Phase B: Stationary bike wash (power on, speed ~0, no motion -> .armed pre-buffer -> power off -> silent discard)
        let tWash = t0 + 10.0
        let a1 = autoRide.evaluate(AutoRideSessionController.Input(
            nowUptime: tWash,
            policy: profile.autoRide,
            powerEvidences: [PowerEvidence(origin: nbOrigin, state: .on, tier: .ignitionSwitched, observedUptime: tWash)],
            currentSpeedKmh: 0.0,
            currentPowerWatts: 10.0
        ))
        XCTAssertEqual(autoRide.phase, .armed)
        XCTAssertTrue(a1.contains(.beginArmedPreBuffer))
        recorder.beginArmedPreBuffer(profile: profile)
        recorder.recordStep(
            snapshot: UnifiedRideSnapshot(uptime: tWash, speedKmh: 0.0, powerWatts: 10.0),
            profile: profile,
            phase: .armed,
            allowTripIntegration: true,
            allowGPSRecording: true,
            nowUptime: tWash
        )

        // Wash ends -> power off while still in .armed
        let tEnd = tWash + 20.0
        let a2 = autoRide.evaluate(AutoRideSessionController.Input(
            nowUptime: tEnd,
            policy: profile.autoRide,
            powerEvidences: [PowerEvidence(origin: nbOrigin, state: .off, tier: .ignitionSwitched, observedUptime: tEnd)],
            currentSpeedKmh: 0.0,
            currentPowerWatts: 0.0
        ))
        XCTAssertEqual(autoRide.phase, .idle)
        XCTAssertTrue(a2.contains(.discardArmedPreBufferSilently))
        XCTAssertFalse(a2.contains(.archiveTrip(notifyUser: true)))
        XCTAssertFalse(a2.contains(.archiveTrip(notifyUser: false)))

        recorder.discardArmedPreBuffer()
        XCTAssertEqual(recorder.armedSampleCount, 0)
        XCTAssertTrue(historyStore.records.isEmpty)
    }

    // MARK: - E2E_T4_03 (F14, F15, F16, F18, F20, F23)

    func test_E2E_T4_03_MidRideBLEDisconnectGPSFallbackAndReconnect() async throws {
        let broker = MockBLERadioBroker()
        let logger = AppLogger()
        let ctrlID = UUID()
        configureLingboMockPeripheral(on: broker, peripheralID: ctrlID)

        let lbConfig = LingboVehicleConfig(adaptivePollingEnabled: true, manualPollIntervalMs: 100)
        let profile = VehicleProfile.template(
            name: "Reconnect Rider",
            controllerPluginID: LingboControllerDriver.pluginID,
            fieldAuthority: FieldAuthorityPolicy(
                speedPriority: [.controller, .vehicleHead, .phoneSensor],
                powerPriority: [.controller, .vehicleHead]
            )
        )

        let frame = SimulatedLingboPeripheralResponder.makeFOCMonitorFrame(rpm: 680, vdc: 73.5, idc: 16.0)
        let responder = SimulatedLingboPeripheralResponder(broker: broker, focFrames: [frame])
        responder.start(pollInterval: 0.005)
        defer { responder.stop() }

        let hub = TelemetryHub()
        let hubBox = LockedBox(hub)
        let driver = LingboControllerDriver(config: lbConfig, circumferenceMeters: profile.calibration.circumferenceMeters)
        let client = GenericControllerClient(
            driver: driver,
            broker: broker,
            logger: logger,
            watchdogTimeoutSeconds: 0.5,
            backoffBaseSeconds: 0.1,
            maxBackoffSeconds: 0.3,
            bindBrokerDiscovery: false
        )
        client.boundPeripheralID = ctrlID
        client.configure(profile: profile)
        client.onObservation = { obs in hubBox.value.publish(obs) }
        client.start()
        defer { client.stop() }

        let connected = await AsyncPoller.waitUntil(timeout: 4.0) {
            let now = ProcessInfo.processInfo.systemUptime
            let snap = hub.produceSnapshot(profile: profile, nowUptime: now)
            return client.state.isConnected && snap.ownership[.speed]?.domain == .controller
        }
        XCTAssertTrue(connected)

        let router = CapabilityRouter()
        let yieldSub = MockDisplayWakePlugin()
        router.register(plugins: [yieldSub])

        let phoneOrigin = TelemetryOrigin(domain: .phoneSensor, pluginID: "platform.location", displayLabel: "手机GPS")
        let recorder = TripRecorder()
        let tStart = ProcessInfo.processInfo.systemUptime
        recorder.beginManualTrip(profile: profile, uptime: tStart)

        let t1 = tStart + 0.5
        hub.publish(TelemetryObservation(origin: phoneOrigin, observedUptime: t1, speedKmh: 30.0, hasGPSFix: true, latitudeWGS84: 31.23, longitudeWGS84: 121.47))
        let out1 = hub.produceSnapshot(profile: profile, nowUptime: t1)
        XCTAssertEqual(out1.ownership[.speed]?.domain, .controller)
        router.notifyFieldOwnership(out1.ownership)
        recorder.recordStep(snapshot: out1.snapshot, profile: profile, phase: .riding, allowTripIntegration: true, allowGPSRecording: true, nowUptime: t1)
        recorder.recordStep(snapshot: out1.snapshot, profile: profile, phase: .riding, allowTripIntegration: true, allowGPSRecording: true, nowUptime: t1 + 1.5)

        // Simulate mid-ride BLE disconnect
        let mockSession = try XCTUnwrap(broker.session(for: .controller))
        XCTAssertTrue(mockSession.simulateUnexpectedDisconnect(reason: "RF link dropped"))

        // Controller observation ages out (> 2.5s) -> FieldArbiter falls back to .phoneSensor GPS speed + notifies FieldYieldSubscriber + live waterfall updates
        let tFallback = t1 + 3.5
        hub.publish(TelemetryObservation(origin: phoneOrigin, observedUptime: tFallback, speedKmh: 29.2, hasGPSFix: true, latitudeWGS84: 31.231, longitudeWGS84: 121.471))
        let outFallback = hub.produceSnapshot(profile: profile, nowUptime: tFallback)
        XCTAssertEqual(outFallback.ownership[.speed]?.domain, .phoneSensor)
        XCTAssertEqual(outFallback.snapshot.speedKmh, 29.2)
        router.notifyFieldOwnership(outFallback.ownership)
        XCTAssertEqual(yieldSub.yieldedOwnershipHistory.last?[.speed]?.domain, .phoneSensor)

        let wfFallback = hub.buildWaterfall(profile: profile, nowUptime: tFallback)
        XCTAssertEqual(wfFallback.rows.first(where: { $0.field == .speed })?.activeDomain, .phoneSensor)

        recorder.recordStep(snapshot: outFallback.snapshot, profile: profile, phase: .riding, allowTripIntegration: true, allowGPSRecording: true, nowUptime: t1 + 2.5)
        recorder.recordStep(snapshot: outFallback.snapshot, profile: profile, phase: .riding, allowTripIntegration: true, allowGPSRecording: true, nowUptime: tFallback)

        // Wait for backoff reconnect and fresh controller frames (note tReconnected must stay ahead of simulated tFallback or use fresh controller observation)
        let framesBeforeReconnect = client.validFrames
        let reconnected = await AsyncPoller.waitUntil(timeout: 5.0, pollInterval: 0.02) {
            guard client.state.isConnected && client.validFrames > framesBeforeReconnect else { return false }
            let now = ProcessInfo.processInfo.systemUptime
            return hub.produceSnapshot(profile: profile, nowUptime: now).ownership[.speed]?.domain == .controller
        }
        XCTAssertTrue(reconnected, "GenericControllerClient should reconnect via backoff after unexpected disconnect")

        let tReconnected = ProcessInfo.processInfo.systemUptime
        let outReconnected = hub.produceSnapshot(profile: profile, nowUptime: tReconnected)
        XCTAssertEqual(outReconnected.ownership[.speed]?.domain, .controller)
        recorder.recordStep(snapshot: outReconnected.snapshot, profile: profile, phase: .riding, allowTripIntegration: true, allowGPSRecording: true, nowUptime: tFallback + 1.0)
        recorder.recordStep(snapshot: outReconnected.snapshot, profile: profile, phase: .riding, allowTripIntegration: true, allowGPSRecording: true, nowUptime: tFallback + 2.5)

        let archived = recorder.makeArchiveRecord(circumferenceMeters: profile.calibration.circumferenceMeters, profile: profile)
        XCTAssertGreaterThan(archived.record.distanceKm, 0.01)
    }

    // MARK: - E2E_T4_04 (F7, F9, F10, F11, F19)

    func test_E2E_T4_04_MultiVehicleFleetDeleteRetainsHistoryAndExports() throws {
        let tempDir = try makeTempDir(prefix: "e2e-t4-04")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let profileStore = ProfileStore(baseDirectory: tempDir)
        let historyStore = RideHistoryStore(baseDirectory: tempDir)
        let secretStore = E2EFaultSecretStore()

        let fleetA = VehicleProfile.template(
            name: "Fleet A 72V NCM",
            vehiclePluginID: NinebotTelemetrySession.pluginID,
            batteryPack: BatteryPackSpec(platform: .v72, chemistry: .ncm, capacityAh: 40.0, baseWhPerKm: 30.0)
        )
        let fleetB = VehicleProfile.template(
            name: "Fleet B 60V LFP",
            vehiclePluginID: NinebotTelemetrySession.pluginID,
            batteryPack: BatteryPackSpec(platform: .v60, chemistry: .lfp, capacityAh: 28.0, baseWhPerKm: 22.0)
        )
        profileStore.add(fleetA, activate: true)
        profileStore.add(fleetB, activate: false)

        try secretStore.saveProfileSecret(Data("SECRET_A".utf8), profileID: fleetA.id, pluginID: NinebotTelemetrySession.pluginID, key: "cred")
        try secretStore.saveProfileSecret(Data("SECRET_B".utf8), profileID: fleetB.id, pluginID: NinebotTelemetrySession.pluginID, key: "cred")

        let rideAId = UUID()
        let startA = Date().addingTimeInterval(-7200)
        let recordA = RideSessionRecord(
            id: rideAId,
            vehicleProfileID: fleetA.id,
            vehicleNameSnapshot: fleetA.name,
            startedAt: startA,
            endedAt: startA.addingTimeInterval(600),
            distanceKm: 6.0,
            durationSec: 600,
            maxSpeedKmh: 55.0,
            avgSpeedKmh: 36.0,
            peakPowerWatts: 2500.0,
            peakRegenWatts: 300.0,
            primaryDomain: .controller,
            hasAuthoritativePowerSource: true,
            netEnergyWh: 204.0,
            avgWhPerKm: 34.0,
            hasGPSRoute: true
        )
        let detailA = RideDetailLog(
            rideId: rideAId,
            samples: [
                RideSamplePoint(elapsedSec: 0, speedKmh: 20, powerWatts: 800, voltageV: 76.0, batteryPercent: 85, whPerKm: 34.0, cumulativeEnergyWh: 0, latitude: 31.2300, longitude: 121.4700, altitudeM: 10),
                RideSamplePoint(elapsedSec: 300, speedKmh: 40, powerWatts: 1600, voltageV: 74.5, batteryPercent: 80, whPerKm: 34.0, cumulativeEnergyWh: 102, latitude: 31.2400, longitude: 121.4800, altitudeM: 12),
            ]
        )
        historyStore.append(recordA, detail: detailA)

        let recordB = RideSessionRecord(
            vehicleProfileID: fleetB.id,
            vehicleNameSnapshot: fleetB.name,
            startedAt: Date().addingTimeInterval(-3600),
            endedAt: Date().addingTimeInterval(-3000),
            distanceKm: 4.5,
            durationSec: 600,
            maxSpeedKmh: 40.0,
            avgSpeedKmh: 27.0,
            peakPowerWatts: 1200.0,
            peakRegenWatts: 100.0,
            primaryDomain: .controller,
            hasAuthoritativePowerSource: true,
            netEnergyWh: 90.0,
            avgWhPerKm: 20.0
        )
        historyStore.append(recordB)

        // Delete Fleet A profile and delete Fleet A Keychain secret only
        profileStore.delete(id: fleetA.id)
        try secretStore.deleteProfileSecret(profileID: fleetA.id, pluginID: NinebotTelemetrySession.pluginID, key: "cred")

        XCTAssertNil(profileStore.profile(for: fleetA.id))
        XCTAssertEqual(profileStore.activeProfileID, fleetB.id)
        XCTAssertEqual(secretStore.loadProfileSecret(profileID: fleetA.id, pluginID: NinebotTelemetrySession.pluginID, key: "cred"), .notConfigured)
        XCTAssertEqual(secretStore.loadProfileSecret(profileID: fleetB.id, pluginID: NinebotTelemetrySession.pluginID, key: "cred"), .loaded(Data("SECRET_B".utf8)))

        // History retains Fleet A record + vehicleNameSnapshot + CSV & GPX exports
        let retainedA = try XCTUnwrap(historyStore.records.first(where: { $0.id == rideAId }))
        XCTAssertEqual(retainedA.vehicleNameSnapshot, "Fleet A 72V NCM")

        let csv = historyStore.exportCSV(records: [retainedA])
        XCTAssertTrue(csv.contains("Fleet A 72V NCM"))

        let loadedDetailA = try XCTUnwrap(historyStore.loadDetail(for: rideAId))
        let gpx = loadedDetailA.exportGPX(startedAt: retainedA.startedAt, name: retainedA.vehicleNameSnapshot)
        XCTAssertTrue(gpx.contains("<gpx"))
        XCTAssertTrue(gpx.contains("<trkpt lat=\"31.230000\" lon=\"121.470000\">"))
        XCTAssertTrue(gpx.contains("Fleet A 72V NCM"))
    }

    // MARK: - E2E_T4_05 (F8, F9, F10, F32)

    func test_E2E_T4_05_LegacyUserUpgradeHistoryAndCredentialMigration() async throws {
        let tempDir = try makeTempDir(prefix: "e2e-t4-05")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let historyStore = RideHistoryStore(baseDirectory: tempDir)
        let secretStore = E2EFaultSecretStore()
        let logger = AppLogger()

        // 1. Import legacy ride history (preserves .gpsIMU high-power record without mutating to .controller)
        let legacyHistoryData = try FixtureLoader.legacyLingboRideHistoryData()
        let broker = MockBLERadioBroker()
        let nbID = UUID()

        // 2. Import legacy NinebotCredential with unknown nus_channel -> authenticates immediately without 0x5C
        let legacyCredStr = try FixtureLoader.loadString(named: "legacy_ninebot_unknown_nus.json")
        let migratedCred = try XCTUnwrap(NinebotCredential.parseJSON(legacyCredStr))
        XCTAssertTrue(migratedCred.isValid)
        XCTAssertNil(migratedCred.nusChannel)

        var nbConfig = NinebotVehicleConfig.preset(.twoWheeler)
        nbConfig.boundPeripheralID = nbID
        var pluginConfigs: [String: Data] = [:]
        if let d = nbConfig.encodedData() { pluginConfigs[NinebotTelemetrySession.pluginID] = d }

        let profile = VehicleProfile.template(
            name: "Upgraded Ninebot",
            vehiclePluginID: NinebotTelemetrySession.pluginID,
            pluginConfigs: pluginConfigs
        )
        let count = try historyStore.importLegacyJSON(data: legacyHistoryData, fallbackVehicleName: profile.name, assignProfileID: profile.id)
        XCTAssertGreaterThanOrEqual(count, 2)

        let gpsHighPower = try XCTUnwrap(historyStore.records.first(where: { $0.primarySourceRaw == "gps_imu" }))
        XCTAssertEqual(gpsHighPower.primaryDomain, .phoneSensor)
        XCTAssertFalse(gpsHighPower.hasAuthoritativePowerSource)
        XCTAssertEqual(gpsHighPower.peakPowerWatts, 950.0)

        try NinebotCredentialStorage.save(migratedCred, profileID: profile.id, secretStore: secretStore)

        configureNinebotMockPeripheral(on: broker, peripheralID: nbID, btName: migratedCred.btName)

        let pwdData = try XCTUnwrap(NinebotHex.decode(migratedCred.pwdHex))
        let authData = try XCTUnwrap(NinebotHex.decode(migratedCred.authParamHex))
        let snData = NinebotHex.decode(migratedCred.snHex) ?? Data(migratedCred.snHex.utf8)

        let responder = SimulatedNinebotVehicleResponder(
            broker: broker,
            btName: migratedCred.btName,
            sn: snData,
            authParam: authData,
            storedPassword: pwdData,
            bleBoardAddr: migratedCred.bleBoardAddr ?? 0x04
        )
        responder.start(pollInterval: 0.005)
        defer { responder.stop() }

        let session = NinebotTelemetrySession(config: nbConfig)
        session.start(profile: profile, broker: broker, secretStore: secretStore, logger: logger)
        defer { session.stop() }

        let authed = await AsyncPoller.waitUntil(timeout: 6.0) { session.isAuthenticated }
        XCTAssertTrue(authed, "Migrated legacy credential with unknown nus_channel should authenticate immediately")
        XCTAssertFalse(responder.receivedCommands.contains(0x5C))
    }
}
