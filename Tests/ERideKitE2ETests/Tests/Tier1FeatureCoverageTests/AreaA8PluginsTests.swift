import CoreVideo
import Foundation
import XCTest
import CKCP
import ERideDomain
import ERideRadio
import ERideCore
import ERideRendering
import PluginControllerLingbo
import PluginVehicleNinebot
import PluginDisplayNinebot
import E2ETestSupport

final class AreaA8PluginsTests: XCTestCase {

    // MARK: - E2E_T1_A8_01 (F31)

    func test_E2E_T1_A8_01_LingboPluginRealFramesAndMotorCoeff() async throws {
        let fixture = try FixtureLoader.loadLingboRealFrames()
        let frame1Data = try fixture.realFrame1Data()
        let frame2Data = try fixture.realFrame2Data()
        let coeffData = try fixture.realCoeffData()

        // 1. Direct protocol verification against bundled real-world Lingbo captures
        let coeff = try XCTUnwrap(LingboProtocol.parseMotorCoeff(coeffData))
        XCTAssertEqual(coeff.iBase, fixture.realCoeffExpected.iBase)
        XCTAssertEqual(coeff.vBaseVolts ?? 0, fixture.realCoeffExpected.vBaseVolts, accuracy: 0.01)

        let parsed1 = try XCTUnwrap(LingboProtocol.parseFOCMonitor(
            frame1Data,
            circumferenceMeters: CalibrationSpec.defaultCircumferenceMeters,
            motorIBase: coeff.iBase
        ))
        XCTAssertEqual(Int(parsed1.rpm ?? 0), fixture.realFrame1Expected.rpm)
        XCTAssertEqual(parsed1.vdc ?? 0, fixture.realFrame1Expected.vdc, accuracy: 0.01)
        XCTAssertEqual(parsed1.idc ?? 0, fixture.realFrame1Expected.idc, accuracy: 0.01)
        XCTAssertEqual(parsed1.ecuTemp ?? 0, Int(fixture.realFrame1Expected.ecuTemp))
        XCTAssertEqual(parsed1.motorTemp ?? 0, Int(fixture.realFrame1Expected.motorTemp))
        XCTAssertEqual(parsed1.gear ?? 0, fixture.realFrame1Expected.gear)
        XCTAssertEqual(parsed1.faultFlags, fixture.realFrame1Expected.faultFlags)

        let parsed2 = try XCTUnwrap(LingboProtocol.parseFOCMonitor(
            frame2Data,
            circumferenceMeters: CalibrationSpec.defaultCircumferenceMeters,
            motorIBase: coeff.iBase
        ))
        XCTAssertEqual(Int(parsed2.rpm ?? 0), fixture.realFrame2Expected.rpm)
        XCTAssertEqual(parsed2.vdc ?? 0, fixture.realFrame2Expected.vdc, accuracy: 0.01)
        XCTAssertEqual(parsed2.idc ?? 0, fixture.realFrame2Expected.idc, accuracy: 0.01)

        // CommandGuardPolicy allows read-only commands and rejects mutating/unknown opcodes
        let guardPolicy = LingboCommandGuardPolicy()
        XCTAssertTrue(guardPolicy.validateOutbound(LingboProtocol.queryFOCMonitor, permission: .readOnlyTelemetry).isAllowed)
        XCTAssertTrue(guardPolicy.validateOutbound(LingboProtocol.queryMotorCoeff, permission: .readOnlyTelemetry).isAllowed)
        let unauthorizedFrame = Data([0xAA, 0x55, 0x03, 0x30, 0x00, 0x32])
        XCTAssertFalse(guardPolicy.validateOutbound(unauthorizedFrame, permission: .readOnlyTelemetry).isAllowed)

        // 2. Full GenericControllerClient + MockBLERadioBroker + SimulatedLingboPeripheralResponder
        let broker = MockBLERadioBroker()
        let ctrlID = UUID()
        broker.simulateDiscover(BLEDiscoveredPeripheral(
            id: ctrlID,
            name: "LB_Controller",
            rssi: -46,
            advertisedServiceUUIDs: [LingboProtocol.serviceUUIDString]
        ))
        broker.setSimulatedCharacteristics(
            [LingboProtocol.serviceUUIDString: [
                LingboProtocol.notifyUUIDString,
                LingboProtocol.writeUUIDString,
                LingboProtocol.authCharacteristicUUIDString,
            ]],
            supportsBothWriteModes: true,
            for: ctrlID
        )

        let responder = SimulatedLingboPeripheralResponder(
            broker: broker,
            coeffFrame: coeffData,
            focFrames: [frame1Data, frame2Data]
        )
        responder.start(pollInterval: 0.01)
        defer { responder.stop() }

        let config = LingboVehicleConfig(adaptivePollingEnabled: true, manualPollIntervalMs: 120, isAlwaysPowered: false, ffc0Password: "BOND99")
        let driver = LingboControllerDriver(config: config, circumferenceMeters: 0.90)
        let client = GenericControllerClient(driver: driver, broker: broker)

        let cfgData = config.encodedData() ?? Data()
        let profile = VehicleProfile.template(
            name: "Lingbo Real",
            controllerPluginID: LingboControllerDriver.pluginID,
            calibration: CalibrationSpec(circumferenceMeters: 0.90),
            pluginConfigs: [LingboControllerDriver.pluginID: cfgData]
        )
        client.configure(profile: profile)

        let receivedObs = LockedBox<[TelemetryObservation]>([])
        client.onObservation = { obs in
            receivedObs.withValue { $0.append(obs) }
        }
        client.start()
        defer { client.stop() }

        let gotAll = await AsyncPoller.waitUntil(timeout: 3.0) {
            receivedObs.get().count >= 2 && driver.lastMotorCoeff?.iBase == fixture.realCoeffExpected.iBase
        }
        XCTAssertTrue(gotAll)
        XCTAssertTrue(responder.recordedAuthStrings.contains(where: { $0.contains("BOND99") }))
        XCTAssertEqual(driver.lastMotorCoeff?.iBase, 494)
        XCTAssertNotNil(driver.lastBasicInfo)
    }

    // MARK: - E2E_T1_A8_02 (F32)

    func test_E2E_T1_A8_02_NinebotVehicleSessionEnc2AndRegisterDecode() async throws {
        let broker = MockBLERadioBroker()
        let secretStore = E2EFaultSecretStore()
        let logger = AppLogger()
        let headID = UUID()

        let btName = "NB_GT_E2E"
        let sn = Data("N2GTC2401A8888".utf8)
        let authParam = Data((0x20..<0x30))
        let pwd = Data((0xB0..<0xC0))

        let profile = VehicleProfile.template(
            name: "Ninebot GT",
            vehiclePluginID: NinebotTelemetrySession.pluginID
        )
        let credential = NinebotCredential(
            snHex: NinebotHex.encode(sn),
            pwdHex: NinebotHex.encode(pwd),
            btName: btName,
            authParamHex: NinebotHex.encode(authParam),
            ident: "E2E",
            advVersion: 2,
            model: 1,
            peripheralUUID: headID.uuidString,
            nusChannel: .nordic,
            bleBoardAddr: 0x04
        )
        try NinebotCredentialStorage.save(credential, profileID: profile.id, secretStore: secretStore)

        broker.simulateDiscover(BLEDiscoveredPeripheral(
            id: headID,
            name: btName,
            rssi: -45,
            advertisedServiceUUIDs: [NinebotTelemetrySession.nordicServiceUUID]
        ))
        broker.setSimulatedCharacteristics(
            [
                NinebotTelemetrySession.nordicServiceUUID: [NinebotTelemetrySession.nordicWriteUUID, NinebotTelemetrySession.nordicNotifyUUID],
                "1800": [NinebotTelemetrySession.deviceNameUUID],
            ],
            supportsBothWriteModes: true,
            for: headID
        )

        let responder = SimulatedNinebotVehicleResponder(
            broker: broker,
            btName: btName,
            sn: sn,
            authParam: authParam,
            storedPassword: pwd,
            bleBoardAddr: 0x04,
            vcuBoardAddr: 0x09
        )
        responder.batteryPercent = 88
        responder.voltageVolts = 55.4
        responder.estimatedRangeKm = 51.2
        responder.referenceSpeedKmh = 34.8
        responder.powerWatts = 740.0
        responder.setTirePressure(frontBar: 2.38, rearBar: 2.56, frontTempC: 29.0, rearTempC: 31.0)
        responder.setVehicleUnlockedReady(true)
        responder.start(pollInterval: 0.01)
        defer { responder.stop() }

        var cfg = NinebotVehicleConfig.preset(.twoWheeler)
        cfg.boundPeripheralID = headID
        cfg.tftWakeEnabled = true
        cfg.nativeOverlaySyncEnabled = true
        var profileWithCfg = profile
        if let encodedCfg = cfg.encodedData() {
            profileWithCfg.pluginConfigs[NinebotTelemetrySession.pluginID] = encodedCfg
        }
        let session = NinebotTelemetrySession(config: cfg)

        let obsBox = LockedBox<[TelemetryObservation]>([])
        let wakeBox = LockedBox<DisplayWakeState>(.disabled)
        session.onObservation = { obs in
            obsBox.withValue { $0.append(obs) }
        }
        session.onDisplayWakeStateChanged = { st in
            wakeBox.set(st)
        }

        session.start(profile: profileWithCfg, broker: broker, secretStore: secretStore, logger: logger)
        defer { session.stop() }

        let authenticated = await AsyncPoller.waitUntil(timeout: 4.0) {
            session.isAuthenticated
        }
        XCTAssertTrue(authenticated, "Expected NinebotTelemetrySession to complete 0x5B -> 0x5D auth")

        // Wait for register polling to decode battery%, voltage, speed, power, range, TPMS
        let telemetryPolled = await AsyncPoller.waitUntil(timeout: 12.0) {
            let t = session.latestTelemetry
            return t.originalBatteryPercent != nil
                && t.vehicleVoltageV != nil
                && t.referenceDashSpeedKmh != nil
                && t.powerWatts != nil
                && t.tirePressure.hasSamples
        }
        XCTAssertTrue(telemetryPolled, "Expected NinebotTelemetrySession to poll all registers")

        let tel = session.latestTelemetry
        XCTAssertEqual(tel.originalBatteryPercent ?? 0, 88.0, accuracy: 0.5)
        XCTAssertEqual(tel.vehicleVoltageV ?? 0, 55.4, accuracy: 0.1)
        XCTAssertEqual(tel.referenceDashSpeedKmh ?? 0, 34.8, accuracy: 0.2)
        XCTAssertEqual(tel.powerWatts ?? 0, 740.0, accuracy: 2.0)
        XCTAssertEqual(tel.tirePressure.frontPressureBar ?? 0, 2.38, accuracy: 0.04)
        XCTAssertEqual(tel.mainPowerOn, true)

        // Test TFT display wake + native overlay light sync + FieldYieldSubscriber
        session.requestDisplayWake(modeID: "standard", forceIfAuthenticated: false)
        let tftWoke = await AsyncPoller.waitUntil(timeout: 3.0) {
            !responder.tftStartModes.isEmpty && wakeBox.get().isActive
        }
        XCTAssertTrue(tftWoke)

        session.setNativeOverlayLightAppearance(true)
        let overlaySynced = await AsyncPoller.waitUntil(timeout: 2.0) {
            responder.overlayLightHistory.contains(true)
        }
        XCTAssertTrue(overlaySynced)
    }

    // MARK: - E2E_T1_A8_03 (F32)

    func test_E2E_T1_A8_03_NinebotPairingSession0x5CWizardAndJSONExport() async throws {
        let broker = MockBLERadioBroker()
        let secretStore = E2EFaultSecretStore()
        let logger = AppLogger()
        let headID = UUID()
        let btName = "Ninebot_Pair_E2E"
        let profile = VehicleProfile.template(name: "Pair Target", vehiclePluginID: NinebotTelemetrySession.pluginID)

        broker.simulateDiscover(BLEDiscoveredPeripheral(
            id: headID,
            name: btName,
            rssi: -42,
            advertisedServiceUUIDs: [NinebotTelemetrySession.nordicServiceUUID]
        ))
        broker.setSimulatedCharacteristics(
            [
                NinebotTelemetrySession.nordicServiceUUID: [NinebotTelemetrySession.nordicWriteUUID, NinebotTelemetrySession.nordicNotifyUUID],
                "1800": [NinebotTelemetrySession.deviceNameUUID],
            ],
            supportsBothWriteModes: true,
            for: headID
        )

        let responder = SimulatedNinebotVehicleResponder(
            broker: broker,
            btName: btName,
            sn: Data("N2GTC2401PAIR1".utf8),
            authParam: Data((0x30..<0x40)),
            storedPassword: Data(repeating: 0x00, count: 16)
        )
        responder.pairingBehavior = .requirePButton
        responder.start(pollInterval: 0.01)
        defer { responder.stop() }

        let newPwdHex = NinebotPairingSession.generateRandomPasswordHex()
        let newPwdData = try XCTUnwrap(NinebotHex.decode(newPwdHex))
        XCTAssertEqual(newPwdData.count, 16)

        let pairingSession = NinebotPairingSession(broker: broker, secretStore: secretStore, logger: logger)
        try await pairingSession.connect(deviceID: headID, scanName: btName)

        let precomm = try await pairingSession.probePrecomm(key1: btName, channel: .nordic)
        XCTAssertEqual(precomm.channel, .nordic)

        let pButtonTriggered = LockedBox<Bool>(false)
        let pairResult = try await pairingSession.pairNewPassword(
            profileID: profile.id,
            key1: btName,
            newPwd: newPwdData,
            channel: .nordic,
            userConfirmed: true,
            secretStore: secretStore,
            logger: logger,
            pollIntervalSeconds: 0.05,
            overallTimeoutSeconds: 5.0,
            onReadyForPButton: {
                pButtonTriggered.set(true)
                responder.pressPButton()
            }
        )

        XCTAssertTrue(pButtonTriggered.get())
        XCTAssertTrue(pairResult.ok)
        XCTAssertEqual(responder.storedPassword, newPwdData)

        // Lease must be released after pairNewPassword completes
        let leaseReleased = await AsyncPoller.waitUntil(timeout: 2.0) {
            broker.leaseHolder(for: headID) == nil
        }
        XCTAssertTrue(leaseReleased)

        // Verify JSON export & secret store persistence (and log redaction)
        let exportedJSON = try XCTUnwrap(NinebotPairingSession.exportCredentialJSON(profileID: profile.id, secretStore: secretStore).value)
        let parsedCred = try XCTUnwrap(NinebotCredential.parseJSON(exportedJSON))
        XCTAssertEqual(parsedCred.pwdHex.lowercased(), newPwdHex.lowercased())
        XCTAssertTrue(parsedCred.isValid)
        XCTAssertFalse(logger.exportText().contains(newPwdHex))

        // Verify NinebotTelemetrySession authenticates cleanly using the newly paired password
        let telemetrySession = NinebotTelemetrySession(config: NinebotVehicleConfig(boundPeripheralID: headID))
        telemetrySession.start(profile: profile, broker: broker, secretStore: secretStore, logger: logger)
        defer { telemetrySession.stop() }

        let telemetryAuthed = await AsyncPoller.waitUntil(timeout: 4.0) {
            telemetrySession.isAuthenticated
        }
        XCTAssertTrue(telemetryAuthed)
    }

    // MARK: - E2E_T1_A8_04 (F33)

    func test_E2E_T1_A8_04_NinebotDisplayPluginProtocols5_43_7Inch() async throws {
        // 1. Model descriptors & network context matching
        XCTAssertEqual(NinebotDashboardModel.fiveInch.resolution.width, 848)
        XCTAssertEqual(NinebotDashboardModel.fiveInch.resolution.height, 480)
        XCTAssertEqual(NinebotDashboardModel.fourThreeInch.resolution.width, 480)
        XCTAssertEqual(NinebotDashboardModel.fourThreeInch.resolution.height, 272)
        XCTAssertEqual(NinebotDashboardModel.sevenInch.resolution.width, 1024)
        XCTAssertEqual(NinebotDashboardModel.sevenInch.resolution.height, 600)
        XCTAssertEqual(NinebotDashboardModel.fiveInch.defaultIP, "192.168.1.1")
        XCTAssertEqual(NinebotDashboardModel.fourThreeInch.defaultIP, "192.168.169.1")
        XCTAssertEqual(NinebotDashboardModel.sevenInch.defaultIP, "192.168.1.1")

        let plugin = NinebotDisplayPlugin()
        let wifiCtx = LocalNetworkContext(wifiIP: "192.168.1.12", allIPv4Addresses: ["192.168.1.12"], hasCellular: false)
        let cellularOnlyCtx = LocalNetworkContext(wifiIP: nil, fallbackIP: "172.20.10.2", allIPv4Addresses: ["172.20.10.2"], hasCellular: true)
        XCTAssertTrue(plugin.matchesNetworkContext(wifiCtx))
        XCTAssertFalse(plugin.matchesNetworkContext(cellularOnlyCtx))
        XCTAssertEqual(NinebotDisplayPlugin.suggestedTargetIP(for: wifiCtx), "192.168.1.1")

        // 2. H.264 AnnexB conversion + packetization + 7" heartbeat reply + JPEG packetization
        var avcc = Data([0x00, 0x00, 0x00, 0x04, 0x67, 0x42, 0x00, 0x1E]) // SPS
        avcc.append(contentsOf: [0x00, 0x00, 0x00, 0x03, 0x65, 0x88, 0x84]) // IDR
        let annexB = try H264AnnexB.convertFromAVCC(avcc)
        XCTAssertTrue(H264AnnexB.containsNAL(type: 7, in: annexB))
        XCTAssertTrue(H264AnnexB.containsNAL(type: 5, in: annexB))

        let h264Packetizer = NinebotH264Packetizer()
        let h264Packets = h264Packetizer.packets(for: annexB, timestampMilliseconds: 120, isKeyframe: true, repeatKeyframe: true)
        XCTAssertEqual(h264Packets.count, 2)
        XCTAssertEqual(h264Packets[0].count, NinebotH264Packetizer.headerSize + annexB.count)

        let hb5 = NinebotH264Packetizer.heartbeat(counter: 7)
        XCTAssertEqual(hb5.count, 20)
        // Construct 20-byte 5" reply and 24-byte 7" reply
        var hb5Reply = [UInt8](repeating: 0, count: 20)
        hb5Reply[0] = 0x85; hb5Reply[1] = 0xcc; hb5Reply[3] = 4; hb5Reply[7] = 1; hb5Reply[12] = 7; hb5Reply[16] = 2
        XCTAssertEqual(NinebotH264Packetizer.heartbeatReplyCounter(Data(hb5Reply)), 7)

        var hb7Reply = [UInt8](repeating: 0, count: 24)
        hb7Reply[0] = 0x85; hb7Reply[1] = 0xcc; hb7Reply[3] = 5; hb7Reply[7] = 1; hb7Reply[12] = 9; hb7Reply[16] = 2; hb7Reply[20] = 0x2A
        let parsed7 = try XCTUnwrap(NinebotH264Packetizer.sevenInchHeartbeatReply(Data(hb7Reply)))
        XCTAssertEqual(parsed7.counter, 9)
        XCTAssertEqual(parsed7.conversation, 0x2A)

        // JPEG RTP packetizer
        let renderer = DashboardRenderer()
        let cg = try XCTUnwrap(renderer.renderCGImage(themeID: "cockpit", signals: RenderSignals(snapshot: UnifiedRideSnapshot(speedKmh: 28)), screenProfile: NinebotDashboardModel.fourThreeInch.screenProfile))
        let jpeg = try XCTUnwrap(DashboardRenderer.encodeJPEG(cg, quality: 0.7))
        let jpegPacketizer = NinebotJPEGPacketizer(ssrc: 0x12345678)
        let jpegPackets = try jpegPacketizer.packets(for: jpeg, timestamp: 90_000)
        XCTAssertFalse(jpegPackets.isEmpty)
        XCTAssertEqual(jpegPacketizer.bye(timestamp: 90_000, unixMilliseconds: 1_760_000_000_000).count, 72)

        // Congestion governor & heartbeat pacer
        var pacer = NinebotHeartbeatPacer()
        XCTAssertEqual(pacer.pollCounterToSend(at: 10.0, interval: 1.0), 1)
        XCTAssertNotNil(pacer.recordReply(replyCounter: 1, at: 10.015))
        XCTAssertTrue(pacer.isDashboardAlive(at: 11.0, timeout: 4.0))

        var governor = NinebotCongestionGovernor()
        XCTAssertTrue(governor.shouldSendFrame(at: 10.0))
        governor.recordTransientSendDrop(at: 10.0)
        governor.recordTransientSendDrop(at: 10.1) // cooldownUntil = 10.1 + 0.08 = 10.18
        XCTAssertTrue(governor.isInCooldown(at: 10.15))
        XCTAssertFalse(governor.shouldSendFrame(at: 10.15))

        // 3. CKCP-backed NinebotKCPVideo + NinebotUDPSocket loopback test
        let basePort = UInt16.random(in: 52_000...58_000)
        let portA = basePort
        let portB = basePort + 1
        let rxSocket = try NinebotUDPSocket(localIP: "127.0.0.1", localPort: portA, remoteIP: "127.0.0.1", remotePort: portB, allowReusePort: true)
        defer { rxSocket.close() }
        let txSocket = try NinebotUDPSocket(localIP: "127.0.0.1", localPort: portB, remoteIP: "127.0.0.1", remotePort: portA, allowReusePort: true)
        defer { txSocket.close() }

        let kcp = try NinebotKCPVideo(socket: txSocket, conversation: 101)
        XCTAssertTrue(kcp.canAcceptFrame)
        XCTAssertTrue(try kcp.enqueueFrame([Data(repeating: 0xAB, count: 64)]))
        _ = try kcp.poll(at: 10.0)
        let receivedPacketBox = LockedBox<Data?>(nil)
        let receiveErrorBox = LockedBox<Error?>(nil)
        let gotPacket = await AsyncPoller.waitUntil(timeout: 0.5, pollInterval: 0.002) {
            do {
                if let packet = try rxSocket.receive() {
                    receivedPacketBox.set(packet)
                    return true
                }
                return false
            } catch {
                receiveErrorBox.set(error)
                return true
            }
        }
        if let receiveError = receiveErrorBox.get() {
            throw receiveError
        }
        XCTAssertTrue(gotPacket, "Expected loopback UDP KCP packet on rxSocket")
        let receivedKCPPacket = try XCTUnwrap(receivedPacketBox.get())
        // Direct CKCP symbol verification: decode KCP conversation ID from transmitted packet header
        let conv = receivedKCPPacket.withUnsafeBytes { raw in
            ikcp_getconv(raw.baseAddress)
        }
        XCTAssertEqual(conv, 101)

        // 4. NinebotDisplayPlugin start/submitFrame/stop across 5", 4.3", and 7"
        for model in NinebotDashboardModel.allCases {
            let modelPlugin = NinebotDisplayPlugin(config: NinebotDisplayConfig(model: model, targetIPOverride: "127.0.0.1", targetFPS: 15, idleFrameGateEnabled: false, allowReusePort: true))
            let startCfg = DisplayStartConfig(
                localIP: "127.0.0.1",
                targetIP: "127.0.0.1",
                screenProfile: model.screenProfile,
                targetFPS: 15,
                allowReusePort: true,
                pluginConfigData: modelPlugin.currentConfig.encodedData()
            )
            modelPlugin.start(config: startCfg)
            if let pb = renderer.renderPixelBuffer(themeID: "cockpit", signals: RenderSignals(snapshot: UnifiedRideSnapshot(speedKmh: 35)), screenProfile: model.screenProfile) {
                let frame = DashboardRenderer.wrapPixelBuffer(pb, timestampUptime: 100.0)
                modelPlugin.submitFrame(frame)
            }
            // Allow background queue to start & process frame before clean stop
            try await Task.sleep(nanoseconds: 120_000_000)
            modelPlugin.stop()
            try await Task.sleep(nanoseconds: 80_000_000)
        }
    }
}
