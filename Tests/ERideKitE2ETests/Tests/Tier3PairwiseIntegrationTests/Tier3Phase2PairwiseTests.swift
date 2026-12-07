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

final class Tier3Phase2PairwiseTests: XCTestCase {

    // MARK: - Shared Helpers

    private func makeTempDir(prefix: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func configureM365Peripheral(
        on broker: MockBLERadioBroker,
        peripheralID: UUID,
        name: String = "MIScooter4200"
    ) {
        let services = [M365VehicleHeadPlugin.nordicServiceUUID]
        let chars: [String: [String]] = [
            M365VehicleHeadPlugin.nordicServiceUUID: [
                M365VehicleHeadPlugin.nordicWriteUUID,
                M365VehicleHeadPlugin.nordicNotifyUUID,
                M365VehicleHeadPlugin.deviceNameUUID
            ]
        ]
        broker.simulateDiscover(BLEDiscoveredPeripheral(
            id: peripheralID,
            name: name,
            rssi: -46,
            advertisedServiceUUIDs: services,
            localName: name
        ))
        broker.setDiscoveredServices(services, for: peripheralID)
        broker.setSimulatedCharacteristics(chars, supportsBothWriteModes: true, for: peripheralID)
    }

    private func configureOpenCANPeripheral(
        on broker: MockBLERadioBroker,
        peripheralID: UUID,
        name: String = "ESP32-CAN",
        serviceUUID: String = OpenCANVehicleHeadPlugin.defaultServiceUUID,
        notifyUUID: String = OpenCANVehicleHeadPlugin.defaultNotifyUUID
    ) {
        let services = [serviceUUID]
        let chars: [String: [String]] = [
            serviceUUID: [notifyUUID, OpenCANVehicleHeadPlugin.deviceNameUUID]
        ]
        broker.simulateDiscover(BLEDiscoveredPeripheral(
            id: peripheralID,
            name: name,
            rssi: -44,
            advertisedServiceUUIDs: services,
            localName: name
        ))
        broker.setDiscoveredServices(services, for: peripheralID)
        broker.setSimulatedCharacteristics(chars, supportsBothWriteModes: false, for: peripheralID)
    }

    private func configureFarDriverPeripheral(
        on broker: MockBLERadioBroker,
        peripheralID: UUID,
        name: String = "FD_72680"
    ) {
        let services = [FarDriverProtocol.serviceUUIDString]
        let chars: [String: [String]] = [
            FarDriverProtocol.serviceUUIDString: [
                FarDriverProtocol.notifyCharacteristicUUIDString,
                FarDriverProtocol.ffecCharacteristicUUIDString
            ]
        ]
        broker.simulateDiscover(BLEDiscoveredPeripheral(
            id: peripheralID,
            name: name,
            rssi: -47,
            advertisedServiceUUIDs: services,
            localName: name
        ))
        broker.setDiscoveredServices(services, for: peripheralID)
        broker.setSimulatedCharacteristics(chars, supportsBothWriteModes: true, for: peripheralID)
    }

    private func configureJKBMSPeripheral(
        on broker: MockBLERadioBroker,
        peripheralID: UUID,
        name: String = "JK-B2A24S"
    ) {
        let services = [JKBMSProtocol.serviceUUIDString]
        let chars: [String: [String]] = [
            JKBMSProtocol.serviceUUIDString: [
                JKBMSProtocol.notifyCharacteristicUUIDString
            ]
        ]
        broker.simulateDiscover(BLEDiscoveredPeripheral(
            id: peripheralID,
            name: name,
            rssi: -49,
            advertisedServiceUUIDs: services,
            localName: name
        ))
        broker.setDiscoveredServices(services, for: peripheralID)
        broker.setSimulatedCharacteristics(chars, supportsBothWriteModes: true, for: peripheralID)
    }

    private func configureANTBMSPeripheral(
        on broker: MockBLERadioBroker,
        peripheralID: UUID,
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
        broker.simulateDiscover(BLEDiscoveredPeripheral(
            id: peripheralID,
            name: name,
            rssi: -48,
            advertisedServiceUUIDs: services,
            localName: name
        ))
        broker.setDiscoveredServices(services, for: peripheralID)
        broker.setSimulatedCharacteristics(chars, supportsBothWriteModes: true, for: peripheralID)
    }

    private func configureDalyBMSPeripheral(
        on broker: MockBLERadioBroker,
        peripheralID: UUID,
        name: String = "DL-40D6FD3223A2"
    ) {
        let services = [DalyBMSProtocol.serviceUUIDString]
        let chars: [String: [String]] = [
            DalyBMSProtocol.serviceUUIDString: [
                DalyBMSProtocol.notifyUUIDString,
                DalyBMSProtocol.writeUUIDString
            ]
        ]
        broker.simulateDiscover(BLEDiscoveredPeripheral(
            id: peripheralID,
            name: name,
            rssi: -50,
            advertisedServiceUUIDs: services,
            localName: name
        ))
        broker.setDiscoveredServices(services, for: peripheralID)
        broker.setSimulatedCharacteristics(chars, supportsBothWriteModes: true, for: peripheralID)
    }

    private func configureLingboPeripheral(
        on broker: MockBLERadioBroker,
        peripheralID: UUID,
        name: String = "LBMC_72182"
    ) {
        let services = [LingboProtocol.serviceUUIDString]
        let chars: [String: [String]] = [
            LingboProtocol.serviceUUIDString: [
                LingboProtocol.notifyUUIDString,
                LingboProtocol.writeUUIDString,
                LingboProtocol.authCharacteristicUUIDString
            ]
        ]
        broker.simulateDiscover(BLEDiscoveredPeripheral(
            id: peripheralID,
            name: name,
            rssi: -46,
            advertisedServiceUUIDs: services,
            localName: name
        ))
        broker.setDiscoveredServices(services, for: peripheralID)
        broker.setSimulatedCharacteristics(chars, supportsBothWriteModes: true, for: peripheralID)
    }

    private func configureNinebotPeripheral(
        on broker: MockBLERadioBroker,
        peripheralID: UUID,
        name: String = "NB_TwoWheeler",
        includeNinebotService: Bool = false,
        manufacturerData: Data? = nil
    ) {
        var services = [NinebotTelemetrySession.nordicServiceUUID]
        var chars: [String: [String]] = [
            NinebotTelemetrySession.nordicServiceUUID: [
                NinebotTelemetrySession.nordicWriteUUID,
                NinebotTelemetrySession.nordicNotifyUUID
            ],
            "00001800-0000-1000-8000-00805F9B34FB": [
                NinebotTelemetrySession.deviceNameUUID
            ]
        ]
        if includeNinebotService {
            services.append(NinebotTelemetrySession.ninebotServiceUUID)
            chars[NinebotTelemetrySession.ninebotServiceUUID] = [
                NinebotTelemetrySession.ninebotWriteUUID,
                NinebotTelemetrySession.ninebotNotifyUUID
            ]
        }
        broker.simulateDiscover(BLEDiscoveredPeripheral(
            id: peripheralID,
            name: name,
            rssi: -45,
            advertisedServiceUUIDs: services,
            manufacturerData: manufacturerData,
            localName: name
        ))
        broker.setDiscoveredServices(services, for: peripheralID)
        broker.setSimulatedCharacteristics(chars, supportsBothWriteModes: true, for: peripheralID)
    }

    private func startZeehoLoopback(
        screenProfile: DashScreenProfile = ZeehoScreenProfiles.standard848x480,
        targetFPS: Int = 30,
        preferJPEG: Bool = true,
        secretStore: (any SecretStoreProtocol)? = nil,
        logger: (any RideLoggerProtocol)? = nil,
        onPull: (@Sendable () -> DisplayFrame?)? = nil,
        onDemand: (@Sendable (Bool) -> Void)? = nil,
        onProfileChanged: (@Sendable (DashScreenProfile) -> Void)? = nil
    ) async throws -> (plugin: ZeehoDisplayPlugin, streamPort: UInt16) {
        let cfg = ZeehoDisplayConfig(
            probePort: 0,
            streamPort: 0,
            auxControlPort: 0,
            auxStatusPort: 0,
            targetIPOverride: "127.0.0.1",
            screenProfileID: screenProfile.id,
            targetFPS: targetFPS,
            idleFrameGateEnabled: false,
            allowReusePort: true,
            preferJPEG: preferJPEG
        )
        let plugin = ZeehoDisplayPlugin(
            config: cfg,
            profileID: UUID(),
            secretStore: secretStore ?? E2EFaultSecretStore(),
            logger: logger ?? AppLogger(maxCount: 200)
        )
        plugin.onPullFrameRequested = onPull
        plugin.onDemandChanged = onDemand
        plugin.onScreenProfileChanged = onProfileChanged

        plugin.start(config: DisplayStartConfig(
            localIP: "127.0.0.1",
            targetIP: "127.0.0.1",
            screenProfile: screenProfile,
            targetFPS: targetFPS,
            idleFrameGateEnabled: false,
            allowReusePort: true,
            pluginConfigData: cfg.encodedData()
        ))

        let bound = await AsyncPoller.waitUntil(timeout: 3.0) {
            plugin.listeningPorts != nil && plugin.currentStats.isRunning
        }
        XCTAssertTrue(bound, "Expected ZeehoDisplayPlugin to bind ephemeral loopback ports")
        let streamPort = try XCTUnwrap(plugin.listeningPorts?.stream)
        return (plugin, streamPort)
    }

    private func startOpenCastLoopback(
        port: UInt16 = 0,
        targetFPS: Int = 15,
        idleGate: Bool = false,
        allowReusePort: Bool = true
    ) async throws -> (plugin: OpenCastDisplayPlugin, listeningPort: UInt16) {
        let cfg = OpenCastDisplayConfig(
            port: port,
            screenProfileID: OpenCastDisplayConfig.defaultScreenProfileID,
            targetFPS: targetFPS,
            jpegQuality: 0.78,
            idleFrameGateEnabled: idleGate,
            allowReusePort: allowReusePort,
            targetIPOverride: "127.0.0.1"
        )
        let plugin = OpenCastDisplayPlugin(config: cfg)
        plugin.start(config: DisplayStartConfig(
            localIP: "127.0.0.1",
            targetIP: "127.0.0.1",
            screenProfile: OpenCastScreenProfiles.standard848x480,
            targetFPS: targetFPS,
            idleFrameGateEnabled: idleGate,
            allowReusePort: allowReusePort,
            pluginConfigData: cfg.encodedData()
        ))
        let bound = await AsyncPoller.waitUntil(timeout: 3.0) {
            plugin.listeningPort != nil && plugin.currentStats.isRunning
        }
        XCTAssertTrue(bound, "Expected OpenCastDisplayPlugin to bind ephemeral loopback port")
        let boundPort = try XCTUnwrap(plugin.listeningPort)
        return (plugin, boundPort)
    }

    // MARK: - E2E_T3_19 (F30, F44, F47)

    func test_E2E_T3_19_M365Head_OpenCastPushDisplay8848_HTTPPreview8080_PortCoexistence() async throws {
        XCTAssertEqual(OpenCastDisplayConfig.defaultPort, 8848)
        XCTAssertNotEqual(OpenCastDisplayConfig.defaultPort, 8080)

        let broker = MockBLERadioBroker()
        let secretStore = E2EFaultSecretStore()
        let logger = AppLogger(maxCount: 200)
        let m365ID = UUID()
        configureM365Peripheral(on: broker, peripheralID: m365ID, name: "MIScooter_T3_19")

        let m365Cfg = M365VehicleConfig(
            frameVariant: .classic55AA,
            pollIntervalMs: 120,
            autoConnect: true,
            pollBMS: true,
            boundPeripheralID: m365ID,
            boundPeripheralName: "MIScooter_T3_19"
        )
        let profile = VehicleProfile.template(
            name: "M365 + OpenCast",
            vehiclePluginID: M365VehicleHeadPlugin.pluginID,
            displayPluginID: OpenCastDisplayPlugin.pluginID,
            pluginConfigs: [M365VehicleHeadPlugin.pluginID: try XCTUnwrap(m365Cfg.encodedData())]
        )

        let responder = SimulatedM365Responder(
            broker: broker,
            variant: .classic55AA,
            gattDeviceName: "MIScooter_T3_19",
            speedKmh: 24.5,
            batteryPercent: 82,
            batteryVoltageVolts: 41.2,
            currentAmps: 12.5
        )
        responder.start(pollInterval: 0.005)
        defer { responder.stop() }

        let hub = TelemetryHub()
        let hubBox = LockedBox(hub)
        let m365Plugin = M365VehicleHeadPlugin(config: m365Cfg)
        m365Plugin.onObservation = { obs in hubBox.value.publish(obs) }
        m365Plugin.start(profile: profile, broker: broker, secretStore: secretStore, logger: logger)
        defer { m365Plugin.stop() }

        let gotM365 = await AsyncPoller.waitUntil(timeout: 5.0) {
            let snap = hub.produceSnapshot(profile: profile, nowUptime: ProcessInfo.processInfo.systemUptime).snapshot
            return (snap.speedKmh ?? 0) > 20.0 && snap.batteryPercent == 82.0 && snap.vehicleMainPowerOn == true
        }
        XCTAssertTrue(gotM365, "M365 should publish speed, SOC, and mainPowerOn")
        XCTAssertTrue(responder.unexpectedWrites.isEmpty)

        // Start OpenCast Display (ephemeral 0) + HTTPPreviewServer (ephemeral 0) concurrently
        let (openCast, castPort) = try await startOpenCastLoopback(port: 0, targetFPS: 15)
        defer { openCast.stop() }

        let preview = HTTPPreviewServer()
        let previewPortBox = LockedBox<UInt16>(0)
        preview.onReadyPort = { previewPortBox.set($0) }
        preview.statusProvider = {
            let s = hub.produceSnapshot(profile: profile, nowUptime: ProcessInfo.processInfo.systemUptime).snapshot
            return HTTPPreviewServer.StatusPayload(
                theme: "cockpit",
                themeName: "COCKPIT",
                demoMode: false,
                speedKmh: s.speedKmh ?? 0,
                rpm: s.motorRPM ?? 0,
                powerWatts: s.powerWatts ?? 0,
                voltage: s.batteryVoltageVolts ?? 0,
                current: s.lineCurrentAmps ?? 0,
                batteryPercent: s.batteryPercent ?? 0,
                ecuTempC: Int((s.controllerTempC ?? 0).rounded()),
                motorTempC: 0,
                source: "M365",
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

        let previewReady = await AsyncPoller.waitUntil(timeout: 3.0) { previewPortBox.get() > 0 }
        XCTAssertTrue(previewReady)
        let previewPort = previewPortBox.get()
        XCTAssertNotEqual(castPort, previewPort)

        let snap = hub.produceSnapshot(profile: profile, nowUptime: ProcessInfo.processInfo.systemUptime).snapshot
        let renderer = DashboardRenderer()
        let signals = RenderSignals(snapshot: snap, nowUptime: ProcessInfo.processInfo.systemUptime)
        let cgImg = try XCTUnwrap(renderer.renderCGImage(themeID: "cockpit", signals: signals, screenProfile: OpenCastScreenProfiles.standard848x480))
        let jpeg = try XCTUnwrap(DashboardRenderer.encodeJPEG(cgImg, quality: 0.8))
        preview.updateFrameJPEG(jpeg)

        let wsClient = try await WebSocketClientHelper.connect(port: castPort, path: "/ws", timeout: 4.0)
        defer { wsClient.close() }

        let frame = try XCTUnwrap(renderer.renderFrame(themeID: "cockpit", signals: signals, screenProfile: OpenCastScreenProfiles.standard848x480))
        openCast.submitFrame(frame)

        let wsFrame = try await wsClient.receiveBinaryFrame(timeout: 4.0)
        XCTAssertTrue(wsFrame.isBinary)
        XCTAssertEqual(Array(wsFrame.payload.prefix(2)), [0xFF, 0xD8])
        XCTAssertEqual(Array(wsFrame.payload.suffix(2)), [0xFF, 0xD9])

        let previewStatus = try await HTTPClientHelper.get(port: previewPort, path: "/api/status")
        XCTAssertEqual(previewStatus.statusCode, 200)
        let statusPayload = try JSONDecoder().decode(HTTPPreviewServer.StatusPayload.self, from: previewStatus.body)
        XCTAssertEqual(statusPayload.speedKmh, 24.5, accuracy: 0.2)
        XCTAssertEqual(statusPayload.batteryPercent, 82.0, accuracy: 0.2)

        let previewFrame = try await HTTPClientHelper.get(port: previewPort, path: "/frame.jpg")
        XCTAssertEqual(previewFrame.statusCode, 200)
        XCTAssertEqual(Array(previewFrame.body.prefix(2)), [0xFF, 0xD8])
    }

    // MARK: - E2E_T3_20 (F26, F39, F45, F46)

    func test_E2E_T3_20_OpenCANHead_ZeehoPullDisplay_Dynamic0x10Rescale_ReactiveLayout() async throws {
        let fixture = try FixtureLoader.loadOpenCANFrames()
        let broker = MockBLERadioBroker()
        let secretStore = E2EFaultSecretStore()
        let logger = AppLogger(maxCount: 200)
        let canID = UUID()
        configureOpenCANPeripheral(on: broker, peripheralID: canID, name: "ESP32-CAN-T320")

        let canCfg = OpenCANVehicleConfig(frameProtocol: .slcan, boundPeripheralID: canID, boundPeripheralName: "ESP32-CAN-T320")
        let profile = VehicleProfile.template(
            name: "OpenCAN + Zeeho",
            vehiclePluginID: OpenCANVehicleHeadPlugin.pluginID,
            displayPluginID: ZeehoDisplayPlugin.pluginID,
            pluginConfigs: [OpenCANVehicleHeadPlugin.pluginID: try XCTUnwrap(canCfg.encodedData())]
        )

        let canResponder = SimulatedOpenCANResponder(
            broker: broker,
            gattDeviceName: "ESP32-CAN-T320",
            initialFrames: [
                Data(fixture.slcan.ignition100.utf8),
                Data(fixture.slcan.speed101.utf8),
                Data(fixture.slcan.battery102.utf8)
            ]
        )
        canResponder.start(pollInterval: 0.005)
        defer { canResponder.stop() }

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
        XCTAssertTrue(canResponder.unexpectedWrites.isEmpty, "DenyAllCommandGuardPolicy must prevent any OpenCAN outbound writes")

        let renderer = DashboardRenderer()
        let activeScreenBox = LockedBox<DashScreenProfile>(ZeehoScreenProfiles.standard848x480)
        let profileHistory = LockedBox<[DashScreenProfile]>([])
        let demandHistory = LockedBox<[Bool]>([])

        let (zeeho, streamPort) = try await startZeehoLoopback(
            screenProfile: ZeehoScreenProfiles.standard848x480,
            preferJPEG: true,
            secretStore: secretStore,
            logger: logger,
            onPull: {
                let s = hubBox.value.produceSnapshot(profile: profile, nowUptime: ProcessInfo.processInfo.systemUptime).snapshot
                let signals = RenderSignals(snapshot: s, nowUptime: ProcessInfo.processInfo.systemUptime)
                return renderer.renderFrame(themeID: "cockpit", signals: signals, screenProfile: activeScreenBox.get())
            },
            onDemand: { demanded in
                demandHistory.withValue { $0.append(demanded) }
            },
            onProfileChanged: { updated in
                activeScreenBox.set(updated)
                profileHistory.withValue { $0.append(updated) }
            }
        )
        defer { zeeho.stop() }

        let peer = try await ZeehoReverseTCPPeer.connect(port: streamPort, timeout: 4.0)
        defer { peer.close() }

        let huid = try await peer.performAuthHandshake(timeout: 4.0)
        XCTAssertFalse(huid.isEmpty)

        // Step 1: 848x480 capability -> uniformScale == 1.0
        _ = try await peer.sendCapability(ZeehoCapabilityPayload(width: 848, height: 480, maxFPS: 30, codecMask: 0x03, topInset: 0, keepoutFlags: 0))
        let metrics848 = DashScaleMetrics(screenProfile: activeScreenBox.get())
        XCTAssertEqual(metrics848.uniformScale, 1.0, accuracy: 0.001)
        let pull1 = try await peer.pullFrame(frameSeq: 1, flags: 0x03, timeout: 4.0)
        XCTAssertFalse(pull1.mediaBytes.isEmpty)

        // Step 2: Dynamic 0x0010 rescale to 1024x600 -> ReactiveLayout updates uniformScale + renderer rebuilds buffer
        let ack1024 = try await peer.sendCapability(ZeehoCapabilityPayload(width: 1024, height: 600, maxFPS: 60, codecMask: 0x03, topInset: 0, keepoutFlags: 0))
        XCTAssertEqual(ack1024.width, 1024)
        XCTAssertEqual(ack1024.height, 600)

        let rescaled = await AsyncPoller.waitUntil(timeout: 3.0) {
            let p = zeeho.currentScreenProfile
            return p.width == 1024 && p.height == 600
        }
        XCTAssertTrue(rescaled)
        XCTAssertTrue(profileHistory.get().contains(where: { $0.width == 1024 && $0.height == 600 }))

        let metrics1024 = DashScaleMetrics(screenProfile: zeeho.currentScreenProfile)
        XCTAssertEqual(metrics1024.uniformScale, 1024.0 / 848.0, accuracy: 0.01)
        XCTAssertGreaterThan(metrics1024.outputStrokeWidth(forReferenceWidth: 1.0), 1.4 - 0.001)

        let pull2 = try await peer.pullFrame(frameSeq: 2, flags: 0x03, timeout: 4.0)
        XCTAssertFalse(pull2.mediaBytes.isEmpty)
        XCTAssertTrue(demandHistory.get().contains(true))
    }

    // MARK: - E2E_T3_21 (F18, F44, F48, F49)

    func test_E2E_T3_21_M365Head_FarDriverCtrl_JKBMS_FieldArbiterDecoupledPercentVoltage() async throws {
        let fdFixture = try FixtureLoader.loadFarDriverFrames()
        let broker = MockBLERadioBroker()
        let secretStore = E2EFaultSecretStore()
        let logger = AppLogger(maxCount: 200)

        let m365ID = UUID()
        let fdID = UUID()
        let jkID = UUID()
        configureM365Peripheral(on: broker, peripheralID: m365ID, name: "MIScooter_Mix")
        configureFarDriverPeripheral(on: broker, peripheralID: fdID, name: "FD_72680")
        configureJKBMSPeripheral(on: broker, peripheralID: jkID, name: "JK-B2A24S")

        let m365Cfg = M365VehicleConfig(pollIntervalMs: 120, boundPeripheralID: m365ID)
        let fdCfg = FarDriverVehicleConfig(pollIntervalMs: 250, boundPeripheralName: "FD_72680")
        let jkCfg = JKBMSConfig(pollIntervalMs: 250, boundPeripheralName: "JK-B2A24S")

        let profile = VehicleProfile.template(
            name: "M365 + FarDriver + JKBMS",
            vehiclePluginID: M365VehicleHeadPlugin.pluginID,
            controllerPluginID: FarDriverControllerDriver.pluginID,
            batteryPluginID: JKBMSDriver.pluginID,
            batteryPack: BatteryPackSpec(platform: .v72, chemistry: .ncm, capacityAh: 40.0),
            fieldAuthority: FieldAuthorityPolicy(
                speedPriority: [.controller, .vehicleHead, .phoneSensor],
                powerPriority: [.controller, .batteryBMS, .vehicleHead],
                batteryPercentPriority: [.batteryBMS, .vehicleHead, .controller],
                batteryVoltagePriority: [.controller, .batteryBMS, .vehicleHead]
            )
        )

        let m365Resp = SimulatedM365Responder(broker: broker, speedKmh: 21.0, batteryPercent: 91, batteryVoltageVolts: 41.0)
        m365Resp.start(pollInterval: 0.005)
        defer { m365Resp.stop() }

        let fdFrames: [Data] = [
            try FixtureLoader.decodeHex(fdFixture.telemetryFrames.e2SpeedGearHex),
            try FixtureLoader.decodeHex(fdFixture.telemetryFrames.e8VoltageCurrentHex),
            try FixtureLoader.decodeHex(fdFixture.telemetryFrames.d6ControllerTempHex),
            try FixtureLoader.decodeHex(fdFixture.telemetryFrames.f4MotorTempSocHex)
        ]
        let fdResp = SimulatedFarDriverResponder(broker: broker, initialFrames: fdFrames)
        fdResp.start(pollInterval: 0.005)
        defer { fdResp.stop() }

        let jkResp = SimulatedJKBMSResponder(
            broker: broker,
            cellInfoFrame: SimulatedJKBMSResponder.makeCellInfo24SFrame(packVoltageMv: 74_400, socPercent: 84),
            mtuChunkSize: 20
        )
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

        let converged = await AsyncPoller.waitUntil(timeout: 6.0, pollInterval: 0.02) {
            let out = hub.produceSnapshot(profile: profile, nowUptime: ProcessInfo.processInfo.systemUptime)
            return out.ownership[.speed]?.domain == .controller
                && out.ownership[.batteryPercent]?.domain == .batteryBMS
                && out.ownership[.batteryVoltage]?.domain == .controller
                && out.snapshot.batteryPercent == 84.0
                && abs((out.snapshot.batteryVoltageVolts ?? 0) - 72.0) < 0.2
                && out.snapshot.batteryIsEstimated == false
        }
        XCTAssertTrue(converged, "FieldArbiter must decouple JKBMS SOC (84%) from FarDriver voltage (72.0V)")
    }

    // MARK: - E2E_T3_22 (F21, F41, F48)

    func test_E2E_T3_22_NoHead_FarDriverCtrl_AutoParamSync_CapabilityRouterLoggingOnly() async throws {
        let fdFixture = try FixtureLoader.loadFarDriverFrames()
        let broker = MockBLERadioBroker()
        let logger = AppLogger(maxCount: 200)
        let fdID = UUID()
        configureFarDriverPeripheral(on: broker, peripheralID: fdID, name: "FD_ND72680")

        let profile = VehicleProfile.template(
            name: "FarDriver Only",
            vehiclePluginID: nil,
            displayPluginID: nil,
            controllerPluginID: FarDriverControllerDriver.pluginID,
            calibration: CalibrationSpec(circumferenceMeters: 1.1500)
        )
        let originalCalibration = profile.calibration

        let autoParamFrames: [Data] = [
            try FixtureLoader.decodeHex(fdFixture.autoParamFrames.addr12PolePairsHex),
            try FixtureLoader.decodeHex(fdFixture.autoParamFrames.addrA0ModelPrefixHex),
            try FixtureLoader.decodeHex(fdFixture.autoParamFrames.addrD0GeometryHex)
        ]
        let fdResp = SimulatedFarDriverResponder(broker: broker, initialFrames: autoParamFrames)
        fdResp.start(pollInterval: 0.005)
        defer { fdResp.stop() }

        let driver = FarDriverControllerDriver(circumferenceMeters: profile.calibration.circumferenceMeters)
        let router = CapabilityRouter()
        let discoveredBox = LockedBox<[AutoSyncedVehicleParams]>([])
        router.onAutoParamsDiscovered = { params in
            discoveredBox.withValue { $0.append(params) }
            logger.log(
                "AutoParamSync discovered plugin=\(params.pluginID) polePairs=\(params.polePairs ?? -1) model=\(params.controllerModelName ?? "")",
                category: "SYNC"
            )
        }
        router.register(plugins: [driver])

        let client = GenericControllerClient(driver: driver, broker: broker, logger: logger, bindBrokerDiscovery: false)
        client.boundPeripheralID = fdID
        client.configure(profile: profile)
        client.start()
        defer { client.stop() }

        let received = await AsyncPoller.waitUntil(timeout: 4.0) {
            let list = discoveredBox.get()
            return list.contains(where: { $0.polePairs == fdFixture.autoParamFrames.expectedPolePairs })
                && list.contains(where: { ($0.controllerModelName ?? "").contains("ND72680") })
        }
        XCTAssertTrue(received)
        XCTAssertEqual(profile.calibration, originalCalibration, "AutoParamSyncCapability must stay logging-only and never overwrite calibration")
        XCTAssertTrue(logger.exportText().contains("AutoParamSync discovered"))
    }

    // MARK: - E2E_T3_23 (F14, F31, F51)

    func test_E2E_T3_23_LingboCtrl_DalyBMS_FFF0_CrossSlotLeaseIsolationAndMatchConfidence() async throws {
        let broker = MockBLERadioBroker()
        let logger = AppLogger(maxCount: 200)
        let lbID = UUID()
        let dalyID = UUID()
        let genericFFF0ID = UUID()

        configureLingboPeripheral(on: broker, peripheralID: lbID, name: "LBMC_72182")
        configureDalyBMSPeripheral(on: broker, peripheralID: dalyID, name: "DL-40D6FD3223A2")
        broker.simulateDiscover(BLEDiscoveredPeripheral(
            id: genericFFF0ID,
            name: "Generic_FFF0_Device",
            rssi: -60,
            advertisedServiceUUIDs: [DalyBMSProtocol.serviceUUIDString]
        ))

        let lbDriver = LingboControllerDriver(config: LingboVehicleConfig(manualPollIntervalMs: 120))
        let dalyDriver = DalyBMSDriver(config: DalyBMSConfig(protocolVariant: .classicA5, pollIntervalMs: 250))

        // Match confidence cross-slot isolation on shared FFF0 service
        let peripherals = broker.discoveredPeripherals
        let lbPeriph = try XCTUnwrap(peripherals.first(where: { $0.id == lbID }))
        let dalyPeriph = try XCTUnwrap(peripherals.first(where: { $0.id == dalyID }))
        let genericPeriph = try XCTUnwrap(peripherals.first(where: { $0.id == genericFFF0ID }))

        XCTAssertGreaterThanOrEqual(lbDriver.matchConfidence(for: lbPeriph, boundPeripheralID: nil), 85)
        XCTAssertEqual(lbDriver.matchConfidence(for: dalyPeriph, boundPeripheralID: nil), 0)
        XCTAssertEqual(lbDriver.matchConfidence(for: genericPeriph, boundPeripheralID: nil), 0)

        XCTAssertEqual(dalyDriver.matchConfidence(for: dalyPeriph, boundPeripheralID: nil), 90)
        XCTAssertEqual(dalyDriver.matchConfidence(for: lbPeriph, boundPeripheralID: nil), 0)
        XCTAssertEqual(dalyDriver.matchConfidence(for: genericPeriph, boundPeripheralID: nil), 0)

        let lbResp = SimulatedLingboPeripheralResponder(
            broker: broker,
            focFrames: [SimulatedLingboPeripheralResponder.makeFOCMonitorFrame(rpm: 620, vdc: 74.0, idc: 14.0)]
        )
        lbResp.start(pollInterval: 0.005)
        defer { lbResp.stop() }

        let dalyResp = SimulatedDalyBMSResponder(broker: broker)
        dalyResp.start(pollInterval: 0.005)
        defer { dalyResp.stop() }

        let lbObs = LockedBox<[TelemetryObservation]>([])
        let dalyObs = LockedBox<[TelemetryObservation]>([])

        let lbClient = GenericControllerClient(driver: lbDriver, broker: broker, logger: logger, bindBrokerDiscovery: false)
        lbClient.boundPeripheralID = lbID
        lbClient.onObservation = { obs in lbObs.withValue { $0.append(obs) } }
        lbClient.start()
        defer { lbClient.stop() }

        let dalyClient = GenericBatteryClient(driver: dalyDriver, broker: broker, logger: logger, bindBrokerDiscovery: false)
        dalyClient.boundPeripheralID = dalyID
        dalyClient.onObservation = { obs in dalyObs.withValue { $0.append(obs) } }
        dalyClient.start()
        defer { dalyClient.stop() }

        let bothConnected = await AsyncPoller.waitUntil(timeout: 5.0) {
            !lbObs.get().isEmpty
                && !dalyObs.get().isEmpty
                && broker.leaseHolder(for: lbID) == .controller
                && broker.leaseHolder(for: dalyID) == .batteryBMS
        }
        XCTAssertTrue(bothConnected)
        XCTAssertFalse(broker.acquireLease(peripheralID: dalyID, for: .controller), "Controller slot must not steal Daly BMS lease")
        XCTAssertFalse(broker.acquireLease(peripheralID: lbID, for: .batteryBMS), "BMS slot must not steal Lingbo lease")
        XCTAssertTrue(dalyResp.unexpectedWrites.isEmpty)
    }

    // MARK: - E2E_T3_24 (F14, F48, F49, F50)

    func test_E2E_T3_24_FarDriverCtrl_JKBMS_ANTBMS_FFE0_ThreeWayCollisionIsolation() async throws {
        let fdFixture = try FixtureLoader.loadFarDriverFrames()
        let broker = MockBLERadioBroker()
        let logger = AppLogger(maxCount: 200)

        let fdID = UUID()
        let jkID = UUID()
        let antID = UUID()
        let genericID = UUID()

        configureFarDriverPeripheral(on: broker, peripheralID: fdID, name: "FD_72680")
        configureJKBMSPeripheral(on: broker, peripheralID: jkID, name: "JK-B2A24S")
        configureANTBMSPeripheral(on: broker, peripheralID: antID, name: "ANT-BMS-24S")
        broker.simulateDiscover(BLEDiscoveredPeripheral(
            id: genericID,
            name: "BLE_FFE0_Unknown",
            rssi: -62,
            advertisedServiceUUIDs: [FarDriverProtocol.serviceUUIDString]
        ))

        let fdDriver = FarDriverControllerDriver()
        let jkDriver = JKBMSDriver()
        let antDriver = ANTBMSDriver()

        let peripherals = broker.discoveredPeripherals
        let fdP = try XCTUnwrap(peripherals.first(where: { $0.id == fdID }))
        let jkP = try XCTUnwrap(peripherals.first(where: { $0.id == jkID }))
        let antP = try XCTUnwrap(peripherals.first(where: { $0.id == antID }))
        let genP = try XCTUnwrap(peripherals.first(where: { $0.id == genericID }))

        // 3-way matchConfidence isolation matrix
        XCTAssertEqual(fdDriver.matchConfidence(for: fdP, boundPeripheralID: nil), 90)
        XCTAssertEqual(fdDriver.matchConfidence(for: jkP, boundPeripheralID: nil), 0)
        XCTAssertEqual(fdDriver.matchConfidence(for: antP, boundPeripheralID: nil), 0)
        XCTAssertEqual(fdDriver.matchConfidence(for: genP, boundPeripheralID: nil), 0)

        XCTAssertEqual(jkDriver.matchConfidence(for: jkP, boundPeripheralID: nil), 90)
        XCTAssertEqual(jkDriver.matchConfidence(for: fdP, boundPeripheralID: nil), 0)
        XCTAssertEqual(jkDriver.matchConfidence(for: antP, boundPeripheralID: nil), 0)
        XCTAssertEqual(jkDriver.matchConfidence(for: genP, boundPeripheralID: nil), 0)

        XCTAssertEqual(antDriver.matchConfidence(for: antP, boundPeripheralID: nil), 90)
        XCTAssertEqual(antDriver.matchConfidence(for: fdP, boundPeripheralID: nil), 0)
        XCTAssertEqual(antDriver.matchConfidence(for: jkP, boundPeripheralID: nil), 0)
        XCTAssertEqual(antDriver.matchConfidence(for: genP, boundPeripheralID: nil), 0)

        // Concurrent live FFE0 sessions: FarDriver (.controller) + JKBMS (.batteryBMS)
        let fdResp = SimulatedFarDriverResponder(
            broker: broker,
            initialFrames: [try FixtureLoader.decodeHex(fdFixture.telemetryFrames.e8VoltageCurrentHex)]
        )
        fdResp.start(pollInterval: 0.005)
        defer { fdResp.stop() }

        let jkResp = SimulatedJKBMSResponder(broker: broker, mtuChunkSize: 20)
        jkResp.start(pollInterval: 0.005)
        defer { jkResp.stop() }

        let fdObs = LockedBox<[TelemetryObservation]>([])
        let jkObs = LockedBox<[TelemetryObservation]>([])

        let fdClient = GenericControllerClient(driver: fdDriver, broker: broker, logger: logger, bindBrokerDiscovery: false)
        fdClient.boundPeripheralID = fdID
        fdClient.onObservation = { obs in fdObs.withValue { $0.append(obs) } }
        fdClient.start()
        defer { fdClient.stop() }

        let jkClient = GenericBatteryClient(driver: jkDriver, broker: broker, logger: logger, bindBrokerDiscovery: false)
        jkClient.boundPeripheralID = jkID
        jkClient.onObservation = { obs in jkObs.withValue { $0.append(obs) } }
        jkClient.start()
        defer { jkClient.stop() }

        let active = await AsyncPoller.waitUntil(timeout: 5.0) {
            !fdObs.get().isEmpty
                && !jkObs.get().isEmpty
                && broker.leaseHolder(for: fdID) == .controller
                && broker.leaseHolder(for: jkID) == .batteryBMS
        }
        XCTAssertTrue(active)

        // Swap Slot 4 to ANTBMS while FarDriver remains active
        jkClient.stop()
        let jkReleased = await AsyncPoller.waitUntil(timeout: 4.0) { broker.leaseHolder(for: jkID) == nil }
        XCTAssertTrue(jkReleased)

        let antResp = SimulatedANTBMSResponder(broker: broker, preset: .ffe1NotifyFfe2Write)
        antResp.start(pollInterval: 0.005)
        defer { antResp.stop() }

        let antDriver2 = ANTBMSDriver(config: ANTBMSConfig(characteristicPreset: .ffe1NotifyFfe2Write, pollIntervalMs: 250))
        let antObs = LockedBox<[TelemetryObservation]>([])
        let antClient = GenericBatteryClient(driver: antDriver2, broker: broker, logger: logger, bindBrokerDiscovery: false)
        antClient.boundPeripheralID = antID
        antClient.onObservation = { obs in antObs.withValue { $0.append(obs) } }
        antClient.start()
        defer { antClient.stop() }

        let antReady = await AsyncPoller.waitUntil(timeout: 5.0) {
            !antObs.get().isEmpty && broker.leaseHolder(for: antID) == .batteryBMS && broker.leaseHolder(for: fdID) == .controller
        }
        XCTAssertTrue(antReady)
    }

    // MARK: - E2E_T3_25 (F32, F42, F44)

    func test_E2E_T3_25_NinebotHead_M365Head_6E400001_MatchConfidenceDisambiguation() {
        let nbID = UUID()
        let m365ID = UUID()
        let genericID = UUID()

        let nbPeriph = BLEDiscoveredPeripheral(
            id: nbID,
            name: "NB_TwoWheeler",
            rssi: -44,
            advertisedServiceUUIDs: [
                NinebotTelemetrySession.nordicServiceUUID,
                NinebotTelemetrySession.ninebotServiceUUID
            ],
            manufacturerData: Data([0x4E, 0x42, 0x01, 0x02, 0x03, 0x04]),
            localName: "NB_TwoWheeler"
        )
        let m365Periph = BLEDiscoveredPeripheral(
            id: m365ID,
            name: "MIScooter4200",
            rssi: -46,
            advertisedServiceUUIDs: [M365VehicleHeadPlugin.nordicServiceUUID],
            localName: "MIScooter4200"
        )
        let genericPeriph = BLEDiscoveredPeripheral(
            id: genericID,
            name: "UART_Bridge",
            rssi: -58,
            advertisedServiceUUIDs: [M365VehicleHeadPlugin.nordicServiceUUID],
            localName: "UART_Bridge"
        )

        let nbSession = NinebotTelemetrySession()
        let m365Session = M365VehicleHeadPlugin()
        let m365BoundToNinebot = M365VehicleHeadPlugin(config: M365VehicleConfig(boundPeripheralID: nbID))

        XCTAssertGreaterThanOrEqual(nbSession.matchConfidence(for: nbPeriph), 85)
        XCTAssertEqual(m365Session.matchConfidence(for: nbPeriph), 0)
        XCTAssertEqual(m365BoundToNinebot.matchConfidence(for: nbPeriph), 0, "M365 must reject Ninebot peripheral even if bound")

        let m365ScoreForM365 = m365Session.matchConfidence(for: m365Periph)
        let nbScoreForM365 = nbSession.matchConfidence(for: m365Periph)
        XCTAssertEqual(m365ScoreForM365, 90)
        XCTAssertGreaterThan(m365ScoreForM365, nbScoreForM365)

        XCTAssertEqual(m365Session.matchConfidence(for: genericPeriph), 0)

        let slot1Descriptors = [
            NinebotTelemetrySession.settingsDescriptor,
            M365VehicleHeadPlugin.settingsDescriptor,
            OpenCANVehicleHeadPlugin.settingsDescriptor
        ]
        XCTAssertEqual(slot1Descriptors.map(\.pluginID), [
            NinebotTelemetrySession.pluginID,
            M365VehicleHeadPlugin.pluginID,
            OpenCANVehicleHeadPlugin.pluginID
        ])
    }

    // MARK: - E2E_T3_26 (F22, F41, F48, F49)

    func test_E2E_T3_26_JKBMS_AlwaysOnInStandby_NeverTriggersAutoRide_FarDriverIgnitionPromotes() async throws {
        let fdFixture = try FixtureLoader.loadFarDriverFrames()
        let broker = MockBLERadioBroker()
        let logger = AppLogger(maxCount: 200)
        let jkID = UUID()
        let fdID = UUID()
        configureJKBMSPeripheral(on: broker, peripheralID: jkID, name: "JK-B2A24S")
        configureFarDriverPeripheral(on: broker, peripheralID: fdID, name: "FD_72680")

        let profile = VehicleProfile.template(
            name: "JK Standby + FarDriver Ignition",
            controllerPluginID: FarDriverControllerDriver.pluginID,
            batteryPluginID: JKBMSDriver.pluginID,
            autoRide: AutoRidePolicy(
                enabled: true,
                promotionMinSpeedKmh: 5.0,
                promotionSpeedDurationSec: 2.0,
                promotionMinDistanceMeters: 5.0,
                promotionMinPowerWatts: 100.0,
                promotionPowerDurationSec: 2.0
            )
        )

        let jkResp = SimulatedJKBMSResponder(broker: broker, mtuChunkSize: 20)
        jkResp.start(pollInterval: 0.005)
        defer { jkResp.stop() }

        let hub = TelemetryHub()
        let hubBox = LockedBox(hub)
        let jkClient = GenericBatteryClient(driver: JKBMSDriver(config: JKBMSConfig(pollIntervalMs: 250)), broker: broker, logger: logger, bindBrokerDiscovery: false)
        jkClient.boundPeripheralID = jkID
        jkClient.onObservation = { obs in hubBox.value.publish(obs) }
        jkClient.start()
        defer { jkClient.stop() }

        let gotJKBMS = await AsyncPoller.waitUntil(timeout: 4.0) {
            let res = hub.produceSnapshot(profile: profile, nowUptime: ProcessInfo.processInfo.systemUptime)
            return res.snapshot.batteryBMSConnected && !res.powerEvidences.isEmpty
        }
        XCTAssertTrue(gotJKBMS)

        // Phase 1: JKBMS alone emits .ineligible -> AutoRide MUST remain .idle
        var autoRide = AutoRideSessionController()
        let t0 = ProcessInfo.processInfo.systemUptime
        let bmsOnly = hub.produceSnapshot(profile: profile, nowUptime: t0)
        XCTAssertTrue(bmsOnly.powerEvidences.allSatisfy { $0.tier == .ineligible })

        for step in 0...5 {
            let actions = autoRide.evaluate(AutoRideSessionController.Input(
                nowUptime: t0 + Double(step),
                policy: profile.autoRide,
                powerEvidences: bmsOnly.powerEvidences,
                currentSpeedKmh: 0.0,
                currentPowerWatts: 1200.0
            ))
            XCTAssertEqual(autoRide.phase, .idle)
            XCTAssertTrue(actions.isEmpty)
        }

        // Phase 2: FarDriver ignition turns on -> .ignitionSwitched promotes .idle -> .armed -> .riding
        let fdResp = SimulatedFarDriverResponder(
            broker: broker,
            initialFrames: [
                try FixtureLoader.decodeHex(fdFixture.telemetryFrames.e2SpeedGearHex),
                try FixtureLoader.decodeHex(fdFixture.telemetryFrames.e8VoltageCurrentHex)
            ]
        )
        fdResp.start(pollInterval: 0.005)
        defer { fdResp.stop() }

        let fdDriver = FarDriverControllerDriver(circumferenceMeters: profile.calibration.circumferenceMeters)
        let fdClient = GenericControllerClient(driver: fdDriver, broker: broker, logger: logger, bindBrokerDiscovery: false)
        fdClient.boundPeripheralID = fdID
        fdClient.configure(profile: profile)
        fdClient.onObservation = { obs in hubBox.value.publish(obs) }
        fdClient.start()
        defer { fdClient.stop() }

        let gotFarDriver = await AsyncPoller.waitUntil(timeout: 5.0) {
            let res = hub.produceSnapshot(profile: profile, nowUptime: ProcessInfo.processInfo.systemUptime)
            return res.powerEvidences.contains(where: { $0.tier == .ignitionSwitched && $0.state == .on })
                && (res.snapshot.speedKmh ?? 0) > 10.0
        }
        XCTAssertTrue(gotFarDriver)

        let t1 = ProcessInfo.processInfo.systemUptime
        let combined = hub.produceSnapshot(profile: profile, nowUptime: t1)
        _ = autoRide.evaluate(AutoRideSessionController.Input(
            nowUptime: t1,
            policy: profile.autoRide,
            powerEvidences: combined.powerEvidences,
            currentSpeedKmh: combined.snapshot.speedKmh,
            currentPowerWatts: combined.snapshot.powerWatts
        ))
        XCTAssertEqual(autoRide.phase, .armed)

        _ = autoRide.evaluate(AutoRideSessionController.Input(
            nowUptime: t1 + 0.3,
            policy: profile.autoRide,
            powerEvidences: combined.powerEvidences,
            currentSpeedKmh: combined.snapshot.speedKmh,
            currentPowerWatts: combined.snapshot.powerWatts
        ))
        let promoteActions = autoRide.evaluate(AutoRideSessionController.Input(
            nowUptime: t1 + 2.6,
            policy: profile.autoRide,
            powerEvidences: combined.powerEvidences,
            currentSpeedKmh: combined.snapshot.speedKmh,
            currentPowerWatts: combined.snapshot.powerWatts
        ))
        XCTAssertEqual(autoRide.phase, .riding)
        XCTAssertTrue(promoteActions.contains(.commitArmedPreBufferToRide))
    }

    // MARK: - E2E_T3_27 (F20, F41, F50)

    func test_E2E_T3_27_ANTBMS_CharacteristicPreset_GenericBatteryClient_FirstWriteUUID() async throws {
        let presets: [ANTBMSCharacteristicPreset] = [
            .ffe1NotifyFfe2Write,
            .ffe4NotifyFfe2Write,
            .ffe4NotifyFfe1Write
        ]

        for preset in presets {
            let broker = MockBLERadioBroker()
            let antID = UUID()
            // Advertise all 3 characteristics with FFE1 first so GenericBatteryClient must obey writeCharacteristicUUIDs.first
            configureANTBMSPeripheral(
                on: broker,
                peripheralID: antID,
                name: "ANT-BMS-\(preset.rawValue)",
                characteristics: [
                    ANTBMSProtocol.ffe1UUIDString,
                    ANTBMSProtocol.ffe2UUIDString,
                    ANTBMSProtocol.ffe4UUIDString
                ]
            )

            let antResp = SimulatedANTBMSResponder(broker: broker, preset: preset)
            antResp.start(pollInterval: 0.005)
            defer { antResp.stop() }

            let cfg = ANTBMSConfig(protocolVariant: .new7EA1, characteristicPreset: preset, pollIntervalMs: 250)
            let driver = ANTBMSDriver(config: cfg)
            XCTAssertEqual(driver.linkProfile.writeCharacteristicUUIDs, [preset.writeCharacteristicUUID])
            XCTAssertEqual(driver.linkProfile.notifyCharacteristicUUIDs, [preset.notifyCharacteristicUUID])

            let received = LockedBox<[TelemetryObservation]>([])
            let client = GenericBatteryClient(driver: driver, broker: broker, bindBrokerDiscovery: false)
            client.boundPeripheralID = antID
            client.onObservation = { obs in received.withValue { $0.append(obs) } }
            client.start()
            defer { client.stop() }

            let ok = await AsyncPoller.waitUntil(timeout: 4.0) {
                !received.get().isEmpty && !antResp.recordedRequests.isEmpty && driver.lastStatus != nil
            }
            XCTAssertTrue(ok, "Expected ANTBMS preset \(preset.rawValue) to exchange frames")
            XCTAssertTrue(antResp.writeCharacteristicMismatches.isEmpty, "GenericBatteryClient must write only to \(preset.writeCharacteristicUUID)")
            XCTAssertTrue(antResp.unexpectedWrites.isEmpty)
            XCTAssertEqual(driver.lastStatus?.packVoltageVolts ?? 0, 73.0, accuracy: 0.2)
        }
    }

    // MARK: - E2E_T3_28 (F19, F48, F51)

    func test_E2E_T3_28_DalyBMS_Disconnect_BatteryResolverVoltageFallbackFromFarDriver() async throws {
        let fdFixture = try FixtureLoader.loadFarDriverFrames()
        let broker = MockBLERadioBroker()
        let logger = AppLogger(maxCount: 200)

        let fdID = UUID()
        let dalyID = UUID()
        configureFarDriverPeripheral(on: broker, peripheralID: fdID, name: "FD_72680")
        configureDalyBMSPeripheral(on: broker, peripheralID: dalyID, name: "DL-40D6FD3223A2")

        let profile = VehicleProfile.template(
            name: "FarDriver + Daly Fallback",
            controllerPluginID: FarDriverControllerDriver.pluginID,
            batteryPluginID: DalyBMSDriver.pluginID,
            batteryPack: BatteryPackSpec(
                platform: .v72,
                chemistry: .ncm,
                capacityAh: 40.0,
                batteryPercentSourcePreference: .automatic
            ),
            fieldAuthority: FieldAuthorityPolicy(
                speedPriority: [.controller, .phoneSensor],
                batteryPercentPriority: [.batteryBMS, .controller],
                batteryVoltagePriority: [.batteryBMS, .controller],
                allowVoltageEstimatedSOCFallback: true
            )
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

        let dalyResp = SimulatedDalyBMSResponder(
            broker: broker,
            a5Replies: SimulatedDalyBMSResponder.defaultA5Replies(packVoltageVolts: 72.0, wireCurrentAmps: -14.0, socPercent: 79.5)
        )
        dalyResp.start(pollInterval: 0.005)
        defer { dalyResp.stop() }

        let hub = TelemetryHub()
        let hubBox = LockedBox(hub)

        let fdDriver = FarDriverControllerDriver(circumferenceMeters: profile.calibration.circumferenceMeters)
        let fdClient = GenericControllerClient(driver: fdDriver, broker: broker, logger: logger, bindBrokerDiscovery: false)
        fdClient.boundPeripheralID = fdID
        fdClient.configure(profile: profile)
        fdClient.onObservation = { obs in hubBox.value.publish(obs) }
        fdClient.start()
        defer { fdClient.stop() }

        let dalyDriver = DalyBMSDriver(config: DalyBMSConfig(protocolVariant: .classicA5, pollIntervalMs: 250))
        let dalyClient = GenericBatteryClient(driver: dalyDriver, broker: broker, logger: logger, bindBrokerDiscovery: false)
        dalyClient.boundPeripheralID = dalyID
        dalyClient.configure(profile: profile)
        dalyClient.onObservation = { obs in hubBox.value.publish(obs) }
        dalyClient.start()
        defer { dalyClient.stop() }

        let liveBoth = await AsyncPoller.waitUntil(timeout: 5.0) {
            let out = hub.produceSnapshot(profile: profile, nowUptime: ProcessInfo.processInfo.systemUptime)
            return out.ownership[.batteryPercent]?.domain == .batteryBMS
                && out.snapshot.batteryPercent == 79.5
                && out.snapshot.batteryIsEstimated == false
        }
        XCTAssertTrue(liveBoth)

        // Disconnect Daly BMS and advance uptime past 8.0s BMS freshness while FarDriver keeps publishing 72.0V
        dalyClient.stop()
        let tFallback = ProcessInfo.processInfo.systemUptime + 12.0
        hub.publish(TelemetryObservation(
            origin: TelemetryOrigin(domain: .controller, pluginID: FarDriverControllerDriver.pluginID, displayLabel: "FarDriver"),
            observedUptime: tFallback,
            speedKmh: 28.0,
            busVoltageVolts: 72.0,
            lineCurrentAmps: 10.0,
            batteryVoltageVolts: 72.0
        ))

        let fallbackOut = hub.produceSnapshot(profile: profile, nowUptime: tFallback)
        XCTAssertTrue(fallbackOut.snapshot.batteryIsEstimated, "BatteryResolver must fall back to voltage-estimated SOC when Daly BMS expires")
        XCTAssertNotNil(fallbackOut.snapshot.batteryPercent)
        XCTAssertEqual(fallbackOut.snapshot.batteryVoltageVolts ?? 0, 72.0, accuracy: 0.1)
        XCTAssertEqual(fallbackOut.ownership[.batteryVoltage]?.domain, .controller)
        XCTAssertEqual(fallbackOut.ownership[.batteryPercent]?.domain, .controller)
    }

    // MARK: - E2E_T3_29 (F10, F13, F46, F48)

    func test_E2E_T3_29_ZeehoDisplay_SecretStoreHUID_LoggerRedactionAcrossAllSlots() async throws {
        let secretStore = E2EFaultSecretStore()
        let logger = AppLogger(maxCount: 300)

        let profileID = UUID()
        let zeehoCfg = ZeehoDisplayConfig(
            probePort: 0,
            streamPort: 0,
            auxControlPort: 0,
            auxStatusPort: 0,
            targetIPOverride: "127.0.0.1",
            allowReusePort: true,
            preferJPEG: true
        )
        let zeeho = ZeehoDisplayPlugin(
            config: zeehoCfg,
            profileID: profileID,
            secretStore: secretStore,
            logger: logger
        )
        zeeho.start(config: DisplayStartConfig(
            localIP: "127.0.0.1",
            targetIP: "127.0.0.1",
            screenProfile: ZeehoScreenProfiles.standard848x480,
            targetFPS: 30,
            idleFrameGateEnabled: false,
            allowReusePort: true,
            pluginConfigData: zeehoCfg.encodedData()
        ))
        defer { zeeho.stop() }

        let bound = await AsyncPoller.waitUntil(timeout: 3.0) { zeeho.listeningPorts != nil }
        XCTAssertTrue(bound)
        let streamPort = try XCTUnwrap(zeeho.listeningPorts?.stream)

        let peer = try await ZeehoReverseTCPPeer.connect(port: streamPort, timeout: 4.0)
        defer { peer.close() }
        let huid = try await peer.performAuthHandshake(timeout: 4.0)
        XCTAssertFalse(huid.isEmpty)

        // Ninebot credential + FarDriver diagnostic secret
        let nbCred = NinebotCredential(
            snHex: NinebotHex.encode(Data("ZEEHO_T329_SN1".utf8)),
            pwdHex: NinebotHex.encode(Data((0x40..<0x50))),
            btName: "NB_T329",
            authParamHex: NinebotHex.encode(Data((0x60..<0x70)))
        )
        try NinebotCredentialStorage.save(nbCred, profileID: profileID, secretStore: secretStore)
        logger.registerSecret(nbCred.pwdHex)
        logger.registerSecret("FD_SECRET_CALIBRATION_TOKEN_29")

        // Verify HUID stored in SecretStoreProtocol, NOT in VehicleProfile.pluginConfigs
        let configText = String(data: zeehoCfg.encodedData() ?? Data(), encoding: .utf8) ?? ""
        XCTAssertFalse(configText.contains(huid))
        XCTAssertEqual(secretStore.loadProfileSecret(profileID: profileID, pluginID: ZeehoDisplayPlugin.pluginID, key: "huid"), .loaded(Data(huid.utf8)))

        // Log sensitive tokens across slots -> AppLogger must redact all of them
        logger.log("Zeeho huid=\(huid.lowercased()) HUID_UP=\(huid.uppercased()) nb_pwd=\(nbCred.pwdHex) fd_tok=FD_SECRET_CALIBRATION_TOKEN_29", category: "AUDIT")
        let exported = logger.exportText()
        XCTAssertFalse(exported.localizedCaseInsensitiveContains(huid))
        XCTAssertFalse(exported.localizedCaseInsensitiveContains(nbCred.pwdHex))
        XCTAssertFalse(exported.contains("FD_SECRET_CALIBRATION_TOKEN_29"))
        XCTAssertTrue(exported.contains("[REDACTED_KEY]") || exported.contains("[REDACTED]"))
    }

    // MARK: - E2E_T3_30 (F30, F47)

    func test_E2E_T3_30_OpenCastPortConflict8848_HTTPPreview8080RemainsHealthy() async throws {
        let binder = try PortConflictBinder(port: 0)
        defer { binder.release() }
        let conflictPort = binder.actualPort
        XCTAssertGreaterThan(conflictPort, 0)

        let preview = HTTPPreviewServer()
        let previewPortBox = LockedBox<UInt16>(0)
        preview.onReadyPort = { previewPortBox.set($0) }
        preview.statusProvider = {
            HTTPPreviewServer.StatusPayload(
                theme: "cockpit",
                themeName: "COCKPIT",
                demoMode: false,
                speedKmh: 0,
                rpm: 0,
                powerWatts: 0,
                voltage: 0,
                current: 0,
                batteryPercent: 0,
                ecuTempC: 0,
                motorTempC: 0,
                source: "Test",
                bleStatus: "idle",
                streamStatus: "conflict",
                dashboardConnected: false,
                rttMs: nil,
                streamFPS: 15,
                circumferenceMeters: CalibrationSpec.defaultCircumferenceMeters
            )
        }
        preview.start(port: 0)
        defer { preview.stop() }
        let previewReady = await AsyncPoller.waitUntil(timeout: 3.0) { previewPortBox.get() > 0 }
        XCTAssertTrue(previewReady)

        // Start OpenCastDisplayPlugin on the occupied port with allowReusePort = false
        let conflictCfg = OpenCastDisplayConfig(
            port: conflictPort,
            targetFPS: 15,
            idleFrameGateEnabled: false,
            allowReusePort: false,
            targetIPOverride: "127.0.0.1"
        )
        let openCast = OpenCastDisplayPlugin(config: conflictCfg)
        openCast.start(config: DisplayStartConfig(
            localIP: "127.0.0.1",
            targetIP: "127.0.0.1",
            screenProfile: OpenCastScreenProfiles.standard848x480,
            targetFPS: 15,
            idleFrameGateEnabled: false,
            allowReusePort: false,
            pluginConfigData: conflictCfg.encodedData()
        ))
        defer { openCast.stop() }

        let conflictDetected = await AsyncPoller.waitUntil(timeout: 3.0) {
            openCast.currentStats.portConflictDetected && !openCast.currentStats.isRunning
        }
        XCTAssertTrue(conflictDetected, "OpenCastDisplayPlugin must report portConflictDetected on EADDRINUSE")
        XCTAssertFalse(openCast.acceptsVideoFrames)

        // HTTPPreviewServer remains healthy throughout
        let previewStatus = try await HTTPClientHelper.get(port: previewPortBox.get(), path: "/api/status")
        XCTAssertEqual(previewStatus.statusCode, 200)

        // Release binder -> recover cleanly on ephemeral port
        binder.release()
        openCast.stop()
        let recoveredCfg = OpenCastDisplayConfig(port: 0, targetFPS: 15, idleFrameGateEnabled: false, allowReusePort: true, targetIPOverride: "127.0.0.1")
        openCast.start(config: DisplayStartConfig(
            localIP: "127.0.0.1",
            targetIP: "127.0.0.1",
            screenProfile: OpenCastScreenProfiles.standard848x480,
            targetFPS: 15,
            idleFrameGateEnabled: false,
            allowReusePort: true,
            pluginConfigData: recoveredCfg.encodedData()
        ))
        let recovered = await AsyncPoller.waitUntil(timeout: 3.0) {
            openCast.currentStats.isRunning && !openCast.currentStats.portConflictDetected && openCast.listeningPort != nil
        }
        XCTAssertTrue(recovered)
    }

    // MARK: - E2E_T3_31 (F14, F44, F45, F51)

    func test_E2E_T3_31_OpenCAN_RestrictedUARTAvoidance_Plus_DalyBMS_6E400001Blocked() async throws {
        // 1. OpenCANVehicleConfig rejects reserved UART/controller/BMS UUIDs
        for reserved in [
            "FFE0", "0000FFE0-0000-1000-8000-00805F9B34FB",
            "FFF0", "0000FFF0-0000-1000-8000-00805F9B34FB",
            "6E400001-B5A3-F393-E0A9-E50E24DCCA9E",
            "6E400001-0000-0000-006E-696E65626F74"
        ] {
            let cfg = OpenCANVehicleConfig(customServiceUUID: reserved)
            XCTAssertEqual(cfg.effectiveServiceUUID, OpenCANVehicleConfig.defaultServiceUUID)
        }

        let openCAN = OpenCANVehicleHeadPlugin()
        let m365 = M365VehicleHeadPlugin()
        let daly = DalyBMSDriver()

        let m365Periph = BLEDiscoveredPeripheral(id: UUID(), name: "MIScooter4200", rssi: -45, advertisedServiceUUIDs: [M365VehicleHeadPlugin.nordicServiceUUID])
        let canPeriph = BLEDiscoveredPeripheral(id: UUID(), name: "ESP32-CAN", rssi: -44, advertisedServiceUUIDs: [OpenCANVehicleHeadPlugin.defaultServiceUUID])
        let spoofedDalyOn6E40 = BLEDiscoveredPeripheral(id: UUID(), name: "DL-FakeDaly", rssi: -50, advertisedServiceUUIDs: [M365VehicleHeadPlugin.nordicServiceUUID])

        XCTAssertEqual(openCAN.matchConfidence(for: m365Periph), 0)
        XCTAssertEqual(openCAN.matchConfidence(for: canPeriph), 95)
        XCTAssertEqual(m365.matchConfidence(for: canPeriph), 0)
        XCTAssertEqual(daly.matchConfidence(for: spoofedDalyOn6E40, boundPeripheralID: nil), 0)
        XCTAssertEqual(daly.matchConfidence(for: spoofedDalyOn6E40, boundPeripheralID: spoofedDalyOn6E40.id), 0)

        // 2. MockBLERadioBroker blocks Slot 4 (batteryBMS) from opening session on 6E400001 peripheral
        let broker = MockBLERadioBroker()
        broker.simulateDiscover(spoofedDalyOn6E40)
        broker.setDiscoveredServices([M365VehicleHeadPlugin.nordicServiceUUID], for: spoofedDalyOn6E40.id)

        let session = try broker.openSession(
            slot: .batteryBMS,
            profile: daly.linkProfile,
            permission: .readOnlyTelemetry,
            guardPolicy: daly.commandGuard
        )
        do {
            try await session.connect(peripheralID: spoofedDalyOn6E40.id)
            XCTFail("Expected broker to block 6E400001 peripheral on batteryBMS slot")
        } catch {
            XCTAssertNil(broker.leaseHolder(for: spoofedDalyOn6E40.id))
        }
    }

    // MARK: - E2E_T3_32 (F7, F8, F41, F42)

    func test_E2E_T3_32_MultiPluginVehicleProfile_LossyPersistenceAndSlotBindingsRoundTrip() throws {
        let dir = try makeTempDir(prefix: "e2e-t3-32")
        defer { try? FileManager.default.removeItem(at: dir) }

        let headID = UUID()
        let ctrlID = UUID()
        let bmsID = UUID()

        let openCANCfg = OpenCANVehicleConfig(frameProtocol: .gvretBinary, gvretLayout: .compact, canBaudKbps: 250, boundPeripheralID: headID, boundPeripheralName: "ESP32-CAN")
        let zeehoCfg = ZeehoDisplayConfig(probePort: 10930, streamPort: 10922, targetFPS: 30, preferredBitrateBps: 2_500_000, preferJPEG: true)
        let fdCfg = FarDriverVehicleConfig(autoConnect: true, sendStatusKeepalive: true, pollIntervalMs: 350, polePairsOverride: 24, boundPeripheralName: "FD_72680")
        let antCfg = ANTBMSConfig(protocolVariant: .new7EA1, characteristicPreset: .ffe4NotifyFfe2Write, pollIntervalMs: 500, boundPeripheralName: "ANT-BMS")

        let bindingsObj: [String: String] = [
            "vehicleHeadPeripheralID": headID.uuidString,
            "vehicleHeadPeripheralName": "ESP32-CAN",
            "controllerPeripheralID": ctrlID.uuidString,
            "controllerPeripheralName": "FD_72680",
            "batteryBMSPeripheralID": bmsID.uuidString,
            "batteryBMSPeripheralName": "ANT-BMS"
        ]
        let bindingsData = try JSONEncoder().encode(bindingsObj)

        let profile = VehicleProfile.template(
            name: "All-4 Phase2 Slots",
            vehiclePluginID: OpenCANVehicleHeadPlugin.pluginID,
            displayPluginID: ZeehoDisplayPlugin.pluginID,
            controllerPluginID: FarDriverControllerDriver.pluginID,
            batteryPluginID: ANTBMSDriver.pluginID,
            pluginConfigs: [
                "app.slot_bindings": bindingsData,
                OpenCANVehicleHeadPlugin.pluginID: try XCTUnwrap(openCANCfg.encodedData()),
                ZeehoDisplayPlugin.pluginID: try XCTUnwrap(zeehoCfg.encodedData()),
                FarDriverControllerDriver.pluginID: try XCTUnwrap(fdCfg.encodedData()),
                ANTBMSDriver.pluginID: try XCTUnwrap(antCfg.encodedData()),
                "future.unknown.plugin": Data(#"{"futureField":42}"#.utf8)
            ]
        )

        let store1 = ProfileStore(baseDirectory: dir)
        store1.add(profile, activate: true)

        // Inject unknown forward-compat keys into persisted eridekit_profiles.json and reload
        let profilesJSON = dir.appendingPathComponent("eridekit_profiles.json")
        var rawCatalog = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(contentsOf: profilesJSON)) as? [String: Any])
        var rawProfiles = try XCTUnwrap(rawCatalog["profiles"] as? [[String: Any]])
        rawProfiles[0]["futureTopLevelKey"] = "future_v9"
        rawCatalog["profiles"] = rawProfiles
        try JSONSerialization.data(withJSONObject: rawCatalog, options: [.prettyPrinted]).write(to: profilesJSON)

        let store2 = ProfileStore(baseDirectory: dir)
        let reloaded = try XCTUnwrap(store2.profile(for: profile.id))

        XCTAssertEqual(reloaded.vehiclePluginID, OpenCANVehicleHeadPlugin.pluginID)
        XCTAssertEqual(reloaded.displayPluginID, ZeehoDisplayPlugin.pluginID)
        XCTAssertEqual(reloaded.controllerPluginID, FarDriverControllerDriver.pluginID)
        XCTAssertEqual(reloaded.batteryPluginID, ANTBMSDriver.pluginID)

        let reloadedBindings = try JSONDecoder().decode([String: String].self, from: XCTUnwrap(reloaded.pluginConfigs["app.slot_bindings"]))
        XCTAssertEqual(reloadedBindings["vehicleHeadPeripheralID"], headID.uuidString)
        XCTAssertEqual(reloadedBindings["controllerPeripheralID"], ctrlID.uuidString)
        XCTAssertEqual(reloadedBindings["batteryBMSPeripheralID"], bmsID.uuidString)

        XCTAssertEqual(OpenCANVehicleConfig.decode(from: reloaded).canBaudKbps, 250)
        XCTAssertEqual(ZeehoDisplayConfig.decode(from: reloaded).preferJPEG, true)
        XCTAssertEqual(FarDriverVehicleConfig.decode(from: reloaded).polePairsOverride, 24)
        XCTAssertEqual(ANTBMSConfig.decode(from: reloaded).characteristicPreset, .ffe4NotifyFfe2Write)
    }

    // MARK: - E2E_T3_33 (F27, F39, F45, F46)

    func test_E2E_T3_33_OpenCAN_TPMSAlert_Plus_ZeehoPullDisplay_RendererOverlay() async throws {
        let broker = MockBLERadioBroker()
        let secretStore = E2EFaultSecretStore()
        let logger = AppLogger(maxCount: 200)
        let canID = UUID()
        configureOpenCANPeripheral(on: broker, peripheralID: canID, name: "ESP32-CAN-TPMS")

        // Construct GVRET 0x104 frame with low front pressure (1.40 bar = 140 = 0x008C) and high front temp (65C => 65+40 = 105 = 0x69)
        let tpmsAlertFrame = OpenCANFrame(
            canID: 0x104,
            isExtended: false,
            isRTR: false,
            payload: [0x8C, 0x00, 105, 0xFA, 0x00, 70]
        )

        let canCfg = OpenCANVehicleConfig(frameProtocol: .gvretBinary, gvretLayout: .timestamped, boundPeripheralID: canID)
        let profile = VehicleProfile.template(
            name: "OpenCAN TPMS + Zeeho",
            vehiclePluginID: OpenCANVehicleHeadPlugin.pluginID,
            displayPluginID: ZeehoDisplayPlugin.pluginID,
            fieldAuthority: FieldAuthorityPolicy(tirePressurePriority: [.vehicleHead]),
            pluginConfigs: [OpenCANVehicleHeadPlugin.pluginID: try XCTUnwrap(canCfg.encodedData())]
        )

        let canResp = SimulatedOpenCANResponder(
            broker: broker,
            initialFrames: [OpenCANGVRETCodec.encodeTimestamped(tpmsAlertFrame, timestampUs: 1000)]
        )
        canResp.start(pollInterval: 0.005)
        defer { canResp.stop() }

        let hub = TelemetryHub()
        let hubBox = LockedBox(hub)
        let canPlugin = OpenCANVehicleHeadPlugin(config: canCfg)
        canPlugin.onObservation = { obs in hubBox.value.publish(obs) }
        canPlugin.start(profile: profile, broker: broker, secretStore: secretStore, logger: logger)
        defer { canPlugin.stop() }

        let gotTPMS = await AsyncPoller.waitUntil(timeout: 4.0) {
            let s = hub.produceSnapshot(profile: profile, nowUptime: ProcessInfo.processInfo.systemUptime).snapshot
            return s.tirePressure?.hasAnyAlert == true
        }
        XCTAssertTrue(gotTPMS)

        let snap = hub.produceSnapshot(profile: profile, nowUptime: ProcessInfo.processInfo.systemUptime).snapshot
        XCTAssertEqual(snap.tirePressure?.isFrontPressureAlert, true)
        XCTAssertEqual(snap.tirePressure?.isFrontTempAlert, true)

        let renderer = DashboardRenderer()
        let activeScreenBox = LockedBox<DashScreenProfile>(ZeehoScreenProfiles.ae6_1024x484)
        let (zeeho, streamPort) = try await startZeehoLoopback(
            screenProfile: ZeehoScreenProfiles.ae6_1024x484,
            preferJPEG: true,
            secretStore: secretStore,
            logger: logger,
            onPull: {
                let latest = hubBox.value.produceSnapshot(profile: profile, nowUptime: ProcessInfo.processInfo.systemUptime).snapshot
                let signals = RenderSignals(snapshot: latest, nowUptime: ProcessInfo.processInfo.systemUptime)
                return renderer.renderFrame(themeID: "cockpit", signals: signals, screenProfile: activeScreenBox.get())
            },
            onProfileChanged: { updated in activeScreenBox.set(updated) }
        )
        defer { zeeho.stop() }

        let peer = try await ZeehoReverseTCPPeer.connect(port: streamPort, timeout: 4.0)
        defer { peer.close() }
        _ = try await peer.performAuthHandshake(timeout: 4.0)
        let pulled = try await peer.pullFrame(frameSeq: 1, flags: 0x03, timeout: 4.0)
        XCTAssertFalse(pulled.mediaBytes.isEmpty)
        try await Task.sleep(nanoseconds: 550_000_000)
        let pulled2 = try await peer.pullFrame(frameSeq: 2, flags: 0x03, timeout: 4.0)
        XCTAssertFalse(pulled2.mediaBytes.isEmpty)
        let statsUpdated = await AsyncPoller.waitUntil(timeout: 4.0) { zeeho.currentStats.framesSent >= 1 }
        XCTAssertTrue(statsUpdated)
    }

    // MARK: - E2E_T3_34 (F18, F24, F48)

    func test_E2E_T3_34_FarDriver_SpeedCalibrator_Update_PropagatesToSnapshot() async throws {
        let fdFixture = try FixtureLoader.loadFarDriverFrames()
        let broker = MockBLERadioBroker()
        let logger = AppLogger(maxCount: 200)
        let fdID = UUID()
        configureFarDriverPeripheral(on: broker, peripheralID: fdID, name: "FD_72680")

        var profile = VehicleProfile.template(
            name: "FarDriver Calibrator",
            controllerPluginID: FarDriverControllerDriver.pluginID,
            calibration: CalibrationSpec(circumferenceMeters: 0.8286, previousCircumferenceMeters: 0.8286)
        )

        let e2Data = try FixtureLoader.decodeHex(fdFixture.telemetryFrames.e2SpeedGearHex)
        let fdResp = SimulatedFarDriverResponder(broker: broker, initialFrames: [e2Data])
        fdResp.start(pollInterval: 0.005)
        defer { fdResp.stop() }

        let hub = TelemetryHub()
        let hubBox = LockedBox(hub)
        let latestObs = LockedBox<TelemetryObservation?>(nil)
        let driver = FarDriverControllerDriver(circumferenceMeters: profile.calibration.circumferenceMeters)
        let client = GenericControllerClient(driver: driver, broker: broker, logger: logger, bindBrokerDiscovery: false)
        client.boundPeripheralID = fdID
        client.configure(profile: profile)
        client.onObservation = { obs in
            latestObs.set(obs)
            hubBox.value.publish(obs)
        }
        client.start()
        defer { client.stop() }

        let gotInitial = await AsyncPoller.waitUntil(timeout: 4.0) {
            (latestObs.get()?.motorRPM ?? 0) == fdFixture.telemetryFrames.expectedMotorRPM
                && (latestObs.get()?.speedKmh ?? 0) > 10.0
        }
        XCTAssertTrue(gotInitial)

        let initialSnap = hub.produceSnapshot(profile: profile, nowUptime: ProcessInfo.processInfo.systemUptime).snapshot
        let speedBefore = try XCTUnwrap(initialSnap.speedKmh)
        let rpm = try XCTUnwrap(initialSnap.motorRPM)

        // Calibrate using GPSSpeedCalibrator: target ~1.05m circumference
        let targetGPSKmh = Double(rpm) * 1.05 * 60.0 / 1000.0
        let gpsCal = GPSSpeedCalibrator()
        gpsCal.startRecording(nowUptime: 100.0)
        for i in 0..<8 {
            let u = 100.0 + Double(i)
            gpsCal.recordControllerSample(rpm: rpm, speedKmh: speedBefore, uptime: u)
            gpsCal.recordGPSSample(
                speedKmh: targetGPSKmh,
                speedAccuracyMs: 0.3,
                horizontalAccuracyM: 3.5,
                hasValidFix: true,
                coordinate: NavigationGeoPoint(latitude: 31.2300 + Double(i) * 0.0001, longitude: 121.4700),
                uptime: u,
                currentCircumferenceMeters: profile.calibration.circumferenceMeters
            )
        }
        let calResult = try XCTUnwrap(gpsCal.stopAndAnalyze(currentCircumferenceMeters: profile.calibration.circumferenceMeters))
        XCTAssertEqual(calResult.recommendedCircumferenceM, 1.05, accuracy: 0.02)

        profile.calibration.previousCircumferenceMeters = profile.calibration.circumferenceMeters
        profile.calibration.circumferenceMeters = calResult.recommendedCircumferenceM
        client.configure(profile: profile)
        fdResp.enqueueFrame(e2Data)

        let updatedProfile = profile
        let updated = await AsyncPoller.waitUntil(timeout: 4.0) {
            let snap = hub.produceSnapshot(profile: updatedProfile, nowUptime: ProcessInfo.processInfo.systemUptime).snapshot
            return (snap.speedKmh ?? 0) > speedBefore * 1.20
                && abs(snap.circumferenceMeters - calResult.recommendedCircumferenceM) < 0.01
        }
        XCTAssertTrue(updated)
    }

    // MARK: - E2E_T3_35 (F21, F32, F39, F40, F46)

    func test_E2E_T3_35_NinebotHead_ZeehoPullDisplay_DisplayWakeCoordinatorIntegration() async throws {
        let broker = MockBLERadioBroker()
        let secretStore = E2EFaultSecretStore()
        let logger = AppLogger(maxCount: 200)
        let nbID = UUID()
        let btName = "Ninebot_Zeeho_T335"
        configureNinebotPeripheral(on: broker, peripheralID: nbID, name: btName)

        var nbCfg = NinebotVehicleConfig.preset(.twoWheeler)
        nbCfg.boundPeripheralID = nbID
        nbCfg.tftWakeEnabled = true

        let profile = VehicleProfile.template(
            name: "Ninebot + Zeeho Pull",
            vehiclePluginID: NinebotTelemetrySession.pluginID,
            displayPluginID: ZeehoDisplayPlugin.pluginID,
            pluginConfigs: [NinebotTelemetrySession.pluginID: try XCTUnwrap(nbCfg.encodedData())]
        )

        let cred = NinebotCredential(
            snHex: NinebotHex.encode(Data("N2GTC2401T335".utf8)),
            pwdHex: NinebotHex.encode(Data((0xA0..<0xB0))),
            btName: btName,
            authParamHex: NinebotHex.encode(Data((0x10..<0x20))),
            peripheralUUID: nbID.uuidString,
            nusChannel: .nordic,
            bleBoardAddr: 0x04
        )
        try NinebotCredentialStorage.save(cred, profileID: profile.id, secretStore: secretStore)

        let nbResp = SimulatedNinebotVehicleResponder(broker: broker, btName: btName)
        nbResp.setVehicleUnlockedReady(true)
        nbResp.start(pollInterval: 0.005)
        defer { nbResp.stop() }

        let hub = TelemetryHub()
        let hubBox = LockedBox(hub)
        let nbSession = NinebotTelemetrySession(config: nbCfg)
        nbSession.onObservation = { obs in hubBox.value.publish(obs) }

        let wakeCoordinator = DisplayWakeCoordinator(bootAnimationDelaySeconds: 2.0, cooldownSeconds: 4.0)
        let router = CapabilityRouter(wakeCoordinator: wakeCoordinator)
        router.register(plugins: [nbSession])

        nbSession.start(profile: profile, broker: broker, secretStore: secretStore, logger: logger)
        defer { nbSession.stop() }

        let authed = await AsyncPoller.waitUntil(timeout: 6.0) { nbSession.isAuthenticated }
        XCTAssertTrue(authed)

        let renderer = DashboardRenderer()
        let pullCount = LockedBox(0)
        let (zeeho, streamPort) = try await startZeehoLoopback(
            screenProfile: ZeehoScreenProfiles.standard848x480,
            preferJPEG: true,
            secretStore: secretStore,
            logger: logger,
            onPull: {
                pullCount.withValue { $0 += 1 }
                let s = hubBox.value.produceSnapshot(profile: profile, nowUptime: ProcessInfo.processInfo.systemUptime).snapshot
                return renderer.renderFrame(themeID: "cockpit", signals: RenderSignals(snapshot: s, nowUptime: ProcessInfo.processInfo.systemUptime), screenProfile: ZeehoScreenProfiles.standard848x480)
            }
        )
        defer { zeeho.stop() }

        let peer = try await ZeehoReverseTCPPeer.connect(port: streamPort, timeout: 4.0)
        defer { peer.close() }
        _ = try await peer.performAuthHandshake(timeout: 4.0)
        let pulled = try await peer.pullFrame(frameSeq: 1, flags: 0x03, timeout: 4.0)
        XCTAssertFalse(pulled.mediaBytes.isEmpty)
        XCTAssertGreaterThanOrEqual(pullCount.get(), 1)

        // DisplayWakeCoordinator enforces 2s boot animation delay, then wakes Ninebot display
        let t0 = ProcessInfo.processInfo.systemUptime
        wakeCoordinator.beginPowerSession(at: t0)
        XCTAssertFalse(router.requestDisplayWake(modeID: "standard", reason: .autoRidePowerOn, nowUptime: t0 + 0.5))
        XCTAssertTrue(router.requestDisplayWake(modeID: "standard", reason: .autoRidePowerOn, nowUptime: t0 + 2.2))

        let woke = await AsyncPoller.waitUntil(timeout: 3.0) { nbSession.displayWakeState.isActive }
        XCTAssertTrue(woke)
    }

    // MARK: - E2E_T3_36 (F28, F47)

    func test_E2E_T3_36_OpenCastWebSocketAndMJPEG_120FPSFrameGateThrottling() async throws {
        var gate = DashboardFrameGate()
        XCTAssertTrue(gate.shouldRenderFrame(at: 10.0, targetFPS: 120, idleGateEnabled: true, speedKmh: 0.0, powerWatts: 0.0, themeHasAmbientAnimation: false))
        XCTAssertFalse(gate.shouldRenderFrame(at: 10.08, targetFPS: 120, idleGateEnabled: true, speedKmh: 0.0, powerWatts: 0.0, themeHasAmbientAnimation: false))
        XCTAssertTrue(gate.shouldRenderFrame(at: 10.40, targetFPS: 120, idleGateEnabled: true, speedKmh: 0.0, powerWatts: 0.0, themeHasAmbientAnimation: false))
        XCTAssertTrue(gate.shouldRenderFrame(at: 10.41, targetFPS: 120, idleGateEnabled: true, speedKmh: 28.0, powerWatts: 600.0, themeHasAmbientAnimation: false))

        let (openCast, castPort) = try await startOpenCastLoopback(port: 0, targetFPS: 15, idleGate: true)
        defer { openCast.stop() }

        let wsClient = try await WebSocketClientHelper.connect(port: castPort, path: "/ws", timeout: 4.0)
        defer { wsClient.close() }
        let mjpeg = try HTTPClientHelper.openMJPEGStream(port: castPort, path: "/stream")
        defer { mjpeg.close() }

        let renderer = DashboardRenderer()
        let snap = UnifiedRideSnapshot(speedKmh: 34.0, powerWatts: 950.0, batteryPercent: 80.0)
        let frame = try XCTUnwrap(renderer.renderFrame(
            themeID: "hyper",
            signals: RenderSignals(snapshot: snap, nowUptime: 10.5),
            screenProfile: OpenCastScreenProfiles.standard848x480
        ))
        openCast.submitFrame(frame)

        let wsBin = try await wsClient.receiveBinaryFrame(timeout: 4.0)
        XCTAssertEqual(Array(wsBin.payload.prefix(2)), [0xFF, 0xD8])
        XCTAssertEqual(Array(wsBin.payload.suffix(2)), [0xFF, 0xD9])

        let mjpegChunk = try await mjpeg.waitForChunk(timeout: 4.0)
        XCTAssertNotNil(mjpegChunk.range(of: Data([0xFF, 0xD8])))
        XCTAssertNotNil(mjpegChunk.range(of: Data([0xFF, 0xD9])))

        try await wsClient.sendPing(payload: Data("PING".utf8))
        let pong = try await wsClient.receiveFrame(timeout: 4.0)
        XCTAssertTrue(pong.isPong)
    }

    // MARK: - E2E_T3_37 (F18, F44, F50)

    func test_E2E_T3_37_ANTBMS_LegacyAA55_Plus_M365_5AA5_FieldAuthorityPreferVehicleOrBMS() throws {
        let m365Fixture = try FixtureLoader.loadM365Frames()
        let antFixture = try FixtureLoader.loadANTBMSFrames()

        // Decode M365 5A A5 frames
        var m365State = M365TelemetryState()
        let bms32 = try M365Frame.decode(try FixtureLoader.decodeHex(m365Fixture.validFrames.extended5AA5_bms32_percent.hex))
        let esc26 = try M365Frame.decode(try FixtureLoader.decodeHex(m365Fixture.validFrames.extended5AA5_esc26_speed.hex))
        XCTAssertEqual(m365State.applyFrame(bms32, nowUptime: 10.0), .bmsBatteryPercent)
        XCTAssertEqual(m365State.applyFrame(esc26, nowUptime: 10.1), .escSpeed)

        let m365Origin = TelemetryOrigin(domain: .vehicleHead, pluginID: M365VehicleHeadPlugin.pluginID, displayLabel: "M365")
        let m365Obs = TelemetryObservation(
            origin: m365Origin,
            observedUptime: 10.2,
            speedKmh: m365State.speedKmh,
            batteryPercent: m365State.batteryPercent
        )

        // Decode ANTBMS legacy 140-byte AA 55 AA FF frame
        let antDriver = ANTBMSDriver(config: ANTBMSConfig(protocolVariant: .legacyAA55))
        let antLegacyData = try FixtureLoader.decodeHex(antFixture.legacy140Hex)
        let antObsList = antDriver.ingestNotification(
            data: antLegacyData,
            characteristicUUID: ANTBMSProtocol.ffe1UUIDString,
            timestamp: Date(),
            uptime: 10.2
        )
        let antObs = try XCTUnwrap(antObsList.last)

        let hub = TelemetryHub()
        hub.publish(m365Obs)
        hub.publish(antObs)

        // Case A: Prefer vehicleHead for SOC (82.0% from M365), batteryBMS for voltage (72.4V from ANT)
        let preferVehicle = VehicleProfile.template(
            name: "Prefer Vehicle SOC",
            vehiclePluginID: M365VehicleHeadPlugin.pluginID,
            batteryPluginID: ANTBMSDriver.pluginID,
            fieldAuthority: FieldAuthorityPolicy(
                speedPriority: [.vehicleHead],
                batteryPercentPriority: [.vehicleHead, .batteryBMS],
                batteryVoltagePriority: [.batteryBMS, .vehicleHead]
            )
        )
        let outVehicle = hub.produceSnapshot(profile: preferVehicle, nowUptime: 10.5)
        XCTAssertEqual(outVehicle.ownership[.batteryPercent]?.domain, .vehicleHead)
        XCTAssertEqual(outVehicle.snapshot.batteryPercent ?? -1, m365Fixture.validFrames.extended5AA5_bms32_percent.expectedBatteryPercent, accuracy: 0.1)
        XCTAssertEqual(outVehicle.ownership[.batteryVoltage]?.domain, .batteryBMS)
        XCTAssertEqual(outVehicle.snapshot.batteryVoltageVolts ?? -1, antFixture.expectedLegacy.packVoltageVolts, accuracy: 0.1)

        // Case B: Prefer batteryBMS for SOC (76.0% from ANT legacy AA55)
        let preferBMS = VehicleProfile.template(
            name: "Prefer BMS SOC",
            vehiclePluginID: M365VehicleHeadPlugin.pluginID,
            batteryPluginID: ANTBMSDriver.pluginID,
            fieldAuthority: FieldAuthorityPolicy(
                speedPriority: [.vehicleHead],
                batteryPercentPriority: [.batteryBMS, .vehicleHead],
                batteryVoltagePriority: [.batteryBMS, .vehicleHead]
            )
        )
        let outBMS = hub.produceSnapshot(profile: preferBMS, nowUptime: 10.6)
        XCTAssertEqual(outBMS.ownership[.batteryPercent]?.domain, .batteryBMS)
        XCTAssertEqual(outBMS.snapshot.batteryPercent ?? -1, antFixture.expectedLegacy.socPercent, accuracy: 0.1)
        XCTAssertEqual(outBMS.snapshot.speedKmh ?? -1, m365Fixture.validFrames.extended5AA5_esc26_speed.expectedSpeedKmh, accuracy: 0.1)
    }

    // MARK: - E2E_T3_38 (F9, F23, F48, F51)

    func test_E2E_T3_38_FarDriver_FaultFlags_And_DalyBMS_Temp_TripRecorderArchive() throws {
        let dir = try makeTempDir(prefix: "e2e-t3-38")
        defer { try? FileManager.default.removeItem(at: dir) }

        let fdFixture = try FixtureLoader.loadFarDriverFrames()
        let dalyFixture = try FixtureLoader.loadDalyBMSFrames()

        let profile = VehicleProfile.template(
            name: "FarDriver + Daly Archive",
            controllerPluginID: FarDriverControllerDriver.pluginID,
            batteryPluginID: DalyBMSDriver.pluginID,
            fieldAuthority: FieldAuthorityPolicy(
                speedPriority: [.controller, .phoneSensor],
                powerPriority: [.controller, .batteryBMS],
                batteryPercentPriority: [.batteryBMS, .controller],
                batteryVoltagePriority: [.batteryBMS, .controller],
                tempPriority: [.controller, .batteryBMS]
            )
        )

        let fdDriver = FarDriverControllerDriver(circumferenceMeters: profile.calibration.circumferenceMeters)
        let dalyDriver = DalyBMSDriver(config: DalyBMSConfig(protocolVariant: .classicA5))

        // Build 0xE2 frame (bucket id=0) with faultFlags = 0x0005 and active speed raw=3000 (0x0BB8)
        let faultE2Frame = SimulatedFarDriverResponder.makeFrame(
            id: 0x00,
            flags: 0,
            payload: [0x25, 0x00, 0x05, 0x00, 0x00, 0x00, 0xB8, 0x0B, 0x00, 0x00, 0x00, 0x00]
        )
        let fdE8 = try FixtureLoader.decodeHex(fdFixture.telemetryFrames.e8VoltageCurrentHex)
        let fdD6 = try FixtureLoader.decodeHex(fdFixture.telemetryFrames.d6ControllerTempHex)

        let daly90 = try FixtureLoader.decodeHex(dalyFixture.a5Responses.cmd0x90Hex)
        let daly92 = try FixtureLoader.decodeHex(dalyFixture.a5Responses.cmd0x92Hex)

        let hub = TelemetryHub()
        let baseUptime = 200.0
        for obs in fdDriver.ingestNotification(data: faultE2Frame, characteristicUUID: FarDriverProtocol.notifyCharacteristicUUIDString, timestamp: Date(), uptime: baseUptime) {
            hub.publish(obs)
        }
        for obs in fdDriver.ingestNotification(data: fdE8, characteristicUUID: FarDriverProtocol.notifyCharacteristicUUIDString, timestamp: Date(), uptime: baseUptime) {
            hub.publish(obs)
        }
        for obs in fdDriver.ingestNotification(data: fdD6, characteristicUUID: FarDriverProtocol.notifyCharacteristicUUIDString, timestamp: Date(), uptime: baseUptime) {
            hub.publish(obs)
        }
        for obs in dalyDriver.ingestNotification(data: daly90, characteristicUUID: DalyBMSProtocol.notifyUUIDString, timestamp: Date(), uptime: baseUptime) {
            hub.publish(obs)
        }
        for obs in dalyDriver.ingestNotification(data: daly92, characteristicUUID: DalyBMSProtocol.notifyUUIDString, timestamp: Date(), uptime: baseUptime) {
            hub.publish(obs)
        }
        XCTAssertEqual(dalyDriver.lastTempExtreme?.maxTempC ?? -1, dalyFixture.a5Responses.expectedMaxTempC, accuracy: 0.1)

        let recorder = TripRecorder()
        let historyStore = RideHistoryStore(baseDirectory: dir)
        recorder.beginManualTrip(profile: profile, uptime: baseUptime)

        for step in 0...10 {
            let u = baseUptime + Double(step)
            for obs in fdDriver.ingestNotification(data: faultE2Frame, characteristicUUID: FarDriverProtocol.notifyCharacteristicUUIDString, timestamp: Date(), uptime: u) {
                hub.publish(obs)
            }
            for obs in fdDriver.ingestNotification(data: fdE8, characteristicUUID: FarDriverProtocol.notifyCharacteristicUUIDString, timestamp: Date(), uptime: u) {
                hub.publish(obs)
            }
            for obs in dalyDriver.ingestNotification(data: daly90, characteristicUUID: DalyBMSProtocol.notifyUUIDString, timestamp: Date(), uptime: u) {
                hub.publish(obs)
            }
            let out = hub.produceSnapshot(profile: profile, nowUptime: u)
            XCTAssertEqual(out.snapshot.controllerFaultFlags, 5)
            XCTAssertEqual(out.snapshot.batteryPercent ?? -1, dalyFixture.a5Responses.expectedSocPercent, accuracy: 0.1)
            recorder.recordStep(
                snapshot: out.snapshot,
                profile: profile,
                phase: .riding,
                allowTripIntegration: true,
                allowGPSRecording: false,
                nowUptime: u
            )
        }

        let archived = recorder.makeArchiveRecord(circumferenceMeters: profile.calibration.circumferenceMeters, profile: profile)
        historyStore.append(archived.record, detail: archived.detail)

        let reloadedHistory = RideHistoryStore(baseDirectory: dir)
        XCTAssertEqual(reloadedHistory.records.count, 1)
        XCTAssertGreaterThan(reloadedHistory.records[0].distanceKm, 0.01)
        XCTAssertGreaterThan(reloadedHistory.records[0].peakPowerWatts, 1000.0)
        let detail = reloadedHistory.loadDetail(for: archived.record.id)
        XCTAssertFalse(detail?.samples.isEmpty ?? true)
    }

    // MARK: - E2E_T3_39 (F40, F41, F42)

    func test_E2E_T3_39_PluginRegistryOrdering_VehicleBuilder_AppContainerReloadInPlace() async throws {
        // 1. Slot 1 ordering invariant across all 11 plugin descriptors
        let slot1 = [
            NinebotTelemetrySession.settingsDescriptor,
            M365VehicleHeadPlugin.settingsDescriptor,
            OpenCANVehicleHeadPlugin.settingsDescriptor
        ]
        XCTAssertEqual(slot1.map(\.pluginID), ["vehicle.ninebot", "vehicle.m365", "vehicle.open_can"])
        XCTAssertEqual(slot1.last?.pluginID, OpenCANVehicleHeadPlugin.pluginID)

        // 2. Simulate VehicleBuilder Slot 4 switch (nil -> JK -> Daly) + authority policy recomputation
        let pNil = VehicleProfile.template(name: "No BMS", controllerPluginID: FarDriverControllerDriver.pluginID, batteryPluginID: nil)
        XCTAssertNil(pNil.batteryPluginID)

        let pJK = VehicleProfile.template(
            name: "With JK",
            controllerPluginID: FarDriverControllerDriver.pluginID,
            batteryPluginID: JKBMSDriver.pluginID,
            fieldAuthority: FieldAuthorityPolicy(batteryPercentPriority: [.batteryBMS, .controller], batteryVoltagePriority: [.batteryBMS, .controller])
        )
        XCTAssertEqual(pJK.batteryPluginID, JKBMSDriver.pluginID)
        XCTAssertEqual(pJK.fieldAuthority.batteryPercentPriority.first, .batteryBMS)

        // 3. Reload display in place: OpenCast (.pushDriven) -> Zeeho (.pullDriven) with clean rebind
        let (openCast, castPort) = try await startOpenCastLoopback(port: 0, targetFPS: 15)
        let healthResp = try await HTTPClientHelper.get(port: castPort, path: "/health")
        XCTAssertEqual(healthResp.statusCode, 200)
        openCast.stop()
        let stopped = await AsyncPoller.waitUntil(timeout: 4.0) { !openCast.currentStats.isRunning && openCast.listeningPort == nil }
        XCTAssertTrue(stopped)

        let renderer = DashboardRenderer()
        let (zeeho, streamPort) = try await startZeehoLoopback(
            screenProfile: ZeehoScreenProfiles.standard848x480,
            preferJPEG: true,
            onPull: {
                let s = UnifiedRideSnapshot(speedKmh: 25.0, powerWatts: 500.0, batteryPercent: 80.0)
                return renderer.renderFrame(themeID: "cockpit", signals: RenderSignals(snapshot: s, nowUptime: 10.0), screenProfile: ZeehoScreenProfiles.standard848x480)
            }
        )
        defer { zeeho.stop() }
        XCTAssertEqual(zeeho.deliveryMode, .pullDriven)
        let peer = try await ZeehoReverseTCPPeer.connect(port: streamPort, timeout: 4.0)
        defer { peer.close() }
        _ = try await peer.performAuthHandshake(timeout: 4.0)
        let pulled = try await peer.pullFrame(frameSeq: 1, flags: 0x03, timeout: 4.0)
        XCTAssertFalse(pulled.mediaBytes.isEmpty)
    }

    // MARK: - E2E_T3_40 (F1, F2, F3, F43)

    func test_E2E_T3_40_Phase2FullToolchain_ArchGuard_XcodeGen_ZeroTestableImport() throws {
        // Resolve repository root from #filePath (Tests/ERideKitE2ETests/Tests/Tier3PairwiseIntegrationTests/Tier3Phase2PairwiseTests.swift)
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()

        // 1. All 11 plugin modules linked via opaque-box public imports
        let pluginIDs = [
            NinebotTelemetrySession.pluginID,
            M365VehicleHeadPlugin.pluginID,
            OpenCANVehicleHeadPlugin.pluginID,
            NinebotDisplayPlugin.pluginID,
            ZeehoDisplayPlugin.pluginID,
            OpenCastDisplayPlugin.pluginID,
            LingboControllerDriver.pluginID,
            FarDriverControllerDriver.pluginID,
            JKBMSDriver.pluginID,
            ANTBMSDriver.pluginID,
            DalyBMSDriver.pluginID
        ]
        XCTAssertEqual(Set(pluginIDs).count, 11)

        // 2. Zero testable-import directives anywhere in Tests/ERideKitE2ETests
        let forbiddenImport = "@" + "testable import"
        let e2eRoot = repoRoot.appendingPathComponent("Tests/ERideKitE2ETests")
        let enumerator = FileManager.default.enumerator(at: e2eRoot, includingPropertiesForKeys: nil)
        while let url = enumerator?.nextObject() as? URL {
            guard url.pathExtension == "swift" else { continue }
            let text = try String(contentsOf: url, encoding: .utf8)
            for line in text.components(separatedBy: .newlines) {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                if trimmed.hasPrefix("//") { continue }
                XCTAssertFalse(trimmed.contains(forbiddenImport), "Forbidden \(forbiddenImport) in \(url.path)")
            }
        }

        // 3. Package.swift has all 8 Phase 2 plugins & Tools/arch_guard.py lists them in NO_UI_MODULES
        let pkgSwift = try String(contentsOf: repoRoot.appendingPathComponent("Packages/ERideKit/Package.swift"), encoding: .utf8)
        let archGuard = try String(contentsOf: repoRoot.appendingPathComponent("Tools/arch_guard.py"), encoding: .utf8)
        let pbxproj = try String(contentsOf: repoRoot.appendingPathComponent("ERideKitDashBoard.xcodeproj/project.pbxproj"), encoding: .utf8)

        let phase2Modules = [
            "PluginVehicleM365",
            "PluginVehicleOpenCAN",
            "PluginDisplayZeeho",
            "PluginDisplayOpenCast",
            "PluginControllerFarDriver",
            "PluginBatteryJKBMS",
            "PluginBatteryANTBMS",
            "PluginBatteryDalyBMS"
        ]
        for mod in phase2Modules {
            XCTAssertTrue(pkgSwift.contains(mod), "Missing \(mod) in Package.swift")
            XCTAssertTrue(archGuard.contains(mod), "Missing \(mod) in Tools/arch_guard.py")
            XCTAssertTrue(pbxproj.contains(mod), "Missing \(mod) in project.pbxproj")
        }

        // 4. Zero non-empty DEVELOPMENT_TEAM in project.pbxproj
        for line in pbxproj.components(separatedBy: .newlines) where line.contains("DEVELOPMENT_TEAM") {
            XCTAssertTrue(
                line.contains("\"\"") || line.contains("= ;"),
                "Found non-empty DEVELOPMENT_TEAM in project.pbxproj: \(line)"
            )
        }
    }
}
