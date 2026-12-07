import Foundation
import XCTest
import ERideDomain
import ERideRadio
import ERideCore
import ERideRendering
import PluginVehicleM365
import PluginVehicleOpenCAN
import PluginDisplayZeeho
import PluginDisplayOpenCast
import PluginControllerFarDriver
import PluginBatteryJKBMS
import PluginBatteryANTBMS
import PluginBatteryDalyBMS
import E2ETestSupport

final class AreaA8Phase2PluginsTests: XCTestCase {

    // MARK: - F44: PluginVehicleM365 (5 Tests)

    func test_E2E_T1_F44_01_M365_55AA_TelemetryDecodeAndPowerOn() throws {
        let fixture = try FixtureLoader.loadM365Frames()
        var state = M365TelemetryState()

        let escB0Data = try FixtureLoader.decodeHex(fixture.validFrames.classic55AA_escB0.hex)
        let escB0Frame = try M365Frame.decode(escB0Data)
        let f1 = state.applyFrame(escB0Frame, nowUptime: 10.0)
        XCTAssertEqual(f1, .escMotorInfo)
        XCTAssertEqual(state.speedKmh ?? -1, fixture.validFrames.classic55AA_escB0.expectedSpeedKmh, accuracy: 0.05)
        XCTAssertEqual(state.batteryPercent ?? -1, fixture.validFrames.classic55AA_escB0.expectedBatteryPercent, accuracy: 0.1)
        XCTAssertEqual(state.controllerTempC ?? -1, fixture.validFrames.classic55AA_escB0.expectedControllerTempC, accuracy: 0.1)
        XCTAssertEqual(state.controllerGear, fixture.validFrames.classic55AA_escB0.expectedGear)
        XCTAssertEqual(state.odometerMeters, fixture.validFrames.classic55AA_escB0.expectedOdometerMeters)
        XCTAssertEqual(state.mainPowerOn, fixture.validFrames.classic55AA_escB0.expectedMainPowerOn)

        let bms34Data = try FixtureLoader.decodeHex(fixture.validFrames.classic55AA_bms34_voltage.hex)
        let bms34Frame = try M365Frame.decode(bms34Data)
        XCTAssertEqual(state.applyFrame(bms34Frame, nowUptime: 10.1), .bmsVoltage)
        XCTAssertEqual(state.batteryVoltageVolts ?? -1, fixture.validFrames.classic55AA_bms34_voltage.expectedBatteryVoltageVolts, accuracy: 0.05)

        let bms33Data = try FixtureLoader.decodeHex(fixture.validFrames.classic55AA_bms33_current.hex)
        let bms33Frame = try M365Frame.decode(bms33Data)
        XCTAssertEqual(state.applyFrame(bms33Frame, nowUptime: 10.2), .bmsCurrent)
        XCTAssertEqual(state.lineCurrentAmps ?? -1, fixture.validFrames.classic55AA_bms33_current.expectedLineCurrentAmps, accuracy: 0.05)
    }

    func test_E2E_T1_F44_02_M365_5AA5_VariantDecodeAndConfigPersistence() throws {
        let fixture = try FixtureLoader.loadM365Frames()
        var state = M365TelemetryState()

        let bms32Data = try FixtureLoader.decodeHex(fixture.validFrames.extended5AA5_bms32_percent.hex)
        let bms32Frame = try M365Frame.decode(bms32Data)
        XCTAssertEqual(bms32Frame.variant, .extended5AA5)
        XCTAssertEqual(state.applyFrame(bms32Frame, nowUptime: 11.0), .bmsBatteryPercent)
        XCTAssertEqual(state.batteryPercent ?? -1, fixture.validFrames.extended5AA5_bms32_percent.expectedBatteryPercent, accuracy: 0.1)

        let esc26Data = try FixtureLoader.decodeHex(fixture.validFrames.extended5AA5_esc26_speed.hex)
        let esc26Frame = try M365Frame.decode(esc26Data)
        XCTAssertEqual(esc26Frame.variant, .extended5AA5)
        XCTAssertEqual(state.applyFrame(esc26Frame, nowUptime: 11.1), .escSpeed)
        XCTAssertEqual(state.speedKmh ?? -1, fixture.validFrames.extended5AA5_esc26_speed.expectedSpeedKmh, accuracy: 0.05)

        let boundID = UUID()
        let cfg = M365VehicleConfig(
            frameVariant: .extended5AA5,
            pollIntervalMs: 320,
            autoConnect: false,
            pollBMS: false,
            boundPeripheralID: boundID,
            boundPeripheralName: "MIScooter_5AA5"
        )
        let encoded = try XCTUnwrap(cfg.encodedData())
        let profile = VehicleProfile.template(
            name: "M365 5AA5",
            vehiclePluginID: M365VehicleHeadPlugin.pluginID,
            pluginConfigs: [M365VehicleHeadPlugin.pluginID: encoded]
        )
        let decoded = M365VehicleConfig.decode(from: profile)
        XCTAssertEqual(decoded, cfg)
    }

    func test_E2E_T1_F44_03_M365_CommandGuardAllowsReadOnly0x20_0x21_0x22() throws {
        let fixture = try FixtureLoader.loadM365Frames()
        let policy = M365CommandGuardPolicy.readOnly

        for (name, hex) in fixture.readOnlyCommands {
            let cmd = try FixtureLoader.decodeHex(hex)
            XCTAssertTrue(
                policy.validateOutbound(cmd, permission: .readOnlyTelemetry).isAllowed,
                "Expected read-only M365 command \(name) to be allowed"
            )
        }

        for field in M365RegisterField.allCases {
            for variant in [M365FrameVariant.classic55AA, .extended5AA5] {
                let raw = field.makeReadFrame(variant: variant).encode()
                XCTAssertTrue(
                    policy.validateOutbound(raw, permission: .readOnlyTelemetry).isAllowed,
                    "Expected \(field.rawValue) (\(variant.rawValue)) to be allowed"
                )
            }
        }
    }

    func test_E2E_T1_F44_04_M365_MatchConfidencePrefersMIScooterAndBoundID() {
        let boundID = UUID()
        let plugin = M365VehicleHeadPlugin(config: M365VehicleConfig(boundPeripheralID: boundID))

        let boundPeriph = BLEDiscoveredPeripheral(
            id: boundID,
            name: "Scooter_Bound",
            rssi: -42,
            advertisedServiceUUIDs: [M365VehicleHeadPlugin.nordicServiceUUID]
        )
        XCTAssertEqual(plugin.matchConfidence(for: boundPeriph), 100)

        let miWithNordic = BLEDiscoveredPeripheral(
            id: UUID(),
            name: "MIScooter4200",
            rssi: -46,
            advertisedServiceUUIDs: [M365VehicleHeadPlugin.nordicServiceUUID]
        )
        XCTAssertEqual(plugin.matchConfidence(for: miWithNordic), 90)

        let miNoUUID = BLEDiscoveredPeripheral(
            id: UUID(),
            name: "M365_Pro",
            rssi: -50,
            advertisedServiceUUIDs: []
        )
        XCTAssertEqual(plugin.matchConfidence(for: miNoUUID), 75)

        let genericNordic = BLEDiscoveredPeripheral(
            id: UUID(),
            name: "UART_Bridge",
            rssi: -44,
            advertisedServiceUUIDs: [M365VehicleHeadPlugin.nordicServiceUUID]
        )
        XCTAssertEqual(plugin.matchConfidence(for: genericNordic), 0)
    }

    func test_E2E_T1_F44_05_M365_FullLifecycleWithMockBrokerAndSessionStartStop() async throws {
        let broker = MockBLERadioBroker()
        let headID = UUID()
        broker.simulateDiscover(BLEDiscoveredPeripheral(
            id: headID,
            name: "MIScooter4200",
            rssi: -44,
            advertisedServiceUUIDs: [M365VehicleHeadPlugin.nordicServiceUUID]
        ))
        broker.setSimulatedCharacteristics(
            [
                M365VehicleHeadPlugin.nordicServiceUUID: [
                    M365VehicleHeadPlugin.nordicWriteUUID,
                    M365VehicleHeadPlugin.nordicNotifyUUID
                ],
                "1800": [M365VehicleHeadPlugin.deviceNameUUID]
            ],
            supportsBothWriteModes: true,
            for: headID
        )

        let responder = SimulatedM365Responder(
            broker: broker,
            variant: .classic55AA,
            gattDeviceName: "MIScooter4200",
            speedKmh: 24.5,
            batteryPercent: 82,
            batteryVoltageVolts: 41.2,
            currentAmps: 12.5
        )
        responder.start(pollInterval: 0.01)
        defer { responder.stop() }

        let cfg = M365VehicleConfig(frameVariant: .classic55AA, pollIntervalMs: 120, autoConnect: true, pollBMS: true, boundPeripheralID: headID)
        let profile = VehicleProfile.template(
            name: "M365 Live",
            vehiclePluginID: M365VehicleHeadPlugin.pluginID,
            pluginConfigs: [M365VehicleHeadPlugin.pluginID: try XCTUnwrap(cfg.encodedData())]
        )

        let plugin = M365VehicleHeadPlugin(config: cfg)
        let obsBox = LockedBox<[TelemetryObservation]>([])
        plugin.onObservation = { obs in
            obsBox.withValue { $0.append(obs) }
        }

        plugin.start(profile: profile, broker: broker, secretStore: E2EFaultSecretStore(), logger: AppLogger(maxCount: 100))

        let received = await AsyncPoller.waitUntil(timeout: 4.0) {
            let t = plugin.latestTelemetry
            return plugin.isConnected
                && t.speedKmh != nil
                && t.batteryVoltageVolts != nil
                && t.batteryPercent != nil
                && !obsBox.get().isEmpty
        }
        XCTAssertTrue(received)
        XCTAssertTrue(responder.unexpectedWrites.isEmpty)
        XCTAssertEqual(plugin.latestTelemetry.speedKmh ?? -1, 24.5, accuracy: 0.1)
        XCTAssertEqual(plugin.latestTelemetry.batteryVoltageVolts ?? -1, 41.2, accuracy: 0.1)
        XCTAssertTrue(obsBox.get().contains(where: { $0.powerEvidence?.tier == .ignitionSwitched }))

        plugin.stop()
        let disconnected = await AsyncPoller.waitUntil(timeout: 4.0) {
            !plugin.isConnected && broker.leaseHolder(for: headID) == nil
        }
        XCTAssertTrue(disconnected)
    }

    // MARK: - F45: PluginVehicleOpenCAN (5 Tests)

    func test_E2E_T1_F45_01_OpenCAN_SLCANStandardAndExtendedFrames() throws {
        let fixture = try FixtureLoader.loadOpenCANFrames()
        let assembler = OpenCANFrameAssembler(frameProtocol: .slcan, gvretLayout: .auto)
        var state = OpenCANTelemetryState()
        let map = OpenCANSignalMap.standardLEVDefault

        let batch = Data((fixture.slcan.ignition100 + fixture.slcan.speed101 + fixture.slcan.battery102 + fixture.slcan.extendedSample).utf8)
        let frames = assembler.feed(batch)
        XCTAssertEqual(frames.count, 4)

        for frame in frames {
            state.applyFrame(frame, signalMap: map, defaultBigEndian: false, nowUptime: 10.0)
        }
        XCTAssertEqual(state.mainPowerOn, true)
        XCTAssertEqual(state.controllerGear, fixture.slcan.expectedGear)
        XCTAssertEqual(state.speedKmh ?? -1, fixture.slcan.expectedSpeedKmh, accuracy: 0.05)
        XCTAssertEqual(state.motorRPM, fixture.slcan.expectedMotorRPM)
        XCTAssertEqual(state.estimatedRangeKm ?? -1, fixture.slcan.expectedRangeKm, accuracy: 0.1)
        XCTAssertEqual(state.batteryVoltageVolts ?? -1, fixture.slcan.expectedBatteryVoltageVolts, accuracy: 0.1)
        XCTAssertEqual(state.lineCurrentAmps ?? -1, fixture.slcan.expectedLineCurrentAmps, accuracy: 0.1)
        XCTAssertEqual(state.batteryPercent ?? -1, fixture.slcan.expectedBatteryPercent, accuracy: 0.1)

        XCTAssertTrue(frames[3].isExtended)
        XCTAssertEqual(frames[3].canID, 0x18FF1001)
    }

    func test_E2E_T1_F45_02_OpenCAN_GVRETBinaryFramesAndTPMS() throws {
        let fixture = try FixtureLoader.loadOpenCANFrames()
        let assembler = OpenCANFrameAssembler(frameProtocol: .gvretBinary, gvretLayout: .auto)
        var state = OpenCANTelemetryState()
        let map = OpenCANSignalMap.standardLEVDefault

        let hexes = [
            fixture.gvret.timestampedIgnition100Hex,
            fixture.gvret.timestampedSpeed101Hex,
            fixture.gvret.timestampedTemp103Hex,
            fixture.gvret.timestampedTPMS104Hex,
            fixture.gvret.compactBattery102Hex
        ]
        var stream = Data()
        for hex in hexes {
            stream.append(try FixtureLoader.decodeHex(hex))
        }
        let frames = assembler.feed(stream)
        XCTAssertEqual(frames.count, 5)
        for frame in frames {
            state.applyFrame(frame, signalMap: map, defaultBigEndian: false, nowUptime: 20.0)
        }

        XCTAssertEqual(state.controllerTempC ?? -1, fixture.gvret.expectedControllerTempC, accuracy: 0.1)
        XCTAssertEqual(state.motorTempC ?? -1, fixture.gvret.expectedMotorTempC, accuracy: 0.1)
        XCTAssertEqual(state.controllerFaultFlags, fixture.gvret.expectedFaultFlags)
        XCTAssertEqual(state.tirePressure?.frontPressureBar ?? -1, fixture.gvret.expectedFrontTireBar, accuracy: 0.05)
        XCTAssertEqual(state.tirePressure?.rearPressureBar ?? -1, fixture.gvret.expectedRearTireBar, accuracy: 0.05)
    }

    func test_E2E_T1_F45_03_OpenCAN_Custom128BitUUIDAndNoCollisionWithReservedUUIDs() {
        let defaultPlugin = OpenCANVehicleHeadPlugin()
        XCTAssertTrue(defaultPlugin.linkProfile.writeCharacteristicUUIDs.isEmpty)
        XCTAssertEqual(defaultPlugin.linkProfile.serviceUUIDs, [OpenCANVehicleHeadPlugin.defaultServiceUUID])
        XCTAssertEqual(defaultPlugin.linkProfile.notifyCharacteristicUUIDs, [OpenCANVehicleHeadPlugin.defaultNotifyUUID])

        // Reserved UUIDs are rejected by validatedCustomUUID
        XCTAssertNil(OpenCANVehicleConfig.validatedCustomUUID("0000FFE0-0000-1000-8000-00805F9B34FB"))
        XCTAssertNil(OpenCANVehicleConfig.validatedCustomUUID("0000FFF0-0000-1000-8000-00805F9B34FB"))
        XCTAssertNil(OpenCANVehicleConfig.validatedCustomUUID("0000FF00-0000-1000-8000-00805F9B34FB"))
        XCTAssertNil(OpenCANVehicleConfig.validatedCustomUUID("6E400001-B5A3-F393-E0A9-E50E24DCCA9E"))
        XCTAssertNil(OpenCANVehicleConfig.validatedCustomUUID("6E400001-0000-0000-006E-696E65626F74"))

        // Valid custom 128-bit UUIDs are accepted
        let customSvc = "A1B2C3D4-E5F6-4789-ABCD-012345678901"
        let customNotify = "A1B2C3D4-E5F6-4789-ABCD-012345678902"
        let customCfg = OpenCANVehicleConfig(customServiceUUID: customSvc, customNotifyUUID: customNotify)
        let customPlugin = OpenCANVehicleHeadPlugin(config: customCfg)
        XCTAssertEqual(customPlugin.linkProfile.serviceUUIDs, [customSvc])
        XCTAssertEqual(customPlugin.linkProfile.notifyCharacteristicUUIDs, [customNotify])
    }

    func test_E2E_T1_F45_04_OpenCAN_ConfigPresetBaudAndEndiannessRoundTrip() throws {
        for baud in [125, 250, 500, 1000] {
            XCTAssertEqual(OpenCANVehicleConfig.validateBaudKbps(baud), baud)
        }
        XCTAssertEqual(OpenCANVehicleConfig.validateBaudKbps(333), OpenCANVehicleConfig.defaultBaudKbps)

        let cfg = OpenCANVehicleConfig(
            frameProtocol: .gvretBinary,
            gvretLayout: .compact,
            dbcPreset: .custom,
            canBaudKbps: 250,
            bigEndianSignals: true,
            autoConnect: false,
            boundPeripheralID: UUID(),
            boundPeripheralName: "ESP32-CAN-Custom",
            signalMap: OpenCANSignalMap.standardLEVDefault
        )
        let data = try XCTUnwrap(cfg.encodedData())
        let profile = VehicleProfile.template(
            name: "OpenCAN Custom",
            vehiclePluginID: OpenCANVehicleHeadPlugin.pluginID,
            pluginConfigs: [OpenCANVehicleHeadPlugin.pluginID: data]
        )
        let decoded = OpenCANVehicleConfig.decode(from: profile)
        XCTAssertEqual(decoded, cfg)
    }

    func test_E2E_T1_F45_05_OpenCAN_FullBrokerLifecycleAndIgnitionPowerEvidence() async throws {
        let fixture = try FixtureLoader.loadOpenCANFrames()
        let broker = MockBLERadioBroker()
        let headID = UUID()
        broker.simulateDiscover(BLEDiscoveredPeripheral(
            id: headID,
            name: "ESP32-OpenCAN",
            rssi: -43,
            advertisedServiceUUIDs: [OpenCANVehicleHeadPlugin.defaultServiceUUID]
        ))
        broker.setSimulatedCharacteristics(
            [
                OpenCANVehicleHeadPlugin.defaultServiceUUID: [OpenCANVehicleHeadPlugin.defaultNotifyUUID],
                "1800": [OpenCANVehicleHeadPlugin.deviceNameUUID]
            ],
            supportsBothWriteModes: false,
            for: headID
        )

        let responder = SimulatedOpenCANResponder(
            broker: broker,
            initialFrames: [
                Data(fixture.slcan.ignition100.utf8),
                Data(fixture.slcan.speed101.utf8),
                Data(fixture.slcan.battery102.utf8),
                try FixtureLoader.decodeHex(fixture.gvret.timestampedTPMS104Hex)
            ]
        )
        responder.start(pollInterval: 0.01)
        defer { responder.stop() }

        let cfg = OpenCANVehicleConfig(boundPeripheralID: headID)
        let profile = VehicleProfile.template(
            name: "OpenCAN Live",
            vehiclePluginID: OpenCANVehicleHeadPlugin.pluginID,
            pluginConfigs: [OpenCANVehicleHeadPlugin.pluginID: try XCTUnwrap(cfg.encodedData())]
        )
        let plugin = OpenCANVehicleHeadPlugin(config: cfg)
        let obsBox = LockedBox<[TelemetryObservation]>([])
        plugin.onObservation = { obs in obsBox.withValue { $0.append(obs) } }
        plugin.start(profile: profile, broker: broker, secretStore: E2EFaultSecretStore(), logger: AppLogger(maxCount: 100))
        defer { plugin.stop() }

        let ok = await AsyncPoller.waitUntil(timeout: 4.0) {
            let t = plugin.latestTelemetry
            return plugin.isConnected
                && t.speedKmh != nil
                && t.batteryVoltageVolts != nil
                && t.tirePressure?.hasSamples == true
        }
        XCTAssertTrue(ok)
        XCTAssertTrue(responder.unexpectedWrites.isEmpty)
        XCTAssertTrue(obsBox.get().contains(where: { $0.powerEvidence?.tier == .ignitionSwitched && $0.powerEvidence?.state == .on }))
    }

    // MARK: - F46: PluginDisplayZeeho (5 Tests)

    func test_E2E_T1_F46_01_Zeeho_DeliveryModePullDrivenAndLocalNetworkMatch() {
        let plugin = ZeehoDisplayPlugin()
        XCTAssertEqual(plugin.deliveryMode, .pullDriven)
        XCTAssertEqual(plugin.pluginID, "display.zeeho_pxc")

        let wifiCtx = LocalNetworkContext(wifiIP: "192.168.1.50", allIPv4Addresses: ["192.168.1.50"], hasCellular: false)
        let hotspotCtx = LocalNetworkContext(wifiIP: nil, fallbackIP: "172.20.10.2", allIPv4Addresses: ["172.20.10.2"], hasCellular: true)
        let blockedCtx169 = LocalNetworkContext(wifiIP: "192.168.169.10", allIPv4Addresses: ["192.168.169.10"], hasCellular: false)
        let blockedCtx49 = LocalNetworkContext(wifiIP: "192.168.49.10", allIPv4Addresses: ["192.168.49.10"], hasCellular: false)

        XCTAssertTrue(plugin.matchesNetworkContext(wifiCtx))
        XCTAssertTrue(plugin.matchesNetworkContext(hotspotCtx))
        XCTAssertFalse(plugin.matchesNetworkContext(blockedCtx169))
        XCTAssertFalse(plugin.matchesNetworkContext(blockedCtx49))
        XCTAssertEqual(ZeehoDisplayPlugin.suggestedTargetIP(for: wifiCtx), "192.168.1.1")
    }

    func test_E2E_T1_F46_02_Zeeho_UDP10930ProbeReachabilitySuccess() async throws {
        let responder = try ZeehoUDPProbeResponder(port: 0, behavior: .validAck(hwCaps: 0x0003))
        defer { responder.stop() }

        let cfg = ZeehoDisplayConfig(probePort: responder.actualPort, targetIPOverride: "127.0.0.1")
        let plugin = ZeehoDisplayPlugin(config: cfg, profileID: UUID(), secretStore: E2EFaultSecretStore(), logger: AppLogger(maxCount: 50))
        let reachable = await plugin.probeReachability(
            context: LocalNetworkContext(wifiIP: "127.0.0.1", allIPv4Addresses: ["127.0.0.1"]),
            config: nil
        )
        XCTAssertTrue(reachable)
        XCTAssertEqual(responder.receivedRequests.count, 1)
        XCTAssertGreaterThanOrEqual(responder.repliesSent, 1)
    }

    func test_E2E_T1_F46_03_Zeeho_RSA_HUIDHandshakeAndSecretRedaction() async throws {
        let secretStore = E2EFaultSecretStore()
        let logger = AppLogger(maxCount: 100)
        let profileID = UUID()
        let cfg = ZeehoDisplayConfig(probePort: 0, streamPort: 0, auxControlPort: 0, auxStatusPort: 0, targetIPOverride: "127.0.0.1", allowReusePort: true, preferJPEG: true)
        let plugin = ZeehoDisplayPlugin(config: cfg, profileID: profileID, secretStore: secretStore, logger: logger)

        plugin.start(config: DisplayStartConfig(
            localIP: "127.0.0.1",
            targetIP: "127.0.0.1",
            screenProfile: ZeehoScreenProfiles.ae6_1024x484,
            targetFPS: 30,
            idleFrameGateEnabled: false,
            allowReusePort: true,
            pluginConfigData: cfg.encodedData()
        ))
        defer { plugin.stop() }

        let bound = await AsyncPoller.waitUntil(timeout: 3.0) { plugin.listeningPorts != nil }
        XCTAssertTrue(bound)
        let streamPort = try XCTUnwrap(plugin.listeningPorts?.stream)

        let peer = try await ZeehoReverseTCPPeer.connect(port: streamPort, timeout: 4.0)
        defer { peer.close() }
        let huid = try await peer.performAuthHandshake(timeout: 4.0)
        XCTAssertFalse(huid.isEmpty)

        // HUID and RSA private key are persisted in SecretStoreProtocol & redacted in logs
        let storedHUID = secretStore.loadProfileSecret(profileID: profileID, pluginID: ZeehoDisplayPlugin.pluginID, key: ZeehoPXCIdentityManager.huidSecretKey)
        if case .loaded(let data) = storedHUID {
            XCTAssertEqual(String(data: data, encoding: .utf8), huid)
        } else {
            XCTFail("Expected HUID persisted in SecretStoreProtocol")
        }
        logger.log("Debug leak test huid=\(huid)", category: "STREAM")
        XCTAssertFalse(logger.exportText().contains(huid))
    }

    func test_E2E_T1_F46_04_Zeeho_0x10ScreenProfileNegotiationEmitsCallback() async throws {
        let fixture = try FixtureLoader.loadZeehoPXCFrames()
        let cfg = ZeehoDisplayConfig(probePort: 0, streamPort: 0, auxControlPort: 0, auxStatusPort: 0, targetIPOverride: "127.0.0.1", allowReusePort: true, preferJPEG: true)
        let plugin = ZeehoDisplayPlugin(config: cfg, profileID: UUID(), secretStore: E2EFaultSecretStore(), logger: AppLogger(maxCount: 50))
        let profilesBox = LockedBox<[DashScreenProfile]>([])
        plugin.onScreenProfileChanged = { prof in profilesBox.withValue { $0.append(prof) } }

        plugin.start(config: DisplayStartConfig(
            localIP: "127.0.0.1",
            targetIP: "127.0.0.1",
            screenProfile: ZeehoScreenProfiles.ae6_1024x484,
            targetFPS: 30,
            idleFrameGateEnabled: false,
            allowReusePort: true,
            pluginConfigData: cfg.encodedData()
        ))
        defer { plugin.stop() }

        let bound = await AsyncPoller.waitUntil(timeout: 3.0) { plugin.listeningPorts != nil }
        XCTAssertTrue(bound)
        let streamPort = try XCTUnwrap(plugin.listeningPorts?.stream)

        let peer = try await ZeehoReverseTCPPeer.connect(port: streamPort, timeout: 4.0)
        defer { peer.close() }
        _ = try await peer.performAuthHandshake(timeout: 4.0)

        let cap1Frame = try ZeehoPXCProtocol.decodeFrame(try FixtureLoader.decodeHex(fixture.capability848x480Hex))
        let cap1 = try XCTUnwrap(ZeehoPXCProtocol.decodeCapability(cap1Frame.payload))
        _ = try await peer.sendCapability(cap1, timeout: 4.0)

        let got848 = await AsyncPoller.waitUntil(timeout: 4.0) {
            plugin.currentScreenProfile.width == 848 && plugin.currentScreenProfile.height == 480
        }
        XCTAssertTrue(got848)

        let cap2Frame = try ZeehoPXCProtocol.decodeFrame(try FixtureLoader.decodeHex(fixture.capability1024x600Hex))
        let cap2 = try XCTUnwrap(ZeehoPXCProtocol.decodeCapability(cap2Frame.payload))
        _ = try await peer.sendCapability(cap2, timeout: 4.0)

        let got1024 = await AsyncPoller.waitUntil(timeout: 4.0) {
            plugin.currentScreenProfile.width == 1024 && plugin.currentScreenProfile.height == 600
        }
        XCTAssertTrue(got1024)
        XCTAssertTrue(profilesBox.get().contains(where: { $0.width == 848 && $0.height == 480 }))
        XCTAssertTrue(profilesBox.get().contains(where: { $0.width == 1024 && $0.height == 600 }))
    }

    func test_E2E_T1_F46_05_Zeeho_0x0072PullFrameRequestInvokesCallbackAndSendsFrame() async throws {
        let renderer = DashboardRenderer()
        let cfg = ZeehoDisplayConfig(probePort: 0, streamPort: 0, auxControlPort: 0, auxStatusPort: 0, targetIPOverride: "127.0.0.1", allowReusePort: true, preferJPEG: true)
        let plugin = ZeehoDisplayPlugin(config: cfg, profileID: UUID(), secretStore: E2EFaultSecretStore(), logger: AppLogger(maxCount: 50))
        let pullCount = LockedBox<Int>(0)
        let demandTrue = LockedBox<Bool>(false)

        plugin.onDemandChanged = { if $0 { demandTrue.set(true) } }
        plugin.onPullFrameRequested = {
            pullCount.withValue { $0 += 1 }
            let sig = RenderSignals(snapshot: UnifiedRideSnapshot(speedKmh: 44.0, powerWatts: 1100.0), nowUptime: ProcessInfo.processInfo.systemUptime)
            return renderer.renderFrame(themeID: "cockpit", signals: sig, screenProfile: plugin.currentScreenProfile)
        }

        plugin.start(config: DisplayStartConfig(
            localIP: "127.0.0.1",
            targetIP: "127.0.0.1",
            screenProfile: ZeehoScreenProfiles.standard848x480,
            targetFPS: 30,
            idleFrameGateEnabled: false,
            allowReusePort: true,
            pluginConfigData: cfg.encodedData()
        ))
        defer { plugin.stop() }

        let bound = await AsyncPoller.waitUntil(timeout: 3.0) { plugin.listeningPorts != nil }
        XCTAssertTrue(bound)
        let streamPort = try XCTUnwrap(plugin.listeningPorts?.stream)

        let peer = try await ZeehoReverseTCPPeer.connect(port: streamPort, timeout: 4.0)
        defer { peer.close() }
        _ = try await peer.performAuthHandshake(timeout: 4.0)

        let resp = try await peer.pullFrame(frameSeq: 7, flags: 0x03, timeout: 4.0)
        XCTAssertEqual(resp.frameSeq, 7)
        XCTAssertEqual(resp.codec, .jpeg)
        XCTAssertGreaterThan(resp.mediaBytes.count, 100)
        XCTAssertEqual(resp.mediaBytes.prefix(2), [0xFF, 0xD8])
        XCTAssertEqual(resp.mediaBytes.suffix(2), [0xFF, 0xD9])
        XCTAssertGreaterThanOrEqual(pullCount.get(), 1)
        XCTAssertTrue(demandTrue.get())
    }

    // MARK: - F47: PluginDisplayOpenCast (5 Tests)

    func test_E2E_T1_F47_01_OpenCast_DefaultPort8848AndPushDrivenMode() throws {
        let vectors = try FixtureLoader.loadOpenCastVectors()
        XCTAssertEqual(OpenCastDisplayConfig.defaultPort, vectors.defaultPort)
        XCTAssertNotEqual(OpenCastDisplayConfig.defaultPort, vectors.previewServerPort)

        let plugin = OpenCastDisplayPlugin()
        if case .pushDriven(let fps) = plugin.deliveryMode {
            XCTAssertEqual(fps, OpenCastDisplayConfig.defaultFPS)
        } else {
            XCTFail("Expected OpenCastDisplayPlugin to use .pushDriven mode")
        }

        XCTAssertTrue(plugin.matchesNetworkContext(LocalNetworkContext(wifiIP: "192.168.1.25")))
        XCTAssertFalse(plugin.matchesNetworkContext(LocalNetworkContext(wifiIP: "127.0.0.1")))
        XCTAssertFalse(plugin.matchesNetworkContext(LocalNetworkContext(wifiIP: "192.168.169.1")))
    }

    func test_E2E_T1_F47_02_OpenCast_HTTPMJPEGStreamReceivesSubmittedFrames() async throws {
        let renderer = DashboardRenderer()
        let cfg = OpenCastDisplayConfig(port: 0, screenProfileID: OpenCastScreenProfiles.standard848x480.id, targetFPS: 15, idleFrameGateEnabled: false, allowReusePort: true)
        let plugin = OpenCastDisplayPlugin(config: cfg)
        plugin.start(config: DisplayStartConfig(
            localIP: "127.0.0.1",
            targetIP: "127.0.0.1",
            screenProfile: OpenCastScreenProfiles.standard848x480,
            targetFPS: 15,
            idleFrameGateEnabled: false,
            allowReusePort: true,
            pluginConfigData: cfg.encodedData()
        ))
        defer { plugin.stop() }

        let bound = await AsyncPoller.waitUntil(timeout: 3.0) {
            plugin.listeningPort != nil && plugin.currentStats.isRunning && plugin.acceptsVideoFrames
        }
        XCTAssertTrue(bound)
        let port = try XCTUnwrap(plugin.listeningPort)

        let health = try await HTTPClientHelper.get(port: port, path: "/health")
        XCTAssertEqual(health.statusCode, 200)

        let mjpeg = try HTTPClientHelper.openMJPEGStream(port: port, path: "/stream")
        defer { mjpeg.close() }

        let frame = try XCTUnwrap(renderer.renderFrame(
            themeID: "cockpit",
            signals: RenderSignals(snapshot: UnifiedRideSnapshot(speedKmh: 38.0), nowUptime: 5.0),
            screenProfile: OpenCastScreenProfiles.standard848x480
        ))
        plugin.submitFrame(frame)

        let mjpegPart = try await mjpeg.waitForChunk(timeout: 4.0)
        XCTAssertGreaterThan(mjpegPart.count, 100)
        let partSep = Data([0x0D, 0x0A, 0x0D, 0x0A])
        let sepRange = try XCTUnwrap(mjpegPart.range(of: partSep))
        var jpegPayload = Data(mjpegPart[sepRange.upperBound...])
        if jpegPayload.suffix(2) == Data([0x0D, 0x0A]) {
            jpegPayload.removeLast(2)
        }
        XCTAssertEqual(jpegPayload.prefix(2), Data([0xFF, 0xD8]))
        XCTAssertEqual(jpegPayload.suffix(2), Data([0xFF, 0xD9]))

        let snapshotResp = try await HTTPClientHelper.get(port: port, path: "/frame.jpg")
        XCTAssertEqual(snapshotResp.statusCode, 200)
        XCTAssertEqual(snapshotResp.body.prefix(2), Data([0xFF, 0xD8]))
    }

    func test_E2E_T1_F47_03_OpenCast_RFC6455WebSocketUpgradeAndBinaryFrames() async throws {
        let vectors = try FixtureLoader.loadOpenCastVectors()
        for pair in vectors.websocketKeyPairs {
            XCTAssertEqual(OpenCastHTTPWebSocket.webSocketAcceptKey(for: pair.key), pair.expectedAccept)
        }

        let renderer = DashboardRenderer()
        let cfg = OpenCastDisplayConfig(port: 0, screenProfileID: OpenCastScreenProfiles.standard848x480.id, targetFPS: 15, idleFrameGateEnabled: false, allowReusePort: true)
        let plugin = OpenCastDisplayPlugin(config: cfg)
        plugin.start(config: DisplayStartConfig(
            localIP: "127.0.0.1",
            targetIP: "127.0.0.1",
            screenProfile: OpenCastScreenProfiles.standard848x480,
            targetFPS: 15,
            idleFrameGateEnabled: false,
            allowReusePort: true,
            pluginConfigData: cfg.encodedData()
        ))
        defer { plugin.stop() }

        let bound = await AsyncPoller.waitUntil(timeout: 3.0) { plugin.listeningPort != nil && plugin.acceptsVideoFrames }
        XCTAssertTrue(bound)
        let port = try XCTUnwrap(plugin.listeningPort)

        let ws = try await WebSocketClientHelper.connect(port: port, path: "/ws", timeout: 4.0)
        defer { ws.close() }

        let frame = try XCTUnwrap(renderer.renderFrame(
            themeID: "minimal",
            signals: RenderSignals(snapshot: UnifiedRideSnapshot(speedKmh: 27.0), nowUptime: 6.0),
            screenProfile: OpenCastScreenProfiles.standard848x480
        ))
        plugin.submitFrame(frame)

        let binary = try await ws.receiveBinaryFrame(timeout: 4.0)
        XCTAssertTrue(binary.isBinary)
        XCTAssertGreaterThan(binary.payload.count, 100)
        XCTAssertEqual(binary.payload.prefix(2), Data([0xFF, 0xD8]))
        XCTAssertEqual(binary.payload.suffix(2), Data([0xFF, 0xD9]))

        try await ws.sendPing(payload: Data("PING".utf8))
        let pong = try await ws.receiveFrame(timeout: 3.0)
        XCTAssertTrue(pong.isPong)
        XCTAssertEqual(pong.payload, Data("PING".utf8))

        try await ws.sendClose()
        let closeFrame = try await ws.receiveFrame(timeout: 3.0)
        XCTAssertTrue(closeFrame.isClose)
    }

    func test_E2E_T1_F47_04_OpenCast_ScreenProfilePresetAndRuntimeUpdate() async throws {
        XCTAssertEqual(OpenCastScreenProfiles.allPresets.count, 4)
        let custom = OpenCastScreenProfiles.makeCustomProfile(width: 1280, height: 720, maxFps: 45)
        XCTAssertEqual(custom.width, 1280)
        XCTAssertEqual(custom.height, 720)
        XCTAssertEqual(custom.maxFps, 45)

        let cfg = OpenCastDisplayConfig(port: 0, screenProfileID: OpenCastScreenProfiles.wide1024x600.id, targetFPS: 15, idleFrameGateEnabled: true, allowReusePort: true)
        let plugin = OpenCastDisplayPlugin(config: cfg)
        plugin.start(config: DisplayStartConfig(
            localIP: "127.0.0.1",
            targetIP: "127.0.0.1",
            screenProfile: OpenCastScreenProfiles.wide1024x600,
            targetFPS: 15,
            idleFrameGateEnabled: true,
            allowReusePort: true,
            pluginConfigData: cfg.encodedData()
        ))
        defer { plugin.stop() }

        let bound = await AsyncPoller.waitUntil(timeout: 3.0) { plugin.currentStats.isRunning }
        XCTAssertTrue(bound)
        XCTAssertEqual(plugin.currentScreenProfile.width, 1024)
        XCTAssertEqual(plugin.currentScreenProfile.height, 600)

        plugin.updateRuntime(targetFPS: 30, idleFrameGateEnabled: false)
        let updated = await AsyncPoller.waitUntil(timeout: 4.0) {
            plugin.currentConfig.targetFPS == 30 && !plugin.currentConfig.idleFrameGateEnabled
        }
        XCTAssertTrue(updated)
        XCTAssertEqual(plugin.deliveryMode, .pushDriven(targetFps: 30))
    }

    func test_E2E_T1_F47_05_OpenCast_CleanStopReleasesPortAndResetsStats() async throws {
        let cfg = OpenCastDisplayConfig(port: 0, screenProfileID: OpenCastScreenProfiles.compact480x272.id, targetFPS: 15, idleFrameGateEnabled: false, allowReusePort: false)
        let plugin = OpenCastDisplayPlugin(config: cfg)
        plugin.start(config: DisplayStartConfig(
            localIP: "127.0.0.1",
            targetIP: "127.0.0.1",
            screenProfile: OpenCastScreenProfiles.compact480x272,
            targetFPS: 15,
            idleFrameGateEnabled: false,
            allowReusePort: false,
            pluginConfigData: cfg.encodedData()
        ))

        let bound = await AsyncPoller.waitUntil(timeout: 3.0) { plugin.listeningPort != nil && plugin.currentStats.isRunning }
        XCTAssertTrue(bound)
        let port = try XCTUnwrap(plugin.listeningPort)

        plugin.stop()
        XCTAssertNil(plugin.listeningPort)
        XCTAssertFalse(plugin.currentStats.isRunning)
        XCTAssertFalse(plugin.acceptsVideoFrames)

        // Port must be immediately re-bindable after stop()
        let binder = try PortConflictBinder(port: port)
        XCTAssertEqual(binder.actualPort, port)
        binder.release()
    }

    // MARK: - F48: PluginControllerFarDriver (5 Tests)

    func test_E2E_T1_F48_01_FarDriver_0xAAFramesWithValidCRC16Decode() throws {
        let fixture = try FixtureLoader.loadFarDriverFrames()
        let driver = FarDriverControllerDriver(config: FarDriverVehicleConfig(), circumferenceMeters: 1.25)

        let hexes = [
            fixture.telemetryFrames.e2SpeedGearHex,
            fixture.telemetryFrames.e8VoltageCurrentHex,
            fixture.telemetryFrames.eePhaseCurrentHex,
            fixture.telemetryFrames.d6ControllerTempHex,
            fixture.telemetryFrames.f4MotorTempSocHex
        ]

        var allObs: [TelemetryObservation] = []
        for hex in hexes {
            let data = try FixtureLoader.decodeHex(hex)
            XCTAssertTrue(FarDriverProtocol.verifyCRC16(data))
            XCTAssertNotNil(FarDriverProtocol.parseFrame(data))
            allObs.append(contentsOf: driver.ingestNotification(
                data: data,
                characteristicUUID: FarDriverProtocol.notifyCharacteristicUUIDString,
                timestamp: Date(),
                uptime: 10.0
            ))
        }

        XCTAssertEqual(allObs.count, 5)
        XCTAssertEqual(allObs[0].motorRPM, fixture.telemetryFrames.expectedMotorRPM)
        XCTAssertEqual(allObs[0].controllerGear, fixture.telemetryFrames.expectedGear)
        XCTAssertEqual(allObs[1].busVoltageVolts ?? -1, fixture.telemetryFrames.expectedBusVoltageVolts, accuracy: 0.1)
        XCTAssertEqual(allObs[1].lineCurrentAmps ?? -1, fixture.telemetryFrames.expectedLineCurrentAmps, accuracy: 0.1)
        XCTAssertNotNil(allObs[2].phaseCurrentAmps)
        XCTAssertEqual(allObs[3].controllerTempC ?? -1, fixture.telemetryFrames.expectedControllerTempC, accuracy: 0.1)
        XCTAssertEqual(allObs[4].motorTempC ?? -1, fixture.telemetryFrames.expectedMotorTempC, accuracy: 0.1)
        XCTAssertEqual(allObs[4].batteryPercent ?? -1, fixture.telemetryFrames.expectedBatteryPercent, accuracy: 0.1)
    }

    func test_E2E_T1_F48_02_FarDriver_AutoParamSyncCapabilityEmission() throws {
        let fixture = try FixtureLoader.loadFarDriverFrames()
        let driver = FarDriverControllerDriver()
        let router = CapabilityRouter()
        let emitted = LockedBox<[AutoSyncedVehicleParams]>([])
        router.onAutoParamsDiscovered = { params in
            emitted.withValue { $0.append(params) }
        }
        router.register(plugins: [driver])

        for hex in [
            fixture.autoParamFrames.addr12PolePairsHex,
            fixture.autoParamFrames.addrA0ModelPrefixHex,
            fixture.autoParamFrames.addrD0GeometryHex
        ] {
            let data = try FixtureLoader.decodeHex(hex)
            _ = driver.ingestNotification(
                data: data,
                characteristicUUID: FarDriverProtocol.notifyCharacteristicUUIDString,
                timestamp: Date(),
                uptime: 20.0
            )
        }

        let list = emitted.get()
        XCTAssertEqual(list.count, 3)
        XCTAssertEqual(list.first(where: { $0.polePairs != nil })?.polePairs, fixture.autoParamFrames.expectedPolePairs)
        XCTAssertEqual(list.first(where: { $0.controllerModelName != nil })?.controllerModelName, fixture.autoParamFrames.expectedModelName)
        XCTAssertEqual(list.first(where: { $0.gearRatio != nil })?.gearRatio ?? -1, fixture.autoParamFrames.expectedGearRatio, accuracy: 0.01)
    }

    func test_E2E_T1_F48_03_FarDriver_CommandGuardAllowsReadOnlyKeepaliveOnly() throws {
        let fixture = try FixtureLoader.loadFarDriverFrames()
        let keepalive = try FixtureLoader.decodeHex(fixture.keepaliveCommandHex)

        let strictPolicy = FarDriverCommandGuardPolicy(allowKeepalive: false)
        XCTAssertFalse(strictPolicy.validateOutbound(keepalive, permission: .readOnlyTelemetry).isAllowed)

        let keepalivePolicy = FarDriverCommandGuardPolicy(allowKeepalive: true)
        XCTAssertTrue(keepalivePolicy.validateOutbound(keepalive, permission: .readOnlyTelemetry).isAllowed)
        XCTAssertFalse(keepalivePolicy.validateOutbound(keepalive, permission: .whitelistedDisplayControl).isAllowed)
    }

    func test_E2E_T1_F48_04_FarDriver_MatchConfidenceWhitelistAndBoundID() {
        let driver = FarDriverControllerDriver()
        let boundID = UUID()

        let bound = BLEDiscoveredPeripheral(id: boundID, name: "CustomName", rssi: -45, advertisedServiceUUIDs: [FarDriverProtocol.serviceUUIDString])
        XCTAssertEqual(driver.matchConfidence(for: bound, boundPeripheralID: boundID), 100)

        let wlWithFFE0 = BLEDiscoveredPeripheral(id: UUID(), name: "FD_72680", rssi: -45, advertisedServiceUUIDs: [FarDriverProtocol.serviceUUIDString])
        XCTAssertEqual(driver.matchConfidence(for: wlWithFFE0, boundPeripheralID: nil), 90)

        let wlNoUUID = BLEDiscoveredPeripheral(id: UUID(), name: "FARD_PRO", rssi: -50, advertisedServiceUUIDs: [])
        XCTAssertEqual(driver.matchConfidence(for: wlNoUUID, boundPeripheralID: nil), 80)

        let blindFFE0 = BLEDiscoveredPeripheral(id: UUID(), name: "Generic_UART", rssi: -45, advertisedServiceUUIDs: [FarDriverProtocol.serviceUUIDString])
        XCTAssertEqual(driver.matchConfidence(for: blindFFE0, boundPeripheralID: nil), 0)
    }

    func test_E2E_T1_F48_05_FarDriver_ConfigPolePairsAndCircumferenceCalculation() async throws {
        let fixture = try FixtureLoader.loadFarDriverFrames()
        let rpm = try XCTUnwrap(FarDriverProtocol.computeMotorRPM(measureSpeedRaw: 3000, polePairs: 20))
        XCTAssertEqual(rpm, 600)
        let speed = try XCTUnwrap(FarDriverProtocol.computeSpeedKmh(measureSpeedRaw: 3000, polePairs: 20, gearRatio: 1.0, circumferenceMeters: 1.25))
        XCTAssertEqual(speed, 45.0, accuracy: 0.1)

        let broker = MockBLERadioBroker()
        let ctrlID = UUID()
        broker.simulateDiscover(BLEDiscoveredPeripheral(id: ctrlID, name: "FD_72680", rssi: -44, advertisedServiceUUIDs: [FarDriverProtocol.serviceUUIDString]))
        broker.setSimulatedCharacteristics(
            [FarDriverProtocol.serviceUUIDString: [FarDriverProtocol.notifyCharacteristicUUIDString]],
            supportsBothWriteModes: true,
            for: ctrlID
        )

        let responder = SimulatedFarDriverResponder(
            broker: broker,
            initialFrames: [
                try FixtureLoader.decodeHex(fixture.telemetryFrames.e2SpeedGearHex),
                try FixtureLoader.decodeHex(fixture.telemetryFrames.e8VoltageCurrentHex)
            ]
        )
        responder.start(pollInterval: 0.01)
        defer { responder.stop() }

        let cfg = FarDriverVehicleConfig(autoConnect: true, pollIntervalMs: 200, polePairsOverride: 20)
        let driver = FarDriverControllerDriver(config: cfg, circumferenceMeters: 1.25)
        let client = GenericControllerClient(driver: driver, broker: broker)
        let obsBox = LockedBox<[TelemetryObservation]>([])
        client.onObservation = { obs in obsBox.withValue { $0.append(obs) } }
        client.start()
        defer { client.stop() }

        let ok = await AsyncPoller.waitUntil(timeout: 3.0) {
            obsBox.get().count >= 2 && driver.frameStats.validFrames >= 2
        }
        XCTAssertTrue(ok)
        XCTAssertEqual(obsBox.get().first?.motorRPM, 600)
        XCTAssertEqual(obsBox.get().first?.speedKmh ?? -1, 45.0, accuracy: 0.1)
    }

    // MARK: - F49: PluginBatteryJKBMS (5 Tests)

    func test_E2E_T1_F49_01_JKBMS_55AAEB90_0x02FrameDecode() throws {
        let fixture = try FixtureLoader.loadJKBMSFrames()
        let frame24Data = try FixtureLoader.decodeHex(fixture.cellInfo24SHex)
        let decoded24 = try XCTUnwrap(JKBMSProtocol.parseFrame(frame24Data, variant: .auto))
        guard case .cellInfo(let info24) = decoded24 else {
            XCTFail("Expected .cellInfo for 24S frame")
            return
        }
        XCTAssertEqual(info24.packVoltageVolts ?? -1, fixture.expected24S.packVoltageVolts, accuracy: 0.05)
        XCTAssertEqual(info24.dischargeCurrentAmps ?? -1, fixture.expected24S.dischargeCurrentAmps, accuracy: 0.05)
        XCTAssertEqual(info24.socPercent ?? -1, fixture.expected24S.socPercent, accuracy: 0.1)
        XCTAssertEqual(info24.temp1C ?? -1, fixture.expected24S.temp1C, accuracy: 0.1)
        XCTAssertEqual(info24.mosTempC ?? -1, fixture.expected24S.mosTempC, accuracy: 0.1)
        XCTAssertEqual(info24.deltaCellVoltageVolts ?? -1, fixture.expected24S.deltaCellVolts, accuracy: 0.002)
        XCTAssertEqual(info24.activeCellCount, fixture.expected24S.activeCellCount)

        let frame32Data = try FixtureLoader.decodeHex(fixture.cellInfo32SHex)
        let decoded32 = try XCTUnwrap(JKBMSProtocol.parseFrame(frame32Data, variant: .auto))
        guard case .cellInfo(let info32) = decoded32 else {
            XCTFail("Expected .cellInfo for 32S frame")
            return
        }
        XCTAssertEqual(info32.variant, .jk02_32s)
        XCTAssertEqual(info32.packVoltageVolts ?? -1, fixture.expected32S.packVoltageVolts, accuracy: 0.05)
        XCTAssertEqual(info32.dischargeCurrentAmps ?? -1, fixture.expected32S.dischargeCurrentAmps, accuracy: 0.05)
        XCTAssertEqual(info32.socPercent ?? -1, fixture.expected32S.socPercent, accuracy: 0.1)
        XCTAssertEqual(info32.activeCellCount, fixture.expected32S.activeCellCount)
    }

    func test_E2E_T1_F49_02_JKBMS_InitialHandshakeAndPoll0x96_0x97() throws {
        let fixture = try FixtureLoader.loadJKBMSFrames()
        let driver = JKBMSDriver()
        let handshakes = driver.initialHandshakeCommands()
        XCTAssertEqual(handshakes.count, 2)
        XCTAssertEqual(handshakes[0], try FixtureLoader.decodeHex(try XCTUnwrap(fixture.readCommands["queryDeviceInfo0x97Hex"])))
        XCTAssertEqual(handshakes[1], try FixtureLoader.decodeHex(try XCTUnwrap(fixture.readCommands["queryCellInfo0x96Hex"])))

        let poll = try XCTUnwrap(driver.pollCommand(nowUptime: 1.0))
        XCTAssertEqual(poll, JKBMSProtocol.queryCellInfo)

        let policy = JKBMSCommandGuardPolicy()
        for cmd in handshakes + [poll] {
            XCTAssertTrue(policy.validateOutbound(cmd, permission: .readOnlyTelemetry).isAllowed)
        }
    }

    func test_E2E_T1_F49_03_JKBMS_20ByteMTUChunkReassembly() throws {
        let fixture = try FixtureLoader.loadJKBMSFrames()
        let driver = JKBMSDriver()
        XCTAssertEqual(fixture.cellInfo24SMTUChunksHex.count, 15)

        var collected: [TelemetryObservation] = []
        for (idx, chunkHex) in fixture.cellInfo24SMTUChunksHex.enumerated() {
            let chunk = try FixtureLoader.decodeHex(chunkHex)
            let obs = driver.ingestNotification(
                data: chunk,
                characteristicUUID: JKBMSProtocol.notifyCharacteristicUUIDString,
                timestamp: Date(),
                uptime: 10.0 + Double(idx) * 0.01
            )
            if idx < fixture.cellInfo24SMTUChunksHex.count - 1 {
                XCTAssertTrue(obs.isEmpty, "Partial MTU chunk \(idx) should not emit premature observation")
            } else {
                collected.append(contentsOf: obs)
            }
        }

        XCTAssertEqual(collected.count, 1)
        XCTAssertEqual(collected.first?.batteryVoltageVolts ?? -1, fixture.expected24S.packVoltageVolts, accuracy: 0.05)
        XCTAssertEqual(collected.first?.batteryPercent ?? -1, fixture.expected24S.socPercent, accuracy: 0.1)
        XCTAssertEqual(collected.first?.lineCurrentAmps ?? -1, fixture.expected24S.dischargeCurrentAmps, accuracy: 0.05)
    }

    func test_E2E_T1_F49_04_JKBMS_MatchConfidenceJKWhitelistAndBoundID() {
        let driver = JKBMSDriver()
        let boundID = UUID()

        let bound = BLEDiscoveredPeripheral(id: boundID, name: "CustomJK", rssi: -45, advertisedServiceUUIDs: [JKBMSProtocol.serviceUUIDString])
        XCTAssertEqual(driver.matchConfidence(for: bound, boundPeripheralID: boundID), 100)

        let jkFFE0 = BLEDiscoveredPeripheral(id: UUID(), name: "JK-B2A24S20P", rssi: -45, advertisedServiceUUIDs: [JKBMSProtocol.serviceUUIDString])
        XCTAssertEqual(driver.matchConfidence(for: jkFFE0, boundPeripheralID: nil), 90)

        let jkNoUUID = BLEDiscoveredPeripheral(id: UUID(), name: "Jikong_SmartBMS", rssi: -48, advertisedServiceUUIDs: [])
        XCTAssertEqual(driver.matchConfidence(for: jkNoUUID, boundPeripheralID: nil), 80)

        let genericFFE0 = BLEDiscoveredPeripheral(id: UUID(), name: "Generic_FFE0", rssi: -42, advertisedServiceUUIDs: [JKBMSProtocol.serviceUUIDString])
        XCTAssertEqual(driver.matchConfidence(for: genericFFE0, boundPeripheralID: nil), 0)
    }

    func test_E2E_T1_F49_05_JKBMS_HostedByGenericBatteryClientIneligiblePower() async throws {
        let fixture = try FixtureLoader.loadJKBMSFrames()
        let broker = MockBLERadioBroker()
        let bmsID = UUID()
        broker.simulateDiscover(BLEDiscoveredPeripheral(
            id: bmsID,
            name: "JK-B2A24S",
            rssi: -43,
            advertisedServiceUUIDs: [JKBMSProtocol.serviceUUIDString]
        ))

        let responder = SimulatedJKBMSResponder(
            broker: broker,
            cellInfoFrame: try FixtureLoader.decodeHex(fixture.cellInfo24SHex),
            mtuChunkSize: 20
        )
        responder.start(pollInterval: 0.01)
        defer { responder.stop() }

        let driver = JKBMSDriver(config: JKBMSConfig(pollIntervalMs: 250))
        let client = GenericBatteryClient(driver: driver, broker: broker)
        let obsBox = LockedBox<[TelemetryObservation]>([])
        client.onObservation = { obs in obsBox.withValue { $0.append(obs) } }
        client.start()
        defer { client.stop() }

        let got = await AsyncPoller.waitUntil(timeout: 4.0) {
            obsBox.get().contains(where: { $0.batteryVoltageVolts != nil }) && driver.lastCellInfo != nil
        }
        XCTAssertTrue(got)
        XCTAssertTrue(responder.unexpectedWrites.isEmpty)
        let cellObs = try XCTUnwrap(obsBox.get().first(where: { $0.batteryVoltageVolts != nil }))
        XCTAssertEqual(cellObs.batteryVoltageVolts ?? -1, fixture.expected24S.packVoltageVolts, accuracy: 0.05)
        XCTAssertEqual(cellObs.batteryPercent ?? -1, fixture.expected24S.socPercent, accuracy: 0.1)
        for obs in obsBox.get() {
            XCTAssertEqual(obs.powerEvidence?.tier, .ineligible)
            XCTAssertEqual(obs.powerEvidence?.state, .unknown)
        }
    }

    // MARK: - F50: PluginBatteryANTBMS (5 Tests)

    func test_E2E_T1_F50_01_ANTBMS_7EA1_CRC16FrameDecode() throws {
        let fixture = try FixtureLoader.loadANTBMSFrames()
        let raw = try FixtureLoader.decodeHex(fixture.status7EA1Hex)
        XCTAssertTrue(ANTBMSProtocol.verify7EA1Response(raw))

        let driver = ANTBMSDriver(config: ANTBMSConfig(protocolVariant: .auto))
        let obs = driver.ingestNotification(
            data: raw,
            characteristicUUID: ANTBMSProtocol.ffe1UUIDString,
            timestamp: Date(),
            uptime: 10.0
        )
        XCTAssertEqual(obs.count, 1)
        XCTAssertEqual(driver.detectedProtocolVariant, .new7EA1)
        XCTAssertEqual(driver.lastStatus?.cellCount, fixture.expected7EA1.cellCount)
        XCTAssertEqual(obs[0].batteryVoltageVolts ?? -1, fixture.expected7EA1.packVoltageVolts, accuracy: 0.05)
        XCTAssertEqual(obs[0].lineCurrentAmps ?? -1, fixture.expected7EA1.dischargeCurrentAmps, accuracy: 0.05)
        XCTAssertEqual(obs[0].batteryPercent ?? -1, fixture.expected7EA1.socPercent, accuracy: 0.1)
        XCTAssertEqual(driver.lastStatus?.mosfetTempC ?? -1, fixture.expected7EA1.mosfetTempC ?? -99, accuracy: 0.1)
    }

    func test_E2E_T1_F50_02_ANTBMS_Legacy_AA55AAFF_140ByteFrameDecode() throws {
        let fixture = try FixtureLoader.loadANTBMSFrames()
        let raw = try FixtureLoader.decodeHex(fixture.legacy140Hex)
        XCTAssertEqual(raw.count, ANTBMSProtocol.legacyFrameLength)
        XCTAssertTrue(ANTBMSProtocol.verifyLegacyResponse(raw))

        let driver = ANTBMSDriver(config: ANTBMSConfig(protocolVariant: .auto))
        let obs = driver.ingestNotification(
            data: raw,
            characteristicUUID: ANTBMSProtocol.ffe1UUIDString,
            timestamp: Date(),
            uptime: 12.0
        )
        XCTAssertEqual(obs.count, 1)
        XCTAssertEqual(driver.detectedProtocolVariant, .legacyAA55)
        XCTAssertEqual(driver.lastStatus?.cellCount, fixture.expectedLegacy.cellCount)
        XCTAssertEqual(obs[0].batteryVoltageVolts ?? -1, fixture.expectedLegacy.packVoltageVolts, accuracy: 0.05)
        XCTAssertEqual(obs[0].lineCurrentAmps ?? -1, fixture.expectedLegacy.dischargeCurrentAmps, accuracy: 0.05)
        XCTAssertEqual(obs[0].batteryPercent ?? -1, fixture.expectedLegacy.socPercent, accuracy: 0.1)
    }

    func test_E2E_T1_F50_03_ANTBMS_CharacteristicPresetsCompatibleWithFirstWriteUUID() async throws {
        for preset in ANTBMSCharacteristicPreset.allCases {
            let drv = ANTBMSDriver(config: ANTBMSConfig(characteristicPreset: preset))
            XCTAssertEqual(drv.linkProfile.notifyCharacteristicUUIDs, [preset.notifyCharacteristicUUID])
            XCTAssertEqual(drv.linkProfile.writeCharacteristicUUIDs, [preset.writeCharacteristicUUID])
            XCTAssertEqual(drv.linkProfile.writeCharacteristicUUIDs.first, preset.writeCharacteristicUUID)
        }

        // End-to-end verification using .ffe4NotifyFfe2Write through GenericBatteryClient
        let broker = MockBLERadioBroker()
        let bmsID = UUID()
        let preset = ANTBMSCharacteristicPreset.ffe4NotifyFfe2Write
        broker.simulateDiscover(BLEDiscoveredPeripheral(id: bmsID, name: "ANT-BMS-FFE4", rssi: -45, advertisedServiceUUIDs: [ANTBMSProtocol.serviceUUIDString]))
        broker.setSimulatedCharacteristics(
            [ANTBMSProtocol.serviceUUIDString: [ANTBMSProtocol.ffe1UUIDString, ANTBMSProtocol.ffe2UUIDString, ANTBMSProtocol.ffe4UUIDString]],
            supportsBothWriteModes: true,
            for: bmsID
        )

        let responder = SimulatedANTBMSResponder(broker: broker, preset: preset)
        responder.start(pollInterval: 0.01)
        defer { responder.stop() }

        let driver = ANTBMSDriver(config: ANTBMSConfig(protocolVariant: .new7EA1, characteristicPreset: preset, pollIntervalMs: 250))
        let client = GenericBatteryClient(driver: driver, broker: broker)
        let obsBox = LockedBox<[TelemetryObservation]>([])
        client.onObservation = { obs in obsBox.withValue { $0.append(obs) } }
        client.start()
        defer { client.stop() }

        let ok = await AsyncPoller.waitUntil(timeout: 3.0) {
            !obsBox.get().isEmpty && !responder.recordedRequests.isEmpty
        }
        XCTAssertTrue(ok)
        XCTAssertTrue(responder.writeCharacteristicMismatches.isEmpty)
        XCTAssertTrue(responder.unexpectedWrites.isEmpty)
    }

    func test_E2E_T1_F50_04_ANTBMS_CommandGuardAllowsReadOnly7EA1AndDBDB() throws {
        let fixture = try FixtureLoader.loadANTBMSFrames()
        let policy = ANTBMSCommandGuardPolicy()
        for (name, hex) in fixture.readCommands {
            let cmd = try FixtureLoader.decodeHex(hex)
            XCTAssertTrue(
                policy.validateOutbound(cmd, permission: .readOnlyTelemetry).isAllowed,
                "Expected ANT BMS read command \(name) to be allowed"
            )
        }
    }

    func test_E2E_T1_F50_05_ANTBMS_MatchConfidenceANTWhitelistAndIneligiblePower() async throws {
        let driver = ANTBMSDriver()
        let boundID = UUID()
        XCTAssertEqual(driver.matchConfidence(for: BLEDiscoveredPeripheral(id: boundID, name: "Any", rssi: -45, advertisedServiceUUIDs: [ANTBMSProtocol.serviceUUIDString]), boundPeripheralID: boundID), 100)
        XCTAssertEqual(driver.matchConfidence(for: BLEDiscoveredPeripheral(id: UUID(), name: "ANT-BMS-24S", rssi: -45, advertisedServiceUUIDs: [ANTBMSProtocol.serviceUUIDString]), boundPeripheralID: nil), 90)
        XCTAssertEqual(driver.matchConfidence(for: BLEDiscoveredPeripheral(id: UUID(), name: "ANTBMS", rssi: -48, advertisedServiceUUIDs: []), boundPeripheralID: nil), 80)
        XCTAssertEqual(driver.matchConfidence(for: BLEDiscoveredPeripheral(id: UUID(), name: "Generic_FFE0", rssi: -40, advertisedServiceUUIDs: [ANTBMSProtocol.serviceUUIDString]), boundPeripheralID: nil), 0)

        let broker = MockBLERadioBroker()
        let bmsID = UUID()
        broker.simulateDiscover(BLEDiscoveredPeripheral(id: bmsID, name: "ANT-BLE-20S", rssi: -44, advertisedServiceUUIDs: [ANTBMSProtocol.serviceUUIDString]))
        let responder = SimulatedANTBMSResponder(broker: broker, preset: .ffe1Shared)
        responder.start(pollInterval: 0.01)
        defer { responder.stop() }

        let client = GenericBatteryClient(driver: driver, broker: broker)
        let obsBox = LockedBox<[TelemetryObservation]>([])
        client.onObservation = { obs in obsBox.withValue { $0.append(obs) } }
        client.start()
        defer { client.stop() }

        let ok = await AsyncPoller.waitUntil(timeout: 3.0) { !obsBox.get().isEmpty }
        XCTAssertTrue(ok)
        XCTAssertEqual(obsBox.get().first?.powerEvidence?.tier, .ineligible)
    }

    // MARK: - F51: PluginBatteryDalyBMS (5 Tests)

    func test_E2E_T1_F51_01_DalyBMS_0xA5_13ByteFramesDecode0x90To0x95() throws {
        let fixture = try FixtureLoader.loadDalyBMSFrames()
        let driver = DalyBMSDriver(config: DalyBMSConfig(protocolVariant: .classicA5))

        let hexes = [
            fixture.a5Responses.cmd0x90Hex,
            fixture.a5Responses.cmd0x91Hex,
            fixture.a5Responses.cmd0x92Hex,
            fixture.a5Responses.cmd0x93Hex,
            fixture.a5Responses.cmd0x94Hex,
            fixture.a5Responses.cmd0x95Hex
        ]
        var obsList: [TelemetryObservation] = []
        for hex in hexes {
            let data = try FixtureLoader.decodeHex(hex)
            obsList.append(contentsOf: driver.ingestNotification(
                data: data,
                characteristicUUID: DalyBMSProtocol.notifyUUIDString,
                timestamp: Date(),
                uptime: 10.0
            ))
        }

        XCTAssertFalse(obsList.isEmpty)
        XCTAssertEqual(driver.lastPackStatus?.packVoltageVolts ?? -1, fixture.a5Responses.expectedPackVoltageVolts, accuracy: 0.05)
        XCTAssertEqual(driver.lastPackStatus?.dischargeCurrentAmps ?? -1, fixture.a5Responses.expectedDischargeCurrentAmps, accuracy: 0.05)
        XCTAssertEqual(driver.lastPackStatus?.socPercent ?? -1, fixture.a5Responses.expectedSocPercent, accuracy: 0.1)
        XCTAssertEqual(driver.lastCellExtreme?.maxCellVoltageVolts ?? -1, fixture.a5Responses.expectedMaxCellVolts, accuracy: 0.005)
        XCTAssertEqual(driver.lastCellExtreme?.minCellVoltageVolts ?? -1, fixture.a5Responses.expectedMinCellVolts, accuracy: 0.005)
        XCTAssertEqual(driver.lastTempExtreme?.maxTempC ?? -1, fixture.a5Responses.expectedMaxTempC, accuracy: 0.1)
        XCTAssertEqual(driver.lastSystemCounts?.cellCount, 20)
        XCTAssertFalse(driver.cachedCellVoltagesVolts.isEmpty)
    }

    func test_E2E_T1_F51_02_DalyBMS_0xD2_ModbusRTU0x03Decode() throws {
        let fixture = try FixtureLoader.loadDalyBMSFrames()
        let modbusData = try FixtureLoader.decodeHex(fixture.modbusResponseHex)
        XCTAssertTrue(DalyBMSProtocol.verifyModbusResponse(modbusData))

        let driver = DalyBMSDriver(config: DalyBMSConfig(protocolVariant: .auto))
        let obs = driver.ingestNotification(
            data: modbusData,
            characteristicUUID: DalyBMSProtocol.notifyUUIDString,
            timestamp: Date(),
            uptime: 15.0
        )
        XCTAssertEqual(obs.count, 1)
        XCTAssertEqual(driver.detectedProtocolVariant, .modbusD2)
        XCTAssertEqual(obs[0].batteryVoltageVolts ?? -1, fixture.expectedModbus.packVoltageVolts, accuracy: 0.05)
        XCTAssertEqual(obs[0].lineCurrentAmps ?? -1, fixture.expectedModbus.dischargeCurrentAmps, accuracy: 0.05)
        XCTAssertEqual(obs[0].batteryPercent ?? -1, fixture.expectedModbus.socPercent, accuracy: 0.1)
        XCTAssertEqual(driver.lastModbusReading?.cells.count, fixture.expectedModbus.cellCount)
    }

    func test_E2E_T1_F51_03_DalyBMS_CommandGuardAllowsReadOnly0x90To0x98And0xD2_0x03() throws {
        let fixture = try FixtureLoader.loadDalyBMSFrames()
        let policy = DalyBMSCommandGuardPolicy()
        for (name, hex) in fixture.readCommands {
            let cmd = try FixtureLoader.decodeHex(hex)
            XCTAssertTrue(
                policy.validateOutbound(cmd, permission: .readOnlyTelemetry).isAllowed,
                "Expected Daly read command \(name) to be allowed"
            )
        }
        for cmd in DalyReadOnlyCommand.allCases {
            XCTAssertTrue(policy.validateOutbound(DalyBMSProtocol.buildA5ReadRequest(command: cmd, hostAddress: 0x40), permission: .readOnlyTelemetry).isAllowed)
            XCTAssertTrue(policy.validateOutbound(DalyBMSProtocol.buildA5ReadRequest(command: cmd, hostAddress: 0x80), permission: .readOnlyTelemetry).isAllowed)
        }
    }

    func test_E2E_T1_F51_04_DalyBMS_MatchConfidenceDalyWhitelistExcludesLingbo() {
        let driver = DalyBMSDriver()
        let boundID = UUID()

        // Token-safe check: "DL-40D6FD3223A2" contains "FD" inside hex suffix, must NOT be rejected
        let dalyWithHexFD = BLEDiscoveredPeripheral(id: UUID(), name: "DL-40D6FD3223A2", rssi: -45, advertisedServiceUUIDs: [DalyBMSProtocol.serviceUUIDString])
        XCTAssertEqual(driver.matchConfidence(for: dalyWithHexFD, boundPeripheralID: nil), 90)

        let dalyNoUUID = BLEDiscoveredPeripheral(id: UUID(), name: "DALY_BMS", rssi: -48, advertisedServiceUUIDs: [])
        XCTAssertEqual(driver.matchConfidence(for: dalyNoUUID, boundPeripheralID: nil), 80)

        let lingboFFF0 = BLEDiscoveredPeripheral(id: boundID, name: "LBMC72182", rssi: -42, advertisedServiceUUIDs: [DalyBMSProtocol.serviceUUIDString])
        XCTAssertEqual(driver.matchConfidence(for: lingboFFF0, boundPeripheralID: nil), 0)
        XCTAssertEqual(driver.matchConfidence(for: lingboFFF0, boundPeripheralID: boundID), 0)

        let lingboName = BLEDiscoveredPeripheral(id: boundID, name: "Lingbo_Ctrl", rssi: -42, advertisedServiceUUIDs: [DalyBMSProtocol.serviceUUIDString])
        XCTAssertEqual(driver.matchConfidence(for: lingboName, boundPeripheralID: boundID), 0)
    }

    func test_E2E_T1_F51_05_DalyBMS_PollRotationAndGenericBatteryClientIneligible() async throws {
        let driver = DalyBMSDriver(config: DalyBMSConfig(protocolVariant: .classicA5, pollIntervalMs: 250, pollExtendedFrames: true))
        var rotatedCmds: Set<UInt8> = []
        for i in 0..<12 {
            if let cmd = driver.pollCommand(nowUptime: Double(i)) {
                let bytes = [UInt8](cmd)
                XCTAssertEqual(bytes.first, DalyBMSProtocol.a5StartByte)
                rotatedCmds.insert(bytes[2])
            }
        }
        XCTAssertTrue(rotatedCmds.contains(DalyReadOnlyCommand.packStatus.rawValue))
        XCTAssertGreaterThan(rotatedCmds.count, 3)

        let broker = MockBLERadioBroker()
        let bmsID = UUID()
        broker.simulateDiscover(BLEDiscoveredPeripheral(id: bmsID, name: "DL-BMS-01", rssi: -44, advertisedServiceUUIDs: [DalyBMSProtocol.serviceUUIDString]))
        let responder = SimulatedDalyBMSResponder(broker: broker)
        responder.start(pollInterval: 0.01)
        defer { responder.stop() }

        let client = GenericBatteryClient(driver: driver, broker: broker)
        let obsBox = LockedBox<[TelemetryObservation]>([])
        client.onObservation = { obs in obsBox.withValue { $0.append(obs) } }
        client.start()
        defer { client.stop() }

        let ok = await AsyncPoller.waitUntil(timeout: 3.0) {
            !obsBox.get().isEmpty && !responder.recordedA5Commands.isEmpty
        }
        XCTAssertTrue(ok)
        XCTAssertTrue(responder.unexpectedWrites.isEmpty)
        XCTAssertTrue(responder.writeCharacteristicMismatches.isEmpty)
        for obs in obsBox.get() {
            XCTAssertEqual(obs.powerEvidence?.tier, .ineligible)
            XCTAssertEqual(obs.powerEvidence?.state, .unknown)
        }
    }
}
