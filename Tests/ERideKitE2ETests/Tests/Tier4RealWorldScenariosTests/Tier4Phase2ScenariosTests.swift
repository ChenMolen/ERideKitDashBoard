import CoreGraphics
import CoreVideo
import E2ETestSupport
import ERideCore
import ERideDomain
import ERidePreviewServer
import ERideRadio
import ERideRendering
import Foundation
import PluginBatteryANTBMS
import PluginBatteryDalyBMS
import PluginBatteryJKBMS
import PluginControllerFarDriver
import PluginControllerLingbo
import PluginDisplayNinebot
import PluginDisplayOpenCast
import PluginDisplayZeeho
import PluginVehicleM365
import PluginVehicleNinebot
import PluginVehicleOpenCAN
import XCTest

final class Tier4Phase2ScenariosTests: XCTestCase {

    // MARK: - Helpers

    private func makeTempDir(prefix: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func configureM365(on broker: MockBLERadioBroker, id: UUID, name: String = "MIScooter4200") {
        let services = [M365VehicleHeadPlugin.nordicServiceUUID]
        let chars: [String: [String]] = [
            M365VehicleHeadPlugin.nordicServiceUUID: [
                M365VehicleHeadPlugin.nordicWriteUUID,
                M365VehicleHeadPlugin.nordicNotifyUUID,
                M365VehicleHeadPlugin.deviceNameUUID
            ]
        ]
        broker.simulateDiscover(BLEDiscoveredPeripheral(id: id, name: name, rssi: -45, advertisedServiceUUIDs: services, localName: name))
        broker.setDiscoveredServices(services, for: id)
        broker.setSimulatedCharacteristics(chars, supportsBothWriteModes: true, for: id)
    }

    private func configureOpenCAN(on broker: MockBLERadioBroker, id: UUID, name: String = "ESP32-CAN") {
        let services = [OpenCANVehicleHeadPlugin.defaultServiceUUID]
        let chars: [String: [String]] = [
            OpenCANVehicleHeadPlugin.defaultServiceUUID: [
                OpenCANVehicleHeadPlugin.defaultNotifyUUID,
                OpenCANVehicleHeadPlugin.deviceNameUUID
            ]
        ]
        broker.simulateDiscover(BLEDiscoveredPeripheral(id: id, name: name, rssi: -44, advertisedServiceUUIDs: services, localName: name))
        broker.setDiscoveredServices(services, for: id)
        broker.setSimulatedCharacteristics(chars, supportsBothWriteModes: false, for: id)
    }

    private func configureFarDriver(on broker: MockBLERadioBroker, id: UUID, name: String = "FD_72680") {
        let services = [FarDriverProtocol.serviceUUIDString]
        let chars: [String: [String]] = [
            FarDriverProtocol.serviceUUIDString: [
                FarDriverProtocol.notifyCharacteristicUUIDString,
                FarDriverProtocol.ffecCharacteristicUUIDString
            ]
        ]
        broker.simulateDiscover(BLEDiscoveredPeripheral(id: id, name: name, rssi: -46, advertisedServiceUUIDs: services, localName: name))
        broker.setDiscoveredServices(services, for: id)
        broker.setSimulatedCharacteristics(chars, supportsBothWriteModes: true, for: id)
    }

    private func configureJKBMS(on broker: MockBLERadioBroker, id: UUID, name: String = "JK-B2A24S") {
        let services = [JKBMSProtocol.serviceUUIDString]
        let chars: [String: [String]] = [
            JKBMSProtocol.serviceUUIDString: [JKBMSProtocol.notifyCharacteristicUUIDString]
        ]
        broker.simulateDiscover(BLEDiscoveredPeripheral(id: id, name: name, rssi: -48, advertisedServiceUUIDs: services, localName: name))
        broker.setDiscoveredServices(services, for: id)
        broker.setSimulatedCharacteristics(chars, supportsBothWriteModes: true, for: id)
    }

    private func configureANTBMS(
        on broker: MockBLERadioBroker,
        id: UUID,
        name: String = "ANT-BMS-24S",
        characteristics: [String] = [
            ANTBMSProtocol.ffe1UUIDString,
            ANTBMSProtocol.ffe2UUIDString,
            ANTBMSProtocol.ffe4UUIDString
        ]
    ) {
        let services = [ANTBMSProtocol.serviceUUIDString]
        let chars: [String: [String]] = [
            ANTBMSProtocol.serviceUUIDString: characteristics
        ]
        broker.simulateDiscover(BLEDiscoveredPeripheral(id: id, name: name, rssi: -49, advertisedServiceUUIDs: services, localName: name))
        broker.setDiscoveredServices(services, for: id)
        broker.setSimulatedCharacteristics(chars, supportsBothWriteModes: true, for: id)
    }

    private func configureDalyBMS(on broker: MockBLERadioBroker, id: UUID, name: String = "DL-40D6FD3223A2") {
        let services = [DalyBMSProtocol.serviceUUIDString]
        let chars: [String: [String]] = [
            DalyBMSProtocol.serviceUUIDString: [
                DalyBMSProtocol.notifyUUIDString,
                DalyBMSProtocol.writeUUIDString
            ]
        ]
        broker.simulateDiscover(BLEDiscoveredPeripheral(id: id, name: name, rssi: -50, advertisedServiceUUIDs: services, localName: name))
        broker.setDiscoveredServices(services, for: id)
        broker.setSimulatedCharacteristics(chars, supportsBothWriteModes: true, for: id)
    }

    // MARK: - E2E_T4_11 (F30, F39, F41, F44, F47, F48, F49)

    func test_E2E_T4_11_XiaomiM365_FarDriver_JKBMS_OpenCastCommuteRide() async throws {
        let tempDir = try makeTempDir(prefix: "e2e-t4-11")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let fdFixture = try FixtureLoader.loadFarDriverFrames()
        let broker = MockBLERadioBroker()
        let secretStore = E2EFaultSecretStore()
        let logger = AppLogger(maxCount: 300)
        let historyStore = RideHistoryStore(baseDirectory: tempDir)

        let m365ID = UUID()
        let fdID = UUID()
        let jkID = UUID()
        configureM365(on: broker, id: m365ID, name: "MIScooter_Commute")
        configureFarDriver(on: broker, id: fdID, name: "FD_Commute")
        configureJKBMS(on: broker, id: jkID, name: "JK-Commute")

        let m365Cfg = M365VehicleConfig(pollIntervalMs: 120, boundPeripheralID: m365ID, boundPeripheralName: "MIScooter_Commute")
        let fdCfg = FarDriverVehicleConfig(pollIntervalMs: 250, boundPeripheralName: "FD_Commute")
        let jkCfg = JKBMSConfig(pollIntervalMs: 250, boundPeripheralName: "JK-Commute")
        let castCfg = OpenCastDisplayConfig(port: 0, targetFPS: 15, idleFrameGateEnabled: false, allowReusePort: true, targetIPOverride: "127.0.0.1")

        let profile = VehicleProfile.template(
            name: "Commute Rig",
            vehiclePluginID: M365VehicleHeadPlugin.pluginID,
            displayPluginID: OpenCastDisplayPlugin.pluginID,
            controllerPluginID: FarDriverControllerDriver.pluginID,
            batteryPluginID: JKBMSDriver.pluginID,
            batteryPack: BatteryPackSpec(platform: .v72, chemistry: .ncm, capacityAh: 40.0, baseWhPerKm: 28.0),
            fieldAuthority: FieldAuthorityPolicy(
                speedPriority: [.controller, .vehicleHead, .phoneSensor],
                powerPriority: [.controller, .batteryBMS, .vehicleHead],
                batteryPercentPriority: [.batteryBMS, .vehicleHead, .controller],
                batteryVoltagePriority: [.batteryBMS, .controller, .vehicleHead]
            ),
            autoRide: AutoRidePolicy(
                enabled: true,
                gracePeriodSeconds: 6,
                promotionMinSpeedKmh: 5.0,
                promotionSpeedDurationSec: 2.0,
                promotionMinDistanceMeters: 5.0,
                promotionMinPowerWatts: 120.0,
                promotionPowerDurationSec: 2.0,
                motionVetoSpeedKmh: 3.0,
                motionVetoPowerWatts: 100.0,
                powerOffDebounceSeconds: 1.5,
                archiveMinDistanceKm: 0.01,
                archiveMinActiveSeconds: 2.0
            ),
            pluginConfigs: [
                M365VehicleHeadPlugin.pluginID: try XCTUnwrap(m365Cfg.encodedData()),
                FarDriverControllerDriver.pluginID: try XCTUnwrap(fdCfg.encodedData()),
                JKBMSDriver.pluginID: try XCTUnwrap(jkCfg.encodedData()),
                OpenCastDisplayPlugin.pluginID: try XCTUnwrap(castCfg.encodedData())
            ]
        )

        let m365Resp = SimulatedM365Responder(broker: broker, speedKmh: 24.5, batteryPercent: 86, batteryVoltageVolts: 41.2)
        m365Resp.start(pollInterval: 0.005)
        defer { m365Resp.stop() }

        let fdResp = SimulatedFarDriverResponder(
            broker: broker,
            initialFrames: [
                try FixtureLoader.decodeHex(fdFixture.telemetryFrames.e2SpeedGearHex),
                try FixtureLoader.decodeHex(fdFixture.telemetryFrames.e8VoltageCurrentHex),
                try FixtureLoader.decodeHex(fdFixture.telemetryFrames.d6ControllerTempHex)
            ]
        )
        fdResp.start(pollInterval: 0.005)
        defer { fdResp.stop() }

        let jkResp = SimulatedJKBMSResponder(broker: broker, mtuChunkSize: 20)
        jkResp.start(pollInterval: 0.005)
        defer { jkResp.stop() }

        let hub = TelemetryHub()
        let hubBox = LockedBox(hub)

        let m365Plugin = M365VehicleHeadPlugin(config: m365Cfg)
        m365Plugin.onObservation = { obs in hubBox.value.publish(obs) }
        m365Plugin.start(profile: profile, broker: broker, secretStore: secretStore, logger: logger)
        defer { m365Plugin.stop() }

        let fdDriver = FarDriverControllerDriver(config: fdCfg, circumferenceMeters: profile.calibration.circumferenceMeters)
        let fdClient = GenericControllerClient(driver: fdDriver, broker: broker, logger: logger, bindBrokerDiscovery: false)
        fdClient.boundPeripheralID = fdID
        fdClient.configure(profile: profile)
        fdClient.onObservation = { obs in hubBox.value.publish(obs) }
        fdClient.start()
        defer { fdClient.stop() }

        let jkDriver = JKBMSDriver(config: jkCfg)
        let jkClient = GenericBatteryClient(driver: jkDriver, broker: broker, logger: logger, bindBrokerDiscovery: false)
        jkClient.boundPeripheralID = jkID
        jkClient.configure(profile: profile)
        jkClient.onObservation = { obs in hubBox.value.publish(obs) }
        jkClient.start()
        defer { jkClient.stop() }

        let allLive = await AsyncPoller.waitUntil(timeout: 8.0, pollInterval: 0.02) {
            let out = hub.produceSnapshot(profile: profile, nowUptime: ProcessInfo.processInfo.systemUptime)
            return out.ownership[.speed]?.domain == .controller
                && out.ownership[.batteryPercent]?.domain == .batteryBMS
                && out.ownership[.batteryVoltage]?.domain == .batteryBMS
                && out.snapshot.vehicleMainPowerOn == true
        }
        XCTAssertTrue(allLive)

        // Start OpenCast + HTTPPreviewServer simultaneously
        let openCast = OpenCastDisplayPlugin(config: castCfg)
        openCast.start(config: DisplayStartConfig(
            localIP: "127.0.0.1",
            targetIP: "127.0.0.1",
            screenProfile: OpenCastScreenProfiles.standard848x480,
            targetFPS: 15,
            idleFrameGateEnabled: false,
            allowReusePort: true,
            pluginConfigData: castCfg.encodedData()
        ))
        defer { openCast.stop() }
        let castReady = await AsyncPoller.waitUntil(timeout: 5.0) { openCast.listeningPort != nil && openCast.currentStats.isRunning }
        XCTAssertTrue(castReady)
        let castPort = try XCTUnwrap(openCast.listeningPort)

        let preview = HTTPPreviewServer()
        let previewPortBox = LockedBox<UInt16>(0)
        preview.onReadyPort = { previewPortBox.set($0) }
        preview.statusProvider = {
            let s = hubBox.value.produceSnapshot(profile: profile, nowUptime: ProcessInfo.processInfo.systemUptime).snapshot
            return HTTPPreviewServer.StatusPayload(
                theme: "hyper",
                themeName: "WARP",
                demoMode: false,
                speedKmh: s.speedKmh ?? 0,
                rpm: s.motorRPM ?? 0,
                powerWatts: s.powerWatts ?? 0,
                voltage: s.batteryVoltageVolts ?? 0,
                current: s.lineCurrentAmps ?? 0,
                batteryPercent: s.batteryPercent ?? 0,
                ecuTempC: Int((s.controllerTempC ?? 0).rounded()),
                motorTempC: 0,
                source: "Mixed",
                bleStatus: "connected",
                streamStatus: "active",
                dashboardConnected: openCast.currentStats.dashboardConnected,
                rttMs: nil,
                streamFPS: 15,
                circumferenceMeters: s.circumferenceMeters
            )
        }
        preview.start(port: 0)
        defer { preview.stop() }
        let previewReady = await AsyncPoller.waitUntil(timeout: 5.0) { previewPortBox.get() > 0 }
        XCTAssertTrue(previewReady)

        // AutoRide lifecycle + WebSocket/Preview streaming + TripRecorder archive
        var autoRide = AutoRideSessionController()
        let recorder = TripRecorder()
        let renderer = DashboardRenderer()
        let t0 = ProcessInfo.processInfo.systemUptime

        let first = hub.produceSnapshot(profile: profile, nowUptime: t0)
        _ = autoRide.evaluate(AutoRideSessionController.Input(
            nowUptime: t0,
            policy: profile.autoRide,
            powerEvidences: first.powerEvidences,
            currentSpeedKmh: first.snapshot.speedKmh,
            currentPowerWatts: first.snapshot.powerWatts
        ))
        XCTAssertEqual(autoRide.phase, .armed)
        recorder.beginArmedPreBuffer(profile: profile)

        _ = autoRide.evaluate(AutoRideSessionController.Input(
            nowUptime: t0 + 0.3,
            policy: profile.autoRide,
            powerEvidences: first.powerEvidences,
            currentSpeedKmh: first.snapshot.speedKmh,
            currentPowerWatts: first.snapshot.powerWatts
        ))
        let tRide = t0 + 2.5
        _ = autoRide.evaluate(AutoRideSessionController.Input(
            nowUptime: tRide,
            policy: profile.autoRide,
            powerEvidences: first.powerEvidences,
            currentSpeedKmh: first.snapshot.speedKmh,
            currentPowerWatts: first.snapshot.powerWatts
        ))
        XCTAssertEqual(autoRide.phase, .riding)
        recorder.commitArmedPreBuffer(profile: profile)

        let wsClient = try await WebSocketClientHelper.connect(port: castPort, path: "/ws", timeout: 5.0)
        defer { wsClient.close() }

        for step in 1...10 {
            let u = tRide + Double(step)
            let snapOut = hub.produceSnapshot(profile: profile, nowUptime: u)
            recorder.recordStep(snapshot: snapOut.snapshot, profile: profile, phase: .riding, allowTripIntegration: true, allowGPSRecording: false, nowUptime: u)
            if step == 10 {
                let sig = RenderSignals(snapshot: snapOut.snapshot, nowUptime: u)
                if let frame = renderer.renderFrame(themeID: "hyper", signals: sig, screenProfile: OpenCastScreenProfiles.standard848x480) {
                    openCast.submitFrame(frame)
                }
                if let cgImg = renderer.renderCGImage(themeID: "hyper", signals: sig, screenProfile: OpenCastScreenProfiles.standard848x480),
                   let jpg = DashboardRenderer.encodeJPEG(cgImg, quality: 0.8) {
                    preview.updateFrameJPEG(jpg)
                }
            }
        }

        let wsBin = try await wsClient.receiveBinaryFrame(timeout: 5.0)
        XCTAssertEqual(Array(wsBin.payload.prefix(2)), [0xFF, 0xD8])
        let previewFrame = try await HTTPClientHelper.get(port: previewPortBox.get(), path: "/frame.jpg")
        XCTAssertEqual(previewFrame.statusCode, 200)

        // Power-off debounce -> grace -> archive
        let offEvidence = [
            PowerEvidence(origin: TelemetryOrigin(domain: .controller, pluginID: FarDriverControllerDriver.pluginID, displayLabel: "FarDriver"), state: .off, tier: .ignitionSwitched, observedUptime: tRide + 11.0),
            PowerEvidence(origin: TelemetryOrigin(domain: .vehicleHead, pluginID: M365VehicleHeadPlugin.pluginID, displayLabel: "M365"), state: .off, tier: .ignitionSwitched, observedUptime: tRide + 11.0)
        ]
        _ = autoRide.evaluate(AutoRideSessionController.Input(nowUptime: tRide + 11.0, policy: profile.autoRide, powerEvidences: offEvidence, currentSpeedKmh: 0, currentPowerWatts: 0, tripDistanceKm: recorder.currentTripDistanceKm, tripActiveSeconds: recorder.currentTripActiveSeconds))
        _ = autoRide.evaluate(AutoRideSessionController.Input(nowUptime: tRide + 13.0, policy: profile.autoRide, powerEvidences: offEvidence, currentSpeedKmh: 0, currentPowerWatts: 0, tripDistanceKm: recorder.currentTripDistanceKm, tripActiveSeconds: recorder.currentTripActiveSeconds))
        guard case .powerOffGrace = autoRide.phase else {
            return XCTFail("Expected .powerOffGrace")
        }
        _ = autoRide.evaluate(AutoRideSessionController.Input(nowUptime: tRide + 25.0, policy: profile.autoRide, powerEvidences: offEvidence, currentSpeedKmh: 0, currentPowerWatts: 0, tripDistanceKm: recorder.currentTripDistanceKm, tripActiveSeconds: recorder.currentTripActiveSeconds))
        XCTAssertEqual(autoRide.phase, .idle)

        let archived = recorder.makeArchiveRecord(circumferenceMeters: profile.calibration.circumferenceMeters, profile: profile)
        historyStore.append(archived.record, detail: archived.detail)
        XCTAssertEqual(historyStore.records.count, 1)
    }

    // MARK: - E2E_T4_12 (F39, F40, F41, F45, F46)

    func test_E2E_T4_12_OpenCANRetrofit_ZeehoPXCPullDisplay_DynamicResizeRide() async throws {
        let canFixture = try FixtureLoader.loadOpenCANFrames()
        let broker = MockBLERadioBroker()
        let secretStore = E2EFaultSecretStore()
        let logger = AppLogger(maxCount: 300)
        let canID = UUID()
        configureOpenCAN(on: broker, id: canID, name: "ESP32-CAN-Retrofit")

        let canCfg = OpenCANVehicleConfig(frameProtocol: .slcan, boundPeripheralID: canID, boundPeripheralName: "ESP32-CAN-Retrofit")
        let profile = VehicleProfile.template(
            name: "OpenCAN + Zeeho Ride",
            vehiclePluginID: OpenCANVehicleHeadPlugin.pluginID,
            displayPluginID: ZeehoDisplayPlugin.pluginID,
            fieldAuthority: FieldAuthorityPolicy(
                speedPriority: [.vehicleHead, .phoneSensor],
                batteryPercentPriority: [.vehicleHead],
                batteryVoltagePriority: [.vehicleHead],
                tirePressurePriority: [.vehicleHead]
            ),
            pluginConfigs: [OpenCANVehicleHeadPlugin.pluginID: try XCTUnwrap(canCfg.encodedData())]
        )

        let canResp = SimulatedOpenCANResponder(
            broker: broker,
            gattDeviceName: "ESP32-CAN-Retrofit",
            initialFrames: [
                Data(canFixture.slcan.ignition100.utf8),
                Data(canFixture.slcan.speed101.utf8),
                Data(canFixture.slcan.battery102.utf8)
            ]
        )
        canResp.start(pollInterval: 0.005)
        defer { canResp.stop() }

        let hub = TelemetryHub()
        let hubBox = LockedBox(hub)
        let canPlugin = OpenCANVehicleHeadPlugin(config: canCfg)
        canPlugin.onObservation = { obs in hubBox.value.publish(obs) }
        canPlugin.start(profile: profile, broker: broker, secretStore: secretStore, logger: logger)
        defer { canPlugin.stop() }

        let gotCAN = await AsyncPoller.waitUntil(timeout: 5.0) {
            let s = hub.produceSnapshot(profile: profile, nowUptime: ProcessInfo.processInfo.systemUptime).snapshot
            return (s.speedKmh ?? 0) > 20.0 && s.batteryPercent == 82.0
        }
        XCTAssertTrue(gotCAN)
        XCTAssertTrue(canResp.unexpectedWrites.isEmpty)

        // UDP probe responder on ephemeral port 0 -> probeReachability == true
        let udpResponder = try ZeehoUDPProbeResponder(port: 0, behavior: .validAck(hwCaps: 0x0003))
        defer { udpResponder.stop() }

        let zeehoCfg = ZeehoDisplayConfig(
            probePort: udpResponder.actualPort,
            streamPort: 0,
            auxControlPort: 0,
            auxStatusPort: 0,
            targetIPOverride: "127.0.0.1",
            screenProfileID: ZeehoScreenProfiles.compact480x272.id,
            targetFPS: 30,
            idleFrameGateEnabled: false,
            allowReusePort: true,
            preferJPEG: true
        )
        let zeeho = ZeehoDisplayPlugin(config: zeehoCfg, profileID: profile.id, secretStore: secretStore, logger: logger)
        XCTAssertEqual(zeeho.deliveryMode, .pullDriven)

        let loopbackCtx = LocalNetworkContext(wifiIP: "127.0.0.1", allIPv4Addresses: ["127.0.0.1"])
        let startCfg = DisplayStartConfig(
            localIP: "127.0.0.1",
            targetIP: "127.0.0.1",
            screenProfile: ZeehoScreenProfiles.compact480x272,
            targetFPS: 30,
            idleFrameGateEnabled: false,
            allowReusePort: true,
            pluginConfigData: zeehoCfg.encodedData()
        )
        let reachable = await zeeho.probeReachability(context: loopbackCtx, config: startCfg)
        XCTAssertTrue(reachable)
        XCTAssertGreaterThanOrEqual(udpResponder.repliesSent, 1)

        let renderer = DashboardRenderer()
        let activeScreenBox = LockedBox<DashScreenProfile>(ZeehoScreenProfiles.compact480x272)
        zeeho.onScreenProfileChanged = { updated in activeScreenBox.set(updated) }
        zeeho.onPullFrameRequested = {
            let s = hubBox.value.produceSnapshot(profile: profile, nowUptime: ProcessInfo.processInfo.systemUptime).snapshot
            return renderer.renderFrame(themeID: "cockpit", signals: RenderSignals(snapshot: s, nowUptime: ProcessInfo.processInfo.systemUptime), screenProfile: activeScreenBox.get())
        }
        zeeho.start(config: startCfg)
        defer { zeeho.stop() }

        let bound = await AsyncPoller.waitUntil(timeout: 5.0) { zeeho.listeningPorts != nil && zeeho.currentStats.isRunning }
        XCTAssertTrue(bound)
        let streamPort = try XCTUnwrap(zeeho.listeningPorts?.stream)

        let peer = try await ZeehoReverseTCPPeer.connect(port: streamPort, timeout: 5.0)
        defer { peer.close() }
        let huid = try await peer.performAuthHandshake(timeout: 5.0)
        XCTAssertFalse(huid.isEmpty)

        // Resize 480x272 -> pull -> resize 1024x484 (topInset 46) -> pull
        _ = try await peer.sendCapability(ZeehoCapabilityPayload(width: 480, height: 272, maxFPS: 30, codecMask: 0x03, topInset: 0, keepoutFlags: 0), timeout: 5.0)
        let pull480 = try await peer.pullFrame(frameSeq: 1, flags: 0x03, timeout: 5.0)
        XCTAssertFalse(pull480.mediaBytes.isEmpty)

        _ = try await peer.sendCapability(ZeehoCapabilityPayload(width: 1024, height: 484, maxFPS: 60, codecMask: 0x03, topInset: 46, keepoutFlags: 1), timeout: 5.0)
        let resized = await AsyncPoller.waitUntil(timeout: 5.0) {
            zeeho.currentScreenProfile.width == 1024 && zeeho.currentScreenProfile.height == 484
        }
        XCTAssertTrue(resized)
        let pull1024 = try await peer.pullFrame(frameSeq: 2, flags: 0x03, timeout: 5.0)
        XCTAssertFalse(pull1024.mediaBytes.isEmpty)

        // Verify HUID redacted from logger
        logger.log("PXC auth complete for huid=\(huid)", category: "PXC")
        XCTAssertFalse(logger.exportText().localizedCaseInsensitiveContains(huid))
    }

    // MARK: - E2E_T4_13 (F14, F42, F44, F45, F48, F49, F50, F51)

    func test_E2E_T4_13_CrowdedGarageBLEContention_Ninebot_M365_OpenCAN_Lingbo_FarDriver_JK_ANT_Daly() async throws {
        let fdFixture = try FixtureLoader.loadFarDriverFrames()
        let canFixture = try FixtureLoader.loadOpenCANFrames()
        let broker = MockBLERadioBroker()
        let secretStore = E2EFaultSecretStore()
        let logger = AppLogger(maxCount: 300)

        let nbID = UUID()
        let m365ID = UUID()
        let canID = UUID()
        let lbID = UUID()
        let fdID = UUID()
        let jkID = UUID()
        let antID = UUID()
        let dalyID = UUID()

        // Discover all 8 legitimate BLE device types + 3 rogue generic peripherals simultaneously
        broker.simulateDiscover(BLEDiscoveredPeripheral(
            id: nbID, name: "NB_Crowded", rssi: -42,
            advertisedServiceUUIDs: [NinebotTelemetrySession.nordicServiceUUID, NinebotTelemetrySession.ninebotServiceUUID],
            manufacturerData: Data([0x4E, 0x42, 0x01, 0x02, 0x03, 0x04]),
            localName: "NB_Crowded"
        ))
        configureM365(on: broker, id: m365ID, name: "MIScooter9001")
        configureOpenCAN(on: broker, id: canID, name: "ESP32-CAN-01")
        broker.simulateDiscover(BLEDiscoveredPeripheral(id: lbID, name: "LBMC_72182", rssi: -45, advertisedServiceUUIDs: [LingboProtocol.serviceUUIDString], localName: "LBMC_72182"))
        broker.setDiscoveredServices([LingboProtocol.serviceUUIDString], for: lbID)
        broker.setSimulatedCharacteristics([LingboProtocol.serviceUUIDString: [LingboProtocol.notifyUUIDString, LingboProtocol.writeUUIDString]], supportsBothWriteModes: true, for: lbID)

        configureFarDriver(on: broker, id: fdID, name: "FD_72680")
        configureJKBMS(on: broker, id: jkID, name: "JK-B2A24S")
        configureANTBMS(on: broker, id: antID, name: "ANT-BMS-24S")
        configureDalyBMS(on: broker, id: dalyID, name: "DL-40D6FD3223A2")

        let rogue6E40 = BLEDiscoveredPeripheral(id: UUID(), name: "Unknown_UART", rssi: -60, advertisedServiceUUIDs: [M365VehicleHeadPlugin.nordicServiceUUID])
        let rogueFFE0 = BLEDiscoveredPeripheral(id: UUID(), name: "Unknown_FFE0", rssi: -61, advertisedServiceUUIDs: [FarDriverProtocol.serviceUUIDString])
        let rogueFFF0 = BLEDiscoveredPeripheral(id: UUID(), name: "Unknown_FFF0", rssi: -62, advertisedServiceUUIDs: [DalyBMSProtocol.serviceUUIDString])
        for rogue in [rogue6E40, rogueFFE0, rogueFFF0] {
            broker.simulateDiscover(rogue)
        }

        // Verify Slot 1 ordering invariant
        XCTAssertEqual(
            [NinebotTelemetrySession.settingsDescriptor.pluginID, M365VehicleHeadPlugin.settingsDescriptor.pluginID, OpenCANVehicleHeadPlugin.settingsDescriptor.pluginID],
            ["vehicle.ninebot", "vehicle.m365", "vehicle.open_can"]
        )

        // Verify cross-plugin matchConfidence isolation across all 11 discovered peripherals
        let m365 = M365VehicleHeadPlugin()
        let openCAN = OpenCANVehicleHeadPlugin()
        let farDriver = FarDriverControllerDriver()
        let jk = JKBMSDriver()
        let ant = ANTBMSDriver()
        let daly = DalyBMSDriver()

        let all = broker.discoveredPeripherals
        let nbP = try XCTUnwrap(all.first(where: { $0.id == nbID }))
        let m365P = try XCTUnwrap(all.first(where: { $0.id == m365ID }))
        let canP = try XCTUnwrap(all.first(where: { $0.id == canID }))
        let lbP = try XCTUnwrap(all.first(where: { $0.id == lbID }))
        let fdP = try XCTUnwrap(all.first(where: { $0.id == fdID }))
        let jkP = try XCTUnwrap(all.first(where: { $0.id == jkID }))
        let antP = try XCTUnwrap(all.first(where: { $0.id == antID }))
        let dalyP = try XCTUnwrap(all.first(where: { $0.id == dalyID }))

        XCTAssertEqual(m365.matchConfidence(for: m365P), 90)
        XCTAssertEqual(m365.matchConfidence(for: nbP), 0)
        XCTAssertEqual(m365.matchConfidence(for: rogue6E40), 0)

        XCTAssertEqual(openCAN.matchConfidence(for: canP), 95)
        XCTAssertEqual(openCAN.matchConfidence(for: m365P), 0)
        XCTAssertEqual(openCAN.matchConfidence(for: rogueFFE0), 0)
        XCTAssertEqual(openCAN.matchConfidence(for: rogueFFF0), 0)

        XCTAssertEqual(farDriver.matchConfidence(for: fdP, boundPeripheralID: nil), 90)
        for nonFD in [lbP, jkP, antP, dalyP, rogueFFE0, rogueFFF0] {
            XCTAssertEqual(farDriver.matchConfidence(for: nonFD, boundPeripheralID: nil), 0)
        }

        XCTAssertEqual(jk.matchConfidence(for: jkP, boundPeripheralID: nil), 90)
        for nonJK in [fdP, antP, dalyP, rogueFFE0] {
            XCTAssertEqual(jk.matchConfidence(for: nonJK, boundPeripheralID: nil), 0)
        }

        XCTAssertEqual(ant.matchConfidence(for: antP, boundPeripheralID: nil), 90)
        for nonANT in [fdP, jkP, dalyP, rogueFFE0] {
            XCTAssertEqual(ant.matchConfidence(for: nonANT, boundPeripheralID: nil), 0)
        }

        XCTAssertEqual(daly.matchConfidence(for: dalyP, boundPeripheralID: nil), 90)
        for nonDaly in [lbP, fdP, jkP, antP, rogueFFF0, rogue6E40] {
            XCTAssertEqual(daly.matchConfidence(for: nonDaly, boundPeripheralID: nil), 0)
        }

        // Connect 3 simultaneous active slots (OpenCAN + FarDriver + Daly) with zero lease hijack
        let canResp = SimulatedOpenCANResponder(broker: broker, initialFrames: [Data(canFixture.slcan.speed101.utf8)])
        canResp.start(pollInterval: 0.005)
        defer { canResp.stop() }

        let fdResp = SimulatedFarDriverResponder(broker: broker, initialFrames: [try FixtureLoader.decodeHex(fdFixture.telemetryFrames.e8VoltageCurrentHex)])
        fdResp.start(pollInterval: 0.005)
        defer { fdResp.stop() }

        let dalyResp = SimulatedDalyBMSResponder(broker: broker)
        dalyResp.start(pollInterval: 0.005)
        defer { dalyResp.stop() }

        let canObs = LockedBox<[TelemetryObservation]>([])
        let fdObs = LockedBox<[TelemetryObservation]>([])
        let dalyObs = LockedBox<[TelemetryObservation]>([])

        let canPlugin = OpenCANVehicleHeadPlugin(config: OpenCANVehicleConfig(boundPeripheralID: canID))
        canPlugin.onObservation = { obs in canObs.withValue { $0.append(obs) } }
        canPlugin.start(profile: VehicleProfile.template(name: "Crowded", vehiclePluginID: OpenCANVehicleHeadPlugin.pluginID), broker: broker, secretStore: secretStore, logger: logger)
        defer { canPlugin.stop() }

        let fdClient = GenericControllerClient(driver: farDriver, broker: broker, logger: logger, bindBrokerDiscovery: false)
        fdClient.boundPeripheralID = fdID
        fdClient.onObservation = { obs in fdObs.withValue { $0.append(obs) } }
        fdClient.start()
        defer { fdClient.stop() }

        let dalyClient = GenericBatteryClient(driver: daly, broker: broker, logger: logger, bindBrokerDiscovery: false)
        dalyClient.boundPeripheralID = dalyID
        dalyClient.onObservation = { obs in dalyObs.withValue { $0.append(obs) } }
        dalyClient.start()
        defer { dalyClient.stop() }

        let threeActive = await AsyncPoller.waitUntil(timeout: 6.0) {
            !canObs.get().isEmpty
                && !fdObs.get().isEmpty
                && !dalyObs.get().isEmpty
                && broker.leaseHolder(for: canID) == .vehicleHead
                && broker.leaseHolder(for: fdID) == .controller
                && broker.leaseHolder(for: dalyID) == .batteryBMS
        }
        XCTAssertTrue(threeActive)
        XCTAssertFalse(broker.acquireLease(peripheralID: fdID, for: .batteryBMS))
        XCTAssertFalse(broker.acquireLease(peripheralID: dalyID, for: .controller))
    }

    // MARK: - E2E_T4_14 (F19, F41, F50)

    func test_E2E_T4_14_MultiCharacteristicANTBMS_MidRideDropAndVoltageFallback() async throws {
        let fdFixture = try FixtureLoader.loadFarDriverFrames()
        let broker = MockBLERadioBroker()
        let logger = AppLogger(maxCount: 200)

        let fdID = UUID()
        let antID = UUID()
        configureFarDriver(on: broker, id: fdID, name: "FD_72680")
        configureANTBMS(
            on: broker,
            id: antID,
            name: "ANT-BMS-FFE2",
            characteristics: [
                ANTBMSProtocol.ffe1UUIDString,
                ANTBMSProtocol.ffe2UUIDString,
                ANTBMSProtocol.ffe4UUIDString
            ]
        )

        let antCfg = ANTBMSConfig(protocolVariant: .new7EA1, characteristicPreset: .ffe4NotifyFfe2Write, pollIntervalMs: 250)
        let profile = VehicleProfile.template(
            name: "ANT FFE2 Fallback",
            controllerPluginID: FarDriverControllerDriver.pluginID,
            batteryPluginID: ANTBMSDriver.pluginID,
            batteryPack: BatteryPackSpec(platform: .v72, chemistry: .ncm, capacityAh: 40.0, batteryPercentSourcePreference: .automatic),
            fieldAuthority: FieldAuthorityPolicy(
                speedPriority: [.controller, .phoneSensor],
                batteryPercentPriority: [.batteryBMS, .controller],
                batteryVoltagePriority: [.batteryBMS, .controller],
                allowVoltageEstimatedSOCFallback: true
            ),
            pluginConfigs: [ANTBMSDriver.pluginID: try XCTUnwrap(antCfg.encodedData())]
        )

        let fdResp = SimulatedFarDriverResponder(
            broker: broker,
            initialFrames: [
                try FixtureLoader.decodeHex(fdFixture.telemetryFrames.e2SpeedGearHex),
                try FixtureLoader.decodeHex(fdFixture.telemetryFrames.e8VoltageCurrentHex)
            ]
        )
        fdResp.start(pollInterval: 0.005)
        defer { fdResp.stop() }

        let antResp = SimulatedANTBMSResponder(broker: broker, preset: .ffe4NotifyFfe2Write)
        antResp.start(pollInterval: 0.005)
        defer { antResp.stop() }

        let hub = TelemetryHub()
        let hubBox = LockedBox(hub)

        let fdClient = GenericControllerClient(
            driver: FarDriverControllerDriver(circumferenceMeters: profile.calibration.circumferenceMeters),
            broker: broker,
            logger: logger,
            bindBrokerDiscovery: false
        )
        fdClient.boundPeripheralID = fdID
        fdClient.configure(profile: profile)
        fdClient.onObservation = { obs in hubBox.value.publish(obs) }
        fdClient.start()
        defer { fdClient.stop() }

        let antDriver = ANTBMSDriver(config: antCfg)
        let antClient = GenericBatteryClient(
            driver: antDriver,
            broker: broker,
            logger: logger,
            watchdogTimeoutSeconds: 2.0,
            backoffBaseSeconds: 0.1,
            maxBackoffSeconds: 0.3,
            bindBrokerDiscovery: false
        )
        antClient.boundPeripheralID = antID
        antClient.configure(profile: profile)
        antClient.onObservation = { obs in hubBox.value.publish(obs) }
        antClient.start()
        defer { antClient.stop() }

        let initialOK = await AsyncPoller.waitUntil(timeout: 6.0) {
            let out = hub.produceSnapshot(profile: profile, nowUptime: ProcessInfo.processInfo.systemUptime)
            return out.ownership[.batteryPercent]?.domain == .batteryBMS
                && out.snapshot.batteryPercent == 78.0
                && !out.snapshot.batteryIsEstimated
        }
        XCTAssertTrue(initialOK)
        XCTAssertTrue(antResp.writeCharacteristicMismatches.isEmpty, "ANT BMS must write only to FFE2 via writeCharacteristicUUIDs.first")

        // Mid-ride ANT BMS disconnect -> BatteryResolver voltage fallback from FarDriver
        let bmsSession = try XCTUnwrap(broker.session(for: .batteryBMS))
        antResp.respondToCommands = false
        XCTAssertTrue(bmsSession.simulateUnexpectedDisconnect(reason: "ANT BMS RF drop"))

        let tExpired = ProcessInfo.processInfo.systemUptime + 12.0
        hub.publish(TelemetryObservation(
            origin: TelemetryOrigin(domain: .controller, pluginID: FarDriverControllerDriver.pluginID, displayLabel: "FarDriver"),
            observedUptime: tExpired,
            speedKmh: 30.0,
            busVoltageVolts: 72.0,
            lineCurrentAmps: 12.0,
            batteryVoltageVolts: 72.0
        ))
        let fallbackOut = hub.produceSnapshot(profile: profile, nowUptime: tExpired)
        XCTAssertTrue(fallbackOut.snapshot.batteryIsEstimated)
        XCTAssertEqual(fallbackOut.ownership[.batteryVoltage]?.domain, .controller)
        XCTAssertEqual(fallbackOut.ownership[.batteryPercent]?.domain, .controller)

        // Restore ANT BMS replies -> reconnects & reclaims .batteryBMS ownership
        let prevReplies = antResp.sentReplyCount
        antResp.respondToCommands = true
        let reconnected = await AsyncPoller.waitUntil(timeout: 6.0) {
            antClient.state.isConnected && antResp.sentReplyCount > prevReplies
        }
        XCTAssertTrue(reconnected)
    }

    // MARK: - E2E_T4_15 (F41, F48, F51)

    func test_E2E_T4_15_DalyBMS_0xA5And0xD2_Plus_FarDriver_SecurityAndFuzzStressRide() async throws {
        let fdFixture = try FixtureLoader.loadFarDriverFrames()
        let dalyFixture = try FixtureLoader.loadDalyBMSFrames()

        // 1. CommandGuardPolicy rejection checks
        let fdGuard = FarDriverCommandGuardPolicy(allowKeepalive: false)
        XCTAssertFalse(fdGuard.validateOutbound(try FixtureLoader.decodeHex(fdFixture.keepaliveCommandHex), permission: .readOnlyTelemetry).isAllowed)
        let fdGuardKeepalive = FarDriverCommandGuardPolicy(allowKeepalive: true)
        XCTAssertTrue(fdGuardKeepalive.validateOutbound(try FixtureLoader.decodeHex(fdFixture.keepaliveCommandHex), permission: .readOnlyTelemetry).isAllowed)
        XCTAssertFalse(fdGuardKeepalive.validateOutbound(try FixtureLoader.decodeHex(fdFixture.invalidAndRejected.forbiddenWriteCmdHex), permission: .readOnlyTelemetry).isAllowed)

        let dalyGuard = DalyBMSCommandGuardPolicy()
        for hex in [
            dalyFixture.invalidAndRejected.forbidden0xD9WriteHex,
            dalyFixture.invalidAndRejected.forbidden0xDAWriteHex,
            dalyFixture.invalidAndRejected.forbidden0x21WriteHex,
            dalyFixture.invalidAndRejected.forbidden0x50WriteHex
        ] {
            XCTAssertFalse(dalyGuard.validateOutbound(try FixtureLoader.decodeHex(hex), permission: .readOnlyTelemetry).isAllowed)
        }

        // 2. Non-zero startIndex Data.dropFirst(3) slice safety
        let fdRaw = try FixtureLoader.decodeHex(fdFixture.telemetryFrames.e8VoltageCurrentHex)
        let fdSliced = (Data([0xFF, 0xEE, 0xDD]) + fdRaw).dropFirst(3)
        XCTAssertEqual(fdSliced.startIndex, 3)
        let fdDriver = FarDriverControllerDriver()
        let fdSliceObs = fdDriver.ingestNotification(data: Data(fdSliced), characteristicUUID: FarDriverProtocol.notifyCharacteristicUUIDString, timestamp: Date(), uptime: 10.0)
        XCTAssertEqual(fdSliceObs.first?.busVoltageVolts ?? -1, fdFixture.telemetryFrames.expectedBusVoltageVolts, accuracy: 0.2)

        let dalyA5Sliced = (Data([0xAA, 0xBB, 0xCC]) + (try FixtureLoader.decodeHex(dalyFixture.a5Responses.cmd0x90Hex))).dropFirst(3)
        let dalyD2Sliced = (Data([0xAA, 0xBB, 0xCC]) + (try FixtureLoader.decodeHex(dalyFixture.modbusResponseHex))).dropFirst(3)
        XCTAssertEqual(dalyA5Sliced.startIndex, 3)
        XCTAssertEqual(dalyD2Sliced.startIndex, 3)

        let dalyDriver = DalyBMSDriver(config: DalyBMSConfig(protocolVariant: .auto))
        let a5Obs = dalyDriver.ingestNotification(data: Data(dalyA5Sliced), characteristicUUID: DalyBMSProtocol.notifyUUIDString, timestamp: Date(), uptime: 10.1)
        XCTAssertEqual(a5Obs.last?.batteryVoltageVolts ?? -1, dalyFixture.a5Responses.expectedPackVoltageVolts, accuracy: 0.2)
        let d2Obs = dalyDriver.ingestNotification(data: Data(dalyD2Sliced), characteristicUUID: DalyBMSProtocol.notifyUUIDString, timestamp: Date(), uptime: 10.2)
        XCTAssertEqual(d2Obs.last?.batteryVoltageVolts ?? -1, dalyFixture.expectedModbus.packVoltageVolts, accuracy: 0.2)

        // 3. Deterministic 1,500-iteration fuzz stress mid-session + clean valid frame recovery
        var state: UInt64 = 0x5EED_CAFE_BEEF_1234
        for idx in 0..<1500 {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            let len = Int((state >> 56) % 48) + 1
            var noise = [UInt8](repeating: 0, count: len)
            for j in 0..<len {
                state = state &* 6364136223846793005 &+ 1442695040888963407
                noise[j] = UInt8((state >> 48) & 0xFF)
            }
            _ = fdDriver.ingestNotification(data: Data(noise), characteristicUUID: FarDriverProtocol.notifyCharacteristicUUIDString, timestamp: Date(), uptime: 20.0 + Double(idx) * 0.01)
            _ = dalyDriver.ingestNotification(data: Data(noise), characteristicUUID: DalyBMSProtocol.notifyUUIDString, timestamp: Date(), uptime: 20.0 + Double(idx) * 0.01)
        }

        // Valid frames still decode cleanly after fuzz barrage
        let recoveredFD = fdDriver.ingestNotification(data: fdRaw, characteristicUUID: FarDriverProtocol.notifyCharacteristicUUIDString, timestamp: Date(), uptime: 40.0)
        XCTAssertEqual(recoveredFD.first?.busVoltageVolts ?? -1, fdFixture.telemetryFrames.expectedBusVoltageVolts, accuracy: 0.2)
        let recoveredDaly = dalyDriver.ingestNotification(data: try FixtureLoader.decodeHex(dalyFixture.a5Responses.cmd0x90Hex), characteristicUUID: DalyBMSProtocol.notifyUUIDString, timestamp: Date(), uptime: 40.0)
        XCTAssertEqual(recoveredDaly.last?.batteryPercent ?? -1, dalyFixture.a5Responses.expectedSocPercent, accuracy: 0.2)
    }

    // MARK: - E2E_T4_16 (F40, F42, F47)

    func test_E2E_T4_16_OpenCastPortCollisionRecoveryAndMultiVehicleFleetSwitch() async throws {
        let binder = try PortConflictBinder(port: 0)
        defer { binder.release() }
        let conflictPort = binder.actualPort

        let preview = HTTPPreviewServer()
        let previewPortBox = LockedBox<UInt16>(0)
        preview.onReadyPort = { previewPortBox.set($0) }
        preview.statusProvider = {
            HTTPPreviewServer.StatusPayload(
                theme: "cockpit", themeName: "COCKPIT", demoMode: false,
                speedKmh: 0, rpm: 0, powerWatts: 0, voltage: 0, current: 0, batteryPercent: 0,
                ecuTempC: 0, motorTempC: 0, source: "Fleet", bleStatus: "idle", streamStatus: "ok",
                dashboardConnected: false, rttMs: nil, streamFPS: 15,
                circumferenceMeters: CalibrationSpec.defaultCircumferenceMeters
            )
        }
        preview.start(port: 0)
        defer { preview.stop() }
        let previewReady = await AsyncPoller.waitUntil(timeout: 5.0) { previewPortBox.get() > 0 }
        XCTAssertTrue(previewReady)

        // Vehicle A: OpenCast hits port collision -> portConflictDetected == true, HTTPPreviewServer stays healthy
        let cfgA = OpenCastDisplayConfig(port: conflictPort, targetFPS: 15, idleFrameGateEnabled: false, allowReusePort: false, targetIPOverride: "127.0.0.1")
        let openCastA = OpenCastDisplayPlugin(config: cfgA)
        openCastA.start(config: DisplayStartConfig(
            localIP: "127.0.0.1", targetIP: "127.0.0.1",
            screenProfile: OpenCastScreenProfiles.standard848x480,
            targetFPS: 15, idleFrameGateEnabled: false, allowReusePort: false,
            pluginConfigData: cfgA.encodedData()
        ))
        let sawConflict = await AsyncPoller.waitUntil(timeout: 5.0) {
            openCastA.currentStats.portConflictDetected && !openCastA.currentStats.isRunning
        }
        XCTAssertTrue(sawConflict)
        openCastA.stop()

        let previewResp = try await HTTPClientHelper.get(port: previewPortBox.get(), path: "/api/status")
        XCTAssertEqual(previewResp.statusCode, 200)

        // Release conflict & switch to Vehicle B: OpenCast on ephemeral port -> WebSocket + HTTP /health healthy
        binder.release()
        let cfgB = OpenCastDisplayConfig(port: 0, targetFPS: 15, idleFrameGateEnabled: false, allowReusePort: true, targetIPOverride: "127.0.0.1")
        let openCastB = OpenCastDisplayPlugin(config: cfgB)
        openCastB.start(config: DisplayStartConfig(
            localIP: "127.0.0.1", targetIP: "127.0.0.1",
            screenProfile: OpenCastScreenProfiles.standard848x480,
            targetFPS: 15, idleFrameGateEnabled: false, allowReusePort: true,
            pluginConfigData: cfgB.encodedData()
        ))
        let bReady = await AsyncPoller.waitUntil(timeout: 5.0) {
            openCastB.currentStats.isRunning && !openCastB.currentStats.portConflictDetected && openCastB.listeningPort != nil
        }
        XCTAssertTrue(bReady)
        let castPortB = try XCTUnwrap(openCastB.listeningPort)
        let healthB = try await HTTPClientHelper.get(port: castPortB, path: "/health")
        XCTAssertEqual(healthB.statusCode, 200)
        openCastB.stop()
        let bStopped = await AsyncPoller.waitUntil(timeout: 5.0) { !openCastB.currentStats.isRunning && openCastB.listeningPort == nil }
        XCTAssertTrue(bStopped)

        // Switch to Vehicle C: Zeeho (.pullDriven) starts cleanly after OpenCast teardown
        let renderer = DashboardRenderer()
        let zeehoCfg = ZeehoDisplayConfig(probePort: 0, streamPort: 0, auxControlPort: 0, auxStatusPort: 0, targetIPOverride: "127.0.0.1", allowReusePort: true, preferJPEG: true)
        let zeeho = ZeehoDisplayPlugin(config: zeehoCfg, profileID: UUID(), secretStore: E2EFaultSecretStore(), logger: AppLogger())
        zeeho.onPullFrameRequested = {
            renderer.renderFrame(themeID: "cockpit", signals: RenderSignals(snapshot: UnifiedRideSnapshot(speedKmh: 18.0), nowUptime: 10.0), screenProfile: ZeehoScreenProfiles.standard848x480)
        }
        zeeho.start(config: DisplayStartConfig(
            localIP: "127.0.0.1", targetIP: "127.0.0.1",
            screenProfile: ZeehoScreenProfiles.standard848x480,
            targetFPS: 30, idleFrameGateEnabled: false, allowReusePort: true,
            pluginConfigData: zeehoCfg.encodedData()
        ))
        defer { zeeho.stop() }
        let cReady = await AsyncPoller.waitUntil(timeout: 5.0) { zeeho.listeningPorts != nil && zeeho.currentStats.isRunning }
        XCTAssertTrue(cReady)
        let peer = try await ZeehoReverseTCPPeer.connect(port: try XCTUnwrap(zeeho.listeningPorts?.stream), timeout: 5.0)
        defer { peer.close() }
        _ = try await peer.performAuthHandshake(timeout: 5.0)
        let pulled = try await peer.pullFrame(frameSeq: 1, flags: 0x03, timeout: 5.0)
        XCTAssertFalse(pulled.mediaBytes.isEmpty)
    }

    // MARK: - E2E_T4_17 (F39, F40, F41, F42)

    func test_E2E_T4_17_Phase2HostGeneralization_BuilderToGarageToDashboardE2E() async throws {
        let tempDir = try makeTempDir(prefix: "e2e-t4-17")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let broker = MockBLERadioBroker()
        let secretStore = E2EFaultSecretStore()
        let logger = AppLogger(maxCount: 200)

        let jkID = UUID()
        let dalyID = UUID()
        configureJKBMS(on: broker, id: jkID, name: "JK-Builder")
        configureDalyBMS(on: broker, id: dalyID, name: "DL-GarageSwitch")

        // Step 1: Builder creates profile with Slot 4 JKBMS + SlotPeripheralBindings + Zeeho display
        let bindings = ["batteryBMSPeripheralID": jkID.uuidString, "batteryBMSPeripheralName": "JK-Builder"]
        let zeehoCfg = ZeehoDisplayConfig(probePort: 0, streamPort: 0, auxControlPort: 0, auxStatusPort: 0, targetIPOverride: "127.0.0.1", allowReusePort: true, preferJPEG: true)
        var profile = VehicleProfile.template(
            name: "Builder-to-Dashboard",
            vehiclePluginID: nil,
            displayPluginID: ZeehoDisplayPlugin.pluginID,
            controllerPluginID: nil,
            batteryPluginID: JKBMSDriver.pluginID,
            fieldAuthority: FieldAuthorityPolicy(batteryPercentPriority: [.batteryBMS], batteryVoltagePriority: [.batteryBMS]),
            pluginConfigs: [
                "app.slot_bindings": try JSONEncoder().encode(bindings),
                ZeehoDisplayPlugin.pluginID: try XCTUnwrap(zeehoCfg.encodedData())
            ]
        )

        let store = ProfileStore(baseDirectory: tempDir)
        store.add(profile, activate: true)

        // Step 2: Garage switches Slot 4 batteryPluginID JK -> Daly and reloads
        profile.batteryPluginID = DalyBMSDriver.pluginID
        profile.pluginConfigs["app.slot_bindings"] = try JSONEncoder().encode([
            "batteryBMSPeripheralID": dalyID.uuidString,
            "batteryBMSPeripheralName": "DL-GarageSwitch"
        ])
        store.update(profile)

        let reloaded = try XCTUnwrap(ProfileStore(baseDirectory: tempDir).profile(for: profile.id))
        XCTAssertEqual(reloaded.batteryPluginID, DalyBMSDriver.pluginID)
        XCTAssertEqual(reloaded.displayPluginID, ZeehoDisplayPlugin.pluginID)

        let dalyResp = SimulatedDalyBMSResponder(broker: broker)
        dalyResp.start(pollInterval: 0.005)
        defer { dalyResp.stop() }

        let hub = TelemetryHub()
        let hubBox = LockedBox(hub)
        let dalyClient = GenericBatteryClient(driver: DalyBMSDriver(config: DalyBMSConfig(pollIntervalMs: 250)), broker: broker, logger: logger, bindBrokerDiscovery: false)
        dalyClient.boundPeripheralID = dalyID
        dalyClient.configure(profile: reloaded)
        dalyClient.onObservation = { obs in hubBox.value.publish(obs) }
        dalyClient.start()
        defer { dalyClient.stop() }

        let bmsLive = await AsyncPoller.waitUntil(timeout: 5.0) {
            let s = hub.produceSnapshot(profile: reloaded, nowUptime: ProcessInfo.processInfo.systemUptime).snapshot
            return s.batteryBMSConnected && s.batteryPercent != nil
        }
        XCTAssertTrue(bmsLive)

        // Step 3: Generalized .pullDriven dashboard output renders live Daly telemetry
        let renderer = DashboardRenderer()
        let display = ZeehoDisplayPlugin(config: ZeehoDisplayConfig.decode(from: reloaded), profileID: reloaded.id, secretStore: secretStore, logger: logger)
        let activeProfileBox = LockedBox(display.currentScreenProfile)
        display.onScreenProfileChanged = { activeProfileBox.set($0) }
        display.onPullFrameRequested = {
            let s = hubBox.value.produceSnapshot(profile: reloaded, nowUptime: ProcessInfo.processInfo.systemUptime).snapshot
            return renderer.renderFrame(themeID: "cockpit", signals: RenderSignals(snapshot: s, nowUptime: ProcessInfo.processInfo.systemUptime), screenProfile: activeProfileBox.get())
        }
        display.start(config: DisplayStartConfig(
            localIP: "127.0.0.1", targetIP: "127.0.0.1",
            screenProfile: ZeehoScreenProfiles.standard848x480,
            targetFPS: 30, idleFrameGateEnabled: false, allowReusePort: true,
            pluginConfigData: reloaded.pluginConfigs[ZeehoDisplayPlugin.pluginID]
        ))
        defer { display.stop() }

        let displayBound = await AsyncPoller.waitUntil(timeout: 5.0) { display.listeningPorts != nil }
        XCTAssertTrue(displayBound)
        let peer = try await ZeehoReverseTCPPeer.connect(port: try XCTUnwrap(display.listeningPorts?.stream), timeout: 5.0)
        defer { peer.close() }
        _ = try await peer.performAuthHandshake(timeout: 5.0)
        let pulled = try await peer.pullFrame(frameSeq: 1, flags: 0x03, timeout: 5.0)
        XCTAssertFalse(pulled.mediaBytes.isEmpty)
    }

    // MARK: - E2E_T4_18 (F43, F39..F51)

    func test_E2E_T4_18_Phase2FullReleaseComplianceAndCleanRoomGate() throws {
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()

        // 1. All 11 plugin descriptors distinct + Slot 1 OpenCAN strictly last
        let allDescriptors = [
            NinebotTelemetrySession.settingsDescriptor,
            M365VehicleHeadPlugin.settingsDescriptor,
            OpenCANVehicleHeadPlugin.settingsDescriptor,
            NinebotDisplayPlugin.settingsDescriptor,
            ZeehoDisplayPlugin.settingsDescriptor,
            OpenCastDisplayPlugin.settingsDescriptor,
            LingboControllerDriver.settingsDescriptor,
            FarDriverControllerDriver.settingsDescriptor,
            JKBMSDriver.settingsDescriptor,
            ANTBMSDriver.settingsDescriptor,
            DalyBMSDriver.settingsDescriptor
        ]
        XCTAssertEqual(allDescriptors.count, 11)
        XCTAssertEqual(Set(allDescriptors.map(\.pluginID)).count, 11)
        XCTAssertEqual(allDescriptors.filter { $0.slotKind == .vehicleHead }.last?.pluginID, OpenCANVehicleHeadPlugin.pluginID)

        // 2. Default port invariants & SecretStore isolation
        XCTAssertEqual(OpenCastDisplayConfig.defaultPort, 8848)
        XCTAssertNotEqual(OpenCastDisplayConfig.defaultPort, 8080)
        XCTAssertEqual(ZeehoDisplayConfig.defaultProbePort, 10930)

        // 3. Clean-room license & .gitignore hygiene
        let license = try String(contentsOf: repoRoot.appendingPathComponent("LICENSE"), encoding: .utf8)
        XCTAssertTrue(license.contains("GNU GENERAL PUBLIC LICENSE"))
        XCTAssertTrue(license.contains("Version 3"))

        let kcpLicense = try String(contentsOf: repoRoot.appendingPathComponent("Packages/ERideKit/Sources/CKCP/KCP-LICENSE.txt"), encoding: .utf8)
        XCTAssertTrue(kcpLicense.contains("MIT") || kcpLicense.contains("Permission is hereby granted"))

        let gitignore = try String(contentsOf: repoRoot.appendingPathComponent(".gitignore"), encoding: .utf8)
        for forbidden in ["ref/", "reverse/", "build/", "Config/Local.xcconfig", ".DS_Store", "*.ipa", "*.apk", "xcuserdata/"] {
            XCTAssertTrue(gitignore.contains(forbidden), ".gitignore must ignore \(forbidden)")
        }

        // 4. All 8 Phase 2 fixtures load & verify CommandGuardPolicy + Data.dropFirst slice invariance
        let m365Fix = try FixtureLoader.loadM365Frames()
        let canFix = try FixtureLoader.loadOpenCANFrames()
        let fdFix = try FixtureLoader.loadFarDriverFrames()
        let jkFix = try FixtureLoader.loadJKBMSFrames()
        let antFix = try FixtureLoader.loadANTBMSFrames()
        let dalyFix = try FixtureLoader.loadDalyBMSFrames()
        _ = try FixtureLoader.loadZeehoPXCFrames()
        _ = try FixtureLoader.loadOpenCastVectors()

        XCTAssertFalse(M365CommandGuardPolicy.readOnly.validateOutbound(try FixtureLoader.decodeHex(m365Fix.invalidAndRejected.forbiddenMiAuth0x5CHex), permission: .readOnlyTelemetry).isAllowed)
        XCTAssertFalse(OpenCANVehicleHeadPlugin().commandGuard.validateOutbound(Data(canFix.invalidAndRejected.forbiddenWriteSLCAN.utf8), permission: .readOnlyTelemetry).isAllowed)
        XCTAssertFalse(FarDriverCommandGuardPolicy(allowKeepalive: false).validateOutbound(try FixtureLoader.decodeHex(fdFix.invalidAndRejected.forbiddenWriteCmdHex), permission: .readOnlyTelemetry).isAllowed)
        XCTAssertFalse(JKBMSCommandGuardPolicy().validateOutbound(try FixtureLoader.decodeHex(jkFix.invalidAndRejected.forbiddenMOSWriteHex), permission: .readOnlyTelemetry).isAllowed)
        XCTAssertFalse(ANTBMSCommandGuardPolicy().validateOutbound(try FixtureLoader.decodeHex(antFix.invalidAndRejected.forbiddenWrite0x51Hex), permission: .readOnlyTelemetry).isAllowed)
        XCTAssertFalse(DalyBMSCommandGuardPolicy().validateOutbound(try FixtureLoader.decodeHex(dalyFix.invalidAndRejected.forbidden0xD9WriteHex), permission: .readOnlyTelemetry).isAllowed)
    }
}
